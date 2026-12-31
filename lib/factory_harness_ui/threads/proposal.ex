defmodule FactoryHarnessUi.Threads.Proposal do
  @moduledoc "Applies a pending chat proposal and its destination in a single transaction."
  alias FactoryHarnessUi.{ContainerGenerator, Epics, Repo, Threads, WorkspaceDocs, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Threads.{Message, Thread}

  @supported_kinds ~w(create_design create_spec create_epic edit_todo edit_containerfile)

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
    transact(thread, id, fn msg ->
      attrs = Map.put(attrs, "source_thread_id", thread.id)

      with true <- thread.workspace_id == workspace.id,
           {:ok, created, link} <- create(msg.metadata["kind"], workspace, attrs, seed),
           {:ok, _} <- update(msg, Map.put(link, "proposal_status", "accepted")) do
        {:ok, created}
      else
        false -> {:error, :invalid_proposal}
        error -> error
      end
    end)
  end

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

  defp create("edit_todo", ws, attrs, seed) do
    instruction = present(seed) || present(attrs["title"]) || "Update workspace todo"

    with {:ok, proposal} <- WorkspaceDocs.ai_edit_todo(ws, instruction) do
      {:ok, %{kind: :todo, proposal: proposal, title: "todo.md"}, %{"updated_doc" => "todo.md"}}
    end
  end

  defp create("edit_containerfile", ws, attrs, seed) do
    instruction = present(seed) || present(attrs["title"]) || "Update workspace Containerfile"

    with {:ok, proposal} <- ContainerGenerator.refine(ws, instruction) do
      {:ok, %{kind: :containerfile, proposal: proposal, title: "Containerfile"},
       %{"updated_doc" => "Containerfile"}}
    end
  end

  defp create(_, _, _, _), do: {:error, :invalid_proposal}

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
