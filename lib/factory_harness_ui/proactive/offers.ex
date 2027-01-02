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

  alias FactoryHarnessUi.{Repo, SpecFiles, ThreadKnowledge, Threads, Workspaces}
  alias FactoryHarnessUi.Proactive.Draft

  @allowed_knowledge_files ~w(notes.md todo.md summary.md)

  @spec accept(Draft.t(), non_neg_integer() | String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def accept(%Draft{} = draft, offer_selector, _opts \\ []) do
    offers = Draft.offers_list(draft)
    offer = find_offer(offers, offer_selector)

    with %{} = offer <- offer,
         %{} = thread <- Threads.get_thread(draft.thread_id),
         %{} = workspace <- Workspaces.get_workspace(draft.workspace_id) do
      case offer["kind"] do
        "update_knowledge" ->
          apply_update_knowledge(draft, thread, offer)

        "discuss_in_thread" ->
          apply_discuss_in_thread(draft, thread, offer)

        "start_new_channel" ->
          apply_start_new_channel(draft, workspace, thread, offer)

        other ->
          {:error, {:unsupported_offer_kind, other}}
      end
    else
      nil -> {:error, :offer_not_found}
    end
  end

  defp find_offer(offers, idx) when is_integer(idx), do: Enum.at(offers, idx)

  defp find_offer(offers, kind) when is_binary(kind) do
    case Integer.parse(kind) do
      {idx, ""} -> Enum.at(offers, idx)
      _ -> Enum.find(offers, &(&1["kind"] == kind))
    end
  end

  defp find_offer(_, _), do: nil

  defp apply_update_knowledge(draft, thread, offer) do
    target =
      case offer["target_file"] do
        f when f in @allowed_knowledge_files -> f
        _ -> "notes.md"
      end

    _ = ThreadKnowledge.ensure_file(thread, target)

    existing =
      case SpecFiles.read_file(thread, target) do
        {:ok, text} -> String.trim_trailing(text)
        _ -> ""
      end

    addition =
      case offer["proposed_content"] do
        c when is_binary(c) and c != "" ->
          String.trim(c)

        _ ->
          "## Scout Insight: #{draft.title}\n\n#{draft.insight_markdown}\n\n#{format_evidence_block(draft)}"
      end

    merged = String.trim(existing <> "\n\n" <> addition) <> "\n"

    with {:ok, _} <- SpecFiles.write_file(thread, target, merged),
         {:ok, updated} <- mark_accepted(draft, "update_knowledge", target) do
      {:ok, %{kind: "update_knowledge", filename: target, draft: updated}}
    end
  end

  defp apply_discuss_in_thread(draft, thread, offer) do
    body =
      """
      **Proactive Scout Insight: #{draft.title}**

      **Why now:** #{draft.why_now}

      #{draft.insight_markdown}

      #{format_evidence_block(draft)}
      """
      |> String.trim()

    with {:ok, parent_msg} <-
           Threads.create_message(thread, %{
             role: "planner",
             author: "Proactive Scout",
             kind: "chat",
             body: body,
             metadata: %{
               "proactive_draft_id" => draft.id,
               "proactive_offer_kind" => "discuss_in_thread",
               "scout_model" => draft.scout_model,
               "skeptic_model" => draft.skeptic_model
             }
           }),
         {:ok, updated} <- mark_accepted(draft, "discuss_in_thread", to_string(parent_msg.id)) do
      seed_prompt =
        case offer["seed_prompt"] do
          p when is_binary(p) and p != "" -> p
          _ -> "Let's dig into this insight: #{draft.title}"
        end

      {:ok,
       %{
         kind: "discuss_in_thread",
         parent_message: parent_msg,
         seed_prompt: seed_prompt,
         draft: updated
       }}
    end
  end

  defp apply_start_new_channel(draft, workspace, source_thread, offer) do
    channel_type =
      case offer["channel_type"] do
        t when t in ["spec", "design", "research"] -> t
        _ -> "spec"
      end

    title =
      case offer["channel_title"] do
        t when is_binary(t) and t != "" -> String.trim(t)
        _ -> draft.title
      end

    attrs = %{
      title: title,
      thread_type: channel_type,
      repo_path: source_thread.repo_path || List.first(workspace.repo_paths || []),
      source_thread_id: source_thread.id
    }

    with {:ok, new_thread} <- Threads.create_thread(workspace, attrs) do
      summary_md =
        """
        # #{title} — Summary

        **Status:** active
        **Still true:** yes

        ## Where this landed
        - Spawned from Proactive Scout offer on `##{source_thread.slug}`: #{draft.why_now}

        ## Related links
        - Source thread: `##{source_thread.slug}`
        """
        |> String.trim()
        |> Kernel.<>("\n")

      notes_md =
        """
        # #{title} — Notes

        Seeded from Proactive Scout insight on `##{source_thread.slug}`.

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

      _ = SpecFiles.write_file(new_thread, "summary.md", summary_md)
      _ = SpecFiles.write_file(new_thread, "notes.md", notes_md)
      _ = SpecFiles.write_file(new_thread, "todo.md", todo_md)

      with {:ok, updated} <- mark_accepted(draft, "start_new_channel", to_string(new_thread.id)) do
        {:ok, %{kind: "start_new_channel", new_thread: new_thread, draft: updated}}
      end
    end
  end

  defp mark_accepted(draft, kind, target_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    draft
    |> Draft.changeset(%{
      status: "accepted",
      accepted_offer_kind: kind,
      accepted_target_id: target_id,
      resolved_at: now
    })
    |> Repo.update()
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
