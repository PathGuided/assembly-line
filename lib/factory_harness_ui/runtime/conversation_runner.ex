defmodule FactoryHarnessUi.Runtime.ConversationRunner do
  @moduledoc """
  Fast conversational model runner separate from the heavy agentic `PlannerRunner`.

  Supports:
  - Thread-configured `conversation_model` (falling back to workspace default)
  - One-off `@opus` / `@astra` / `@neon` summons folded directly into the thread timeline
  - 3-layer compacted + lightweight RAG + `#referenced` thread context assembly
  - Bounded Tier 1 read-only tool loop (up to 4 rounds) via `Toolbox`
  - Automatic background compaction when uncompacted turns pass threshold
  """

  alias FactoryHarnessUi.{
    Journeys,
    Models,
    ThreadKnowledge,
    Threads,
    Toolbox,
    UtilityModel,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.Journeys.Graph
  alias FactoryHarnessUi.Threads.{Compaction, Thread}

  @max_tool_rounds 4

  @doc """
  Runs a conversational reply (or one-off `@model` summon) for `thread`,
  persists the resulting reply message into the thread timeline so future turns
  inherit it, and triggers compaction when needed.
  """
  def run_turn(%Thread{} = thread, prompt, opts \\ []) when is_binary(prompt) do
    workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace!(thread.workspace_id)

    directives =
      Keyword.get(opts, :directives) || Toolbox.parse_composer_directives(prompt, %{}, workspace)

    summoned_alias = Keyword.get(opts, :summoned_alias)

    target_model =
      Keyword.get(opts, :model) ||
        directives.target_model_override ||
        thread.conversation_model ||
        Workspaces.effective_conversation_model(workspace)

    routing_gates = Keyword.get(opts, :routing_gates)

    include_rag? =
      cond do
        Keyword.has_key?(opts, :include_rag) ->
          Keyword.get(opts, :include_rag)

        is_map(routing_gates) and directives.thread_mentions == [] ->
          Map.get(routing_gates, :include_rag?, true)

        true ->
          true
      end

    enable_tools? =
      cond do
        Keyword.has_key?(opts, :enable_tools) ->
          Keyword.get(opts, :enable_tools)

        Enum.any?(directives.skill_directives, &(&1.tier == :read_only)) ->
          true

        is_map(routing_gates) and directives.repo_mentions == [] ->
          Map.get(routing_gates, :enable_tools?, true)

        true ->
          true
      end

    include_workspace_docs? =
      is_map(routing_gates) and Map.get(routing_gates, :include_workspace_docs?, false)

    context =
      Compaction.assemble_context(
        thread,
        prompt,
        directives,
        Keyword.put(opts, :include_rag, include_rag?)
      )

    system_prompt =
      build_system_prompt(
        workspace,
        thread,
        context,
        directives,
        summoned_alias,
        include_workspace_docs?
      )

    messages = build_llm_messages(system_prompt, context, prompt)

    tools =
      if Models.supports_tools?(target_model) and enable_tools? do
        Toolbox.conversation_tool_definitions()
      else
        []
      end

    case run_tool_loop(
           target_model,
           messages,
           tools,
           %{workspace: workspace, thread: thread},
           opts,
           0,
           []
         ) do
      {:ok, %{content: content, model: used_model, tools_used: tools_used}} ->
        recalled_sources =
          Enum.map(context.recalled_messages, & &1.source) ++
            Enum.map(context.referenced_threads, &"##{&1.slug}")

        author =
          if is_binary(summoned_alias) and summoned_alias != "" do
            "@#{summoned_alias} · #{Models.display_name(used_model)}"
          else
            Models.display_name(used_model)
          end

        reply_to_message_id = Keyword.get(opts, :reply_to_message_id)

        metadata =
          %{
            "conversation_reply" => true,
            "model" => used_model,
            "tier" => Atom.to_string(Models.tier(used_model)),
            "recalled_sources" => recalled_sources,
            "tools_used" => tools_used
          }
          |> then(fn m ->
            if is_binary(summoned_alias) and summoned_alias != "",
              do: Map.put(m, "summoned_alias", summoned_alias),
              else: m
          end)
          |> then(fn m ->
            if is_integer(reply_to_message_id),
              do: Map.put(m, "reply_to_message_id", reply_to_message_id),
              else: m
          end)

        with {:ok, message} <-
               Threads.create_message(thread, %{
                 role: "planner",
                 author: author,
                 kind: "chat",
                 body: content,
                 metadata: metadata
               }) do
          if Keyword.get(opts, :auto_compact, true) and Compaction.needs_compaction?(thread.id) do
            Task.start(fn -> _ = Compaction.compact(thread, workspace: workspace) end)
          end

          {:ok, message}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp run_tool_loop(model, messages, tools, ctx, opts, round, tools_used) do
    call_opts =
      opts
      |> Keyword.put_new(:reasoning, ctx.thread.conversation_reasoning)
      |> Keyword.put(:messages, messages)
      |> Keyword.put(:tools, if(round < @max_tool_rounds, do: tools, else: []))
      |> Keyword.put_new(:session_id, "ses_#{ctx.thread.sync_id}")
      |> Keyword.put_new(:max_tokens, 1_600)

    case UtilityModel.complete_message(
           ctx.workspace,
           "",
           "",
           Keyword.put(call_opts, :model, model)
         ) do
      {:ok, %{tool_calls: calls} = msg}
      when is_list(calls) and calls != [] and round < @max_tool_rounds ->
        assistant_msg = %{
          "role" => "assistant",
          "content" => msg.content || "",
          "tool_calls" => calls
        }

        {tool_messages, used_names} =
          Enum.map_reduce(calls, tools_used, fn call, acc ->
            name = get_in(call, ["function", "name"]) || ""
            raw_args = get_in(call, ["function", "arguments"]) || "{}"
            args = decode_args(raw_args)

            result =
              case Toolbox.execute_read_tool(name, args, ctx) do
                {:ok, data} -> Jason.encode!(data)
                {:error, err} -> Jason.encode!(%{error: inspect(err)})
              end

            tool_msg = %{
              "role" => "tool",
              "tool_call_id" => call["id"] || "call_#{round}",
              "content" => result
            }

            {tool_msg, acc ++ [name]}
          end)

        run_tool_loop(
          model,
          messages ++ [assistant_msg | tool_messages],
          tools,
          ctx,
          opts,
          round + 1,
          Enum.uniq(used_names)
        )

      {:ok, %{content: content, model: used_model}} when is_binary(content) and content != "" ->
        {:ok, %{content: content, model: used_model, tools_used: tools_used}}

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :empty_response}
    end
  end

  defp decode_args(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_args(%{} = map), do: map
  defp decode_args(_), do: %{}

  defp build_system_prompt(
         workspace,
         thread,
         context,
         directives,
         summoned_alias,
         include_workspace_docs?
       ) do
    role_intro =
      if is_binary(summoned_alias) and summoned_alias != "" do
        "You were summoned via @#{summoned_alias} for a one-off second opinion inside ##{thread.slug} in workspace \"#{workspace.name}\". Give a direct, independent, concrete perspective; your reply will be folded into the thread context."
      else
        "You are the Conversation assistant for channel ##{thread.slug} (#{thread.title}) in PathGuided Assembly Line workspace \"#{workspace.name}\"."
      end

    repos_line =
      "Bound workspace repositories: " <>
        Enum.map_join(workspace.repo_paths, ", ", &Path.basename/1)

    skill_section =
      case directives.skill_directives do
        [] ->
          ""

        list ->
          "Requested skills/tools: " <>
            Enum.map_join(list, ", ", &"/#{&1.id} (#{&1.description})")
      end

    summary_section =
      if is_binary(context.summary_markdown) and context.summary_markdown != "" do
        "## Compacted Earlier Thread Summary\n" <> context.summary_markdown
      else
        ""
      end

    recalled_section =
      case context.recalled_messages do
        [] ->
          ""

        list ->
          lines = Enum.map_join(list, "\n", &"- [#{&1.source}] #{&1.author}: #{&1.excerpt}")
          "## Recalled Older History (RAG)\n" <> lines
      end

    refs_section =
      case context.referenced_threads do
        [] ->
          ""

        list ->
          blocks =
            Enum.map_join(
              list,
              "\n\n",
              &"### Referenced Channel ##{&1.slug} (#{&1.title})\n#{&1.summary}"
            )

          "## Referenced Channels\n" <> blocks
      end

    initiatives_section =
      case WorkspaceDocs.read_initiatives(workspace) do
        text when is_binary(text) and text != "" ->
          "## Workspace Initiatives (initiatives.md)\n" <>
            String.slice(String.trim(text), 0, 1_500)

        _ ->
          ""
      end

    thread_knowledge_section =
      if thread.thread_type != "general" do
        docs = ThreadKnowledge.read_docs(thread)

        parts =
          [
            if(docs.summary,
              do: "### Thread summary.md\n" <> String.slice(String.trim(docs.summary), 0, 1_200)
            ),
            if(docs.todo,
              do: "### Thread todo.md\n" <> String.slice(String.trim(docs.todo), 0, 1_200)
            ),
            if(docs.notes,
              do: "### Thread notes.md\n" <> String.slice(String.trim(docs.notes), 0, 1_200)
            )
          ]
          |> Enum.reject(&is_nil/1)

        if parts != [], do: "## Thread Knowledge\n\n" <> Enum.join(parts, "\n\n"), else: ""
      else
        ""
      end

    docs_section =
      if include_workspace_docs? do
        parts =
          [
            case WorkspaceDocs.read_todo(workspace) do
              text when is_binary(text) and text != "" ->
                "### Workspace todo.md\n" <> String.slice(String.trim(text), 0, 2_000)

              _ ->
                nil
            end,
            case WorkspaceDocs.read_containerfile(workspace) do
              {:ok, text} when is_binary(text) and text != "" ->
                "### Workspace Containerfile\n```dockerfile\n" <>
                  String.slice(String.trim(text), 0, 1_500) <> "\n```"

              _ ->
                nil
            end
          ]
          |> Enum.reject(&is_nil/1)

        if parts != [], do: "## Workspace Documents\n\n" <> Enum.join(parts, "\n\n"), else: ""
      else
        ""
      end

    product_graph_section = build_product_graph_context(workspace, directives)

    [
      role_intro,
      repos_line,
      skill_section,
      initiatives_section,
      thread_knowledge_section,
      product_graph_section,
      docs_section,
      summary_section,
      recalled_section,
      refs_section
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp build_product_graph_context(workspace, directives) do
    j_mentions = Map.get(directives, :journey_mentions, [])
    s_mentions = Map.get(directives, :surface_mentions, [])

    if j_mentions == [] and s_mentions == [] do
      ""
    else
      graph =
        case Journeys.workspace_graph(workspace.id) do
          {:ok, g} -> g
          _ -> nil
        end

      journey_lines =
        Enum.flat_map(j_mentions, fn %{journey_id: jid} ->
          case Journeys.get_journey(workspace.id, jid) do
            {:ok, %{record: j, steps: steps}} ->
              step_chain =
                Enum.map_join(steps, " → ", fn st ->
                  st["screen_id"] || st["surface_id"] || st["id"] || "step"
                end)

              [
                "- **#{j.journey_id} (#{j.title})** [#{j.status}]: actor=#{j.actor || "user"}; steps=#{j.step_count}; chain=#{step_chain}"
              ]

            _ ->
              []
          end
        end)

      surface_lines =
        Enum.flat_map(s_mentions, fn %{screen_id: sid} ->
          case Journeys.get_surface(workspace.id, sid) do
            {:ok, %{record: s}} ->
              hood = graph && Graph.surface_neighborhood(graph, sid)
              radius = graph && Graph.blast_radius(graph, [sid])

              upstream =
                case hood && hood.upstream_edges do
                  list when is_list(list) and list != [] ->
                    Enum.map_join(list, ", ", & &1.from_surface_id)

                  _ ->
                    "entry"
                end

              downstream =
                case hood && hood.downstream_edges do
                  list when is_list(list) and list != [] ->
                    Enum.map_join(list, ", ", &(&1.to_surface_id || "exit"))

                  _ ->
                    "exit"
                end

              affected = (radius && radius.affected_journeys) || []

              [
                "- **#{s.screen_id} (#{s.name})** [#{s.repository || "unassigned"} #{s.route_pattern || ""} · #{s.polish_state}]: upstream=[#{upstream}] downstream=[#{downstream}] journeys=[#{Enum.join(affected, ", ")}]"
              ]

            _ ->
              []
          end
        end)

      lines = journey_lines ++ surface_lines

      if lines == [],
        do: "",
        else: "## Referenced Product Journeys & Surfaces\n" <> Enum.join(lines, "\n")
    end
  end

  defp build_llm_messages(system_prompt, context, prompt) do
    history =
      Enum.map(context.recent_messages, fn msg ->
        role = if msg.role == "user", do: "user", else: "assistant"

        att_text =
          msg.attachments
          |> Enum.map(fn att ->
            if is_binary(att.vision_summary) and att.vision_summary != "",
              do: "\n[Attachment #{att.filename} — Vision summary: #{att.vision_summary}]",
              else: "\n[Attachment #{att.filename}]"
          end)
          |> Enum.join("")

        prefix = if role == "assistant", do: "[#{msg.author}] ", else: ""
        %{"role" => role, "content" => prefix <> String.trim(msg.body || "") <> att_text}
      end)

    # Avoid duplicating the latest prompt if it was already persisted as the last recent message
    already_last? =
      case List.last(history) do
        %{"role" => "user", "content" => c} ->
          c == String.trim(prompt) or
            String.starts_with?(c, String.trim(prompt) <> "\n[Attachment ")

        _ ->
          false
      end

    tail = if already_last?, do: [], else: [%{"role" => "user", "content" => prompt}]
    [%{"role" => "system", "content" => system_prompt} | history] ++ tail
  end
end
