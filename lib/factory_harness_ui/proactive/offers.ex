defmodule FactoryHarnessUi.Proactive.Offers do
  @moduledoc """
  Explicit human-triggered Offer-to-Execution handoffs for `Proactive.Draft`:

  1. `"update_knowledge"` — Appends the proposed insight/update to the thread's
     `notes.md`, `todo.md`, or `summary.md` (creating the file if absent).
  2. `"discuss_in_thread"` — Posts the cited insight card into the channel and
     returns its `parent_message` + `seed_prompt` so the UI opens a visual side
     thread right on that card.
  3. `"start_new_channel"` — Spins up a new linked Spec, Design, or Research
     channel (`source_thread_id = draft.thread_id`) pre-seeded with `summary.md`,
     `notes.md` (carrying cited evidence), and `todo.md`.
  """

  alias FactoryHarnessUi.{Repo, SpecFiles, ThreadKnowledge, Threads}
  alias FactoryHarnessUi.Proactive.Draft

  @allowed_knowledge_files ~w(notes.md todo.md summary.md)

  @spec accept(Draft.t(), non_neg_integer() | String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def accept(%Draft{} = draft, offer_selector, opts \\ []) do
    actor = extract_actor(opts)

    Draft.resolve(draft, fn current, thread, workspace ->
      offer = find_offer(Draft.offers_list(current), offer_selector)

      case details(current, offer) do
        %{kind: :update_knowledge} = info ->
          apply_update_knowledge(current, thread, info, actor)

        %{kind: :discuss_in_thread} = info ->
          apply_discuss_in_thread(current, thread, info, actor)

        %{kind: :start_new_channel} = info ->
          apply_start_new_channel(current, workspace, thread, info, actor)

        _ ->
          {:error, :offer_not_found}
      end
    end)
  end

  # The tray and execution use the same normalized action and destination.
  def details(draft, %{"kind" => "update_knowledge"} = offer) do
    file =
      if offer["target_file"] in @allowed_knowledge_files,
        do: offer["target_file"],
        else: "notes.md"

    text =
      nonempty(offer["proposed_content"]) ||
        "## Scout Insight: #{draft.title}\n\n#{draft.insight_markdown}\n\n#{format_evidence_block(draft)}"

    %{kind: :update_knowledge, file: file, label: "Append to #{file}", preview: text}
  end

  def details(draft, %{"kind" => "discuss_in_thread"} = offer) do
    seed = nonempty(offer["seed_prompt"]) || "Let's dig into this insight: #{draft.title}"

    %{
      kind: :discuss_in_thread,
      label: "Post insight and open side thread",
      preview: "The channel will see the insight and citations. Draft reply: " <> seed,
      seed: seed
    }
  end

  def details(draft, %{"kind" => "start_new_channel"} = offer) do
    type =
      if offer["channel_type"] in ~w(spec design research),
        do: offer["channel_type"],
        else: "spec"

    title = nonempty(offer["channel_title"]) || draft.title

    %{
      kind: :start_new_channel,
      type: type,
      title: title,
      label: "Create #{type} channel",
      preview: "Create “#{title}” with a summary, cited notes and a review task."
    }
  end

  def details(_, _), do: nil

  defp nonempty(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp nonempty(_), do: nil

  defp find_offer(offers, idx) when is_integer(idx) and idx >= 0, do: Enum.at(offers, idx)

  defp find_offer(offers, kind) when is_binary(kind) do
    case Integer.parse(kind) do
      {idx, ""} -> find_offer(offers, idx)
      _ -> Enum.find(offers, &(&1["kind"] == kind))
    end
  end

  defp find_offer(_, _), do: nil

  defp apply_update_knowledge(draft, thread, %{file: target, preview: addition}, actor) do
    with {:ok, _, existing} <- ThreadKnowledge.ensure_file(thread, target),
         merged = String.trim_trailing(existing) <> "\n\n" <> addition <> "\n",
         mode = if(target == "summary.md", do: {:replace, existing}, else: :replace),
         {:ok, updated} <- mark_accepted(draft, "update_knowledge", target, actor),
         {:ok, _} <- SpecFiles.write_file(thread, target, merged, mode) do
      {:ok, %{kind: "update_knowledge", filename: target, draft: updated}}
    end
  end

  defp apply_discuss_in_thread(draft, thread, %{seed: seed_prompt}, actor) do
    attribution_line =
      if is_binary(actor.name) and actor.name != "",
        do: "\n\n_Offer surfaced by #{actor.name}_",
        else: ""

    body =
      """
      **Proactive Scout Insight: #{draft.title}**

      **Why now:** #{draft.why_now}

      #{draft.insight_markdown}

      #{format_evidence_block(draft)}#{attribution_line}
      """
      |> String.trim()

    metadata =
      %{
        "proactive_draft_id" => draft.id,
        "proactive_offer_kind" => "discuss_in_thread",
        "scout_model" => draft.scout_model,
        "skeptic_model" => draft.skeptic_model
      }
      |> then(fn m ->
        if is_binary(actor.name) and actor.name != "",
          do: Map.put(m, "accepted_by_name", actor.name),
          else: m
      end)
      |> then(fn m ->
        if is_binary(actor.user_id) and actor.user_id != "",
          do: Map.put(m, "accepted_by_user_id", actor.user_id),
          else: m
      end)

    with {:ok, parent_msg} <-
           Threads.create_message(thread, %{
             role: "planner",
             author: "Proactive Scout",
             kind: "chat",
             body: body,
             metadata: metadata
           }),
         {:ok, updated} <-
           mark_accepted(draft, "discuss_in_thread", to_string(parent_msg.id), actor) do
      {:ok,
       %{
         kind: "discuss_in_thread",
         parent_message: parent_msg,
         seed_prompt: seed_prompt,
         draft: updated
       }}
    end
  end

  defp apply_start_new_channel(
         draft,
         workspace,
         source_thread,
         %{type: channel_type, title: title},
         actor
       ) do
    attrs = %{
      title: title,
      thread_type: channel_type,
      repo_path: source_thread.repo_path || List.first(workspace.repo_paths || []),
      source_thread_id: source_thread.id
    }

    actor_note =
      if is_binary(actor.name) and actor.name != "",
        do: " (accepted by #{actor.name})",
        else: ""

    with {:ok, new_thread} <- Threads.create_thread(workspace, attrs) do
      summary_md =
        """
        # #{title} — Summary

        **Status:** active
        **Still true:** yes

        ## Where this landed
        - Spawned from Proactive Scout offer on `##{source_thread.slug}`#{actor_note}: #{draft.why_now}

        ## Related links
        - Source thread: `##{source_thread.slug}`
        """
        |> String.trim()
        |> Kernel.<>("\n")

      notes_md =
        """
        # #{title} — Notes

        Seeded from Proactive Scout insight on `##{source_thread.slug}`#{actor_note}.

        ## Insight
        #{draft.insight_markdown}

        #{format_evidence_block(draft)}
        """
        |> String.trim()
        |> Kernel.<>("\n")

      todo_md =
        """
        # #{title} — Todo

        - [ ] Review scout evidence and decide implementation approach
        """
        |> String.trim()
        |> Kernel.<>("\n")

      with {:ok, _} <- SpecFiles.write_file(new_thread, "summary.md", summary_md),
           {:ok, _} <- SpecFiles.write_file(new_thread, "notes.md", notes_md),
           {:ok, _} <- SpecFiles.write_file(new_thread, "todo.md", todo_md),
           {:ok, updated} <-
             mark_accepted(draft, "start_new_channel", to_string(new_thread.id), actor) do
        {:ok, %{kind: "start_new_channel", new_thread: new_thread, draft: updated}}
      end
    end
  end

  defp mark_accepted(draft, kind, target_id, actor) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    draft
    |> Draft.changeset(%{
      status: "accepted",
      accepted_offer_kind: kind,
      accepted_target_id: target_id,
      resolved_by_name: actor.name,
      resolved_by_user_id: actor.user_id,
      resolved_at: now
    })
    |> Repo.update()
  end

  defp extract_actor(opts) do
    %{
      name: Keyword.get(opts, :actor_name),
      user_id: Keyword.get(opts, :actor_user_id)
    }
  end

  defp format_evidence_block(draft) do
    case Draft.evidence_list(draft) do
      [] ->
        ""

      items ->
        lines =
          Enum.map_join(items, "\n", fn item ->
            excerpt =
              if is_binary(item["excerpt"]) and item["excerpt"] != "",
                do: " — #{item["excerpt"]}",
                else: ""

            "- `[#{item["kind"] || "ref"}]` `#{item["ref"]}`#{excerpt}"
          end)

        "### Cited Evidence\n#{lines}"
    end
  end
end
