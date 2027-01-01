defmodule FactoryHarnessUi.Threads.Proposal do
  @moduledoc "Applies a pending chat proposal and its destination in a single transaction."
  alias FactoryHarnessUi.{
    ContainerGenerator,
    Epics,
    Journeys,
    Repo,
    Threads,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Journeys.Graph
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Threads.{Message, Thread}

  @supported_kinds ~w(create_design create_spec create_epic edit_todo edit_containerfile start_run run_verification archive_thread map_journeys refine_surfaces)

  def pending(%Thread{} = thread, id) do
    with true <- DocBridge.writable?(Workspaces.get_workspace(thread.workspace_id)),
         {:ok, id} <- Ecto.Type.cast(:id, id),
         true <- is_integer(id),
         %Message{deleted_at: nil, metadata: %{"kind" => kind, "proposal_status" => "pending"}} =
           msg
         when kind in @supported_kinds <-
           Repo.get_by(Message,
             id: id,
             thread_id: thread.id,
             role: "system",
             kind: "action_proposal"
           ) do
      msg
    else
      _ -> nil
    end
  end

  def pending(_, _), do: nil

  def dismiss(thread, id) do
    transact(thread, id, fn msg -> update(msg, %{"proposal_status" => "dismissed"}) end)
  end

  def accept(thread, id, workspace, attrs, seed \\ nil) do
    with true <- thread.workspace_id == workspace.id,
         %Message{metadata: meta} <- pending(thread, id) do
      case meta["kind"] do
        kind when kind in ["edit_todo", "edit_containerfile"] ->
          instruction = present(meta["summary"]) || present(meta["title"])
          stage_document(thread, id, workspace, meta, instruction)

        "archive_thread" ->
          transact(thread, id, fn msg ->
            with true <- msg.metadata == meta,
                 {:ok, archived} <- Threads.archive_thread(thread),
                 {:ok, _} <- update(msg, %{"proposal_status" => "accepted"}) do
              {:ok, %{kind: :archive_thread, thread: archived, title: archived.title}}
            else
              false -> {:error, :invalid_proposal}
              error -> error
            end
          end)

        kind when kind in ["start_run", "run_verification"] ->
          transact(thread, id, fn msg ->
            with true <- msg.metadata == meta,
                 true <- thread.thread_type == "spec",
                 {:ok, claim} <- update(msg, %{"proposal_status" => "dispatching"}) do
              {:ok, %{kind: String.to_existing_atom(kind), claim: claim}}
            else
              false -> {:error, :invalid_proposal}
              error -> error
            end
          end)

        "map_journeys" ->
          accept_map_journeys(thread, id, workspace, meta, attrs)

        "refine_surfaces" ->
          accept_refine_surfaces(thread, id, workspace, meta, attrs)

        kind ->
          transact(thread, id, fn msg ->
            attrs = Map.put(attrs, "source_thread_id", thread.id)

            with true <- msg.metadata == meta,
                 {:ok, created, link} <- create(kind, workspace, attrs, seed),
                 {:ok, _} <- update(msg, Map.put(link, "proposal_status", "accepted")) do
              {:ok, created}
            else
              false -> {:error, :invalid_proposal}
              error -> error
            end
          end)
      end
    else
      _ -> {:error, :invalid_proposal}
    end
  end

  # Claim under the write lock, then let the runtime use its own database connection.
  def finish_dispatch(%Message{} = claim, :error),
    do: update(claim, %{"proposal_status" => "pending"})

  def finish_dispatch(%Message{} = claim, action)
      when action in [:start_run, :plan_verification, :run_verification] do
    update(claim, %{"proposal_status" => "accepted", "started_action" => Atom.to_string(action)})
  end

  defp stage_document(_, _, _, _, nil), do: {:error, :invalid_proposal}

  defp stage_document(thread, id, ws, meta, instruction) do
    # A model call can outlast SQLite's busy timeout. Only claim the card after it returns.
    with {:ok, kind, name, proposal} <- prepare_document(meta["kind"], ws, instruction) do
      transact(thread, id, fn msg ->
        with true <- msg.metadata == meta,
             true <- current_document?(kind, ws, proposal.previous),
             {:ok, _} <- update(msg, %{"updated_doc" => name, "proposal_status" => "accepted"}) do
          {:ok, %{kind: kind, proposal: proposal, title: name}}
        else
          false -> {:error, :stale}
          error -> error
        end
      end)
    end
  end

  defp prepare_document("edit_todo", ws, instruction) do
    with {:ok, proposal} <- WorkspaceDocs.ai_edit_todo(ws, instruction),
         do: {:ok, :todo, "todo.md", proposal}
  end

  defp prepare_document("edit_containerfile", ws, instruction) do
    with {:ok, _} <- WorkspaceDocs.read_containerfile(ws),
         {:ok, proposal} <- ContainerGenerator.refine(ws, instruction) do
      {:ok, :containerfile, "Containerfile", proposal}
    else
      {:error, :not_found} -> {:error, :containerfile_missing}
      error -> error
    end
  end

  defp current_document?(:todo, ws, previous),
    do: File.read(WorkspaceDocs.todo_path(ws)) == {:ok, previous}

  defp current_document?(:containerfile, ws, previous),
    do: WorkspaceDocs.read_containerfile(ws) == {:ok, previous}

  defp transact(thread, id, fun) do
    Threads.defer_broadcasts(fn ->
      Repo.transact(
        fn ->
          case pending(thread, id) do
            nil -> {:error, :invalid_proposal}
            msg -> fun.(msg)
          end
        end,
        mode: :immediate
      )
    end)
  end

  defp create("create_epic", ws, %{"goal" => _} = attrs, _) do
    with {:ok, epic} <- Epics.create_epic(ws, attrs) do
      {:ok, epic, %{"created_epic_slug" => epic.slug}}
    end
  end

  defp create(kind, ws, %{"thread_type" => type} = attrs, seed)
       when kind in ["create_spec", "create_design"] and type in ["spec", "design", "research"] do
    with {:ok, thread} <- Threads.create_thread(ws, attrs),
         :ok <- seed_thread(thread, seed) do
      {:ok, thread, %{"created_thread_id" => thread.id, "created_slug" => thread.slug}}
    end
  end

  defp create(_, _, _, _), do: {:error, :invalid_proposal}

  defp accept_map_journeys(thread, id, workspace, meta, attrs) do
    with {:ok, pg_root} <- Journeys.prepare_discovery(workspace) do
      title = present(attrs["title"]) || present(meta["title"]) || "Map workspace journeys"
      repo_path = present(attrs["repo_path"]) || List.first(workspace.repo_paths)

      seed =
        "Map canonical screens (`SCRN-###`), screen-to-screen seams, and User Journeys (`JRNY-###`) into `#{pg_root}` across workspace #{workspace.name}."

      thread_attrs = %{
        "title" => title,
        "thread_type" => "research",
        "repo_path" => repo_path,
        "source_thread_id" => thread.id
      }

      transact(thread, id, fn msg ->
        with true <- msg.metadata == meta,
             {:ok, created, link} <- create("create_spec", workspace, thread_attrs, seed),
             {:ok, _} <- update(msg, Map.put(link, "proposal_status", "accepted")) do
          {:ok, created}
        else
          false -> {:error, :invalid_proposal}
          error -> error
        end
      end)
    end
  end

  defp accept_refine_surfaces(thread, id, workspace, meta, attrs) do
    raw_ids =
      List.wrap(attrs["surface_ids"] || meta["surface_ids"])
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    with true <- length(raw_ids) in 1..16,
         {:ok, graph} <- Journeys.workspace_graph(workspace.id),
         valid_ids = Enum.filter(raw_ids, &Map.has_key?(graph.nodes_by_id, &1)),
         true <- valid_ids != [] do
      radius = Graph.blast_radius(graph, valid_ids)

      title =
        present(attrs["title"]) || present(meta["title"]) ||
          "Refine #{Enum.join(valid_ids, ", ")}"

      goal =
        present(attrs["goal"]) ||
          present(meta["summary"]) ||
          "Refine canonical surfaces #{Enum.join(valid_ids, ", ")} (affected journeys: #{Enum.join(radius.affected_journeys, ", ")})."

      transact(thread, id, fn msg ->
        with true <- msg.metadata == meta do
          if radius.multi_repo? do
            epic_attrs = %{
              "title" => title,
              "goal" => goal,
              "source_thread_id" => thread.id
            }

            with {:ok, epic, link} <- create("create_epic", workspace, epic_attrs, nil),
                 {:ok, _} <- update(msg, Map.put(link, "proposal_status", "accepted")) do
              {:ok, epic}
            end
          else
            repo_name = List.first(radius.touched_repositories)

            repo_path =
              Enum.find(workspace.repo_paths, &(Path.basename(&1) == repo_name)) ||
                present(attrs["repo_path"]) ||
                List.first(workspace.repo_paths)

            spec_attrs = %{
              "title" => title,
              "thread_type" => "spec",
              "repo_path" => repo_path,
              "source_thread_id" => thread.id
            }

            with {:ok, created, link} <- create("create_spec", workspace, spec_attrs, goal),
                 {:ok, _} <- update(msg, Map.put(link, "proposal_status", "accepted")) do
              {:ok, created}
            end
          end
        else
          false -> {:error, :invalid_proposal}
        end
      end)
    else
      _ -> {:error, :invalid_proposal}
    end
  end

  defp present(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s
    end
  end

  defp present(_), do: nil

  defp seed_thread(thread, seed) when is_binary(seed) and seed != "" do
    with {:ok, _} <-
           Threads.create_message(thread, %{
             role: "system",
             author: "Handoff",
             kind: "chat",
             body: seed,
             metadata: %{"handoff_from_thread_id" => thread.source_thread_id}
           }),
         do: :ok
  end

  defp seed_thread(_, _), do: :ok

  defp update(msg, attrs),
    do: Threads.update_message(msg, %{metadata: Map.merge(msg.metadata, attrs)})
end
