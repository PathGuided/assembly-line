defmodule FactoryHarnessUi.Skills.DryRun do
  @moduledoc """
  Bounded, strictly read-only dry-run sandbox for testing a draft `SKILL.md`
  against a sample task prompt without modifying any workspace or repo files.

  Security properties:
  - Validates the candidate `SKILL.md` through `Skills.Frontmatter.validate_document/2`.
  - Exposes ONLY Tier-1 read-only `Toolbox` tools confined to the workspace
    (`list_repo_files`, `read_repo_file`, `list_journeys`, `inspect_journey`,
    `inspect_surface`, `surface_connections`) — never file writes, shell commands,
    or secret values.
  - Reports declared-secret readiness metadata (`missing` vs `configured`) without
    ever reading plaintext values from `WorkspaceSecrets`.
  - Bounded to `@max_tool_rounds` (3) rounds.
  """

  alias FactoryHarnessUi.{Models, Skills, Toolbox, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Skills.Frontmatter
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_tool_rounds 3
  @max_prompt_chars 4_000
  @allowed_dry_run_tools MapSet.new([
                           "list_repo_files",
                           "read_repo_file",
                           "list_journeys",
                           "inspect_journey",
                           "inspect_surface",
                           "surface_connections"
                         ])

  @spec allowed_tools() :: [String.t()]
  def allowed_tools, do: @allowed_dry_run_tools |> MapSet.to_list() |> Enum.sort()

  @doc """
  Simulates executing `draft_content` (`SKILL.md`) for `slug` against `sample_prompt`
  inside a read-only sandbox.

  Options:
  - `:repo` — optional repository basename (must belong to `workspace.repo_paths`)
  - `:model` — override model key
  - `:complete_fn` — optional 4-arity `(workspace, sys, prompt, opts)` override for tests
  """
  @spec run(Workspace.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def run(%Workspace{} = ws, slug, draft_content, sample_prompt, opts \\ [])
      when is_binary(slug) and is_binary(draft_content) and is_binary(sample_prompt) do
    trimmed_prompt = String.trim(sample_prompt)

    cond do
      not Frontmatter.valid_slug?(slug) ->
        {:error, :invalid_slug}

      trimmed_prompt == "" or String.length(trimmed_prompt) > @max_prompt_chars ->
        {:error, :invalid_prompt}

      true ->
        with {:ok, doc} <- Frontmatter.validate_document(slug, draft_content),
             {:ok, repo_path} <- resolve_optional_repo(ws, Keyword.get(opts, :repo)) do
          readiness = Skills.secret_readiness(ws, doc.declared_secrets)
          model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(ws)
          system_prompt = build_system_prompt(ws, doc, readiness, repo_path)

          messages = [
            %{"role" => "system", "content" => system_prompt},
            %{"role" => "user", "content" => trimmed_prompt}
          ]

          tools =
            if Models.supports_tools?(model) or Keyword.get(opts, :enable_tools, false) do
              dry_run_tool_definitions()
            else
              []
            end

          ctx = %{workspace: ws, thread: %{repo_path: repo_path}, dry_run: true}

          case run_loop(model, messages, tools, ctx, opts, 0, []) do
            {:ok, %{content: output, model: used_model, tools_used: tools_used}} ->
              est_tokens =
                div(
                  byte_size(system_prompt) + byte_size(trimmed_prompt) + byte_size(output),
                  4
                )

              {:ok,
               %{
                 slug: slug,
                 model: used_model || model,
                 output: output,
                 tools_used: tools_used,
                 secret_readiness: readiness,
                 rendered_system_prompt: system_prompt,
                 estimated_tokens: est_tokens,
                 repo: repo_path && Path.basename(repo_path)
               }}

            {:error, reason} ->
              {:error, reason}
          end
        end
    end
  end

  defp run_loop(model, messages, tools, ctx, opts, round, tools_used) do
    complete_fn =
      Keyword.get(opts, :complete_fn) ||
        Application.get_env(:factory_harness_ui, :skills_dry_run_complete_fn) ||
        (&UtilityModel.complete_message/4)

    call_opts =
      opts
      |> Keyword.drop([:complete_fn, :repo, :enable_tools])
      |> Keyword.put(:model, model)
      |> Keyword.put(:messages, messages)
      |> Keyword.put(:tools, if(round < @max_tool_rounds, do: tools, else: []))
      |> Keyword.put_new(:max_tokens, 1_200)

    case complete_fn.(ctx.workspace, "", "", call_opts) do
      {:ok, %{tool_calls: calls} = msg}
      when is_list(calls) and calls != [] and round < @max_tool_rounds ->
        assistant_msg = %{
          "role" => "assistant",
          "content" => msg.content || "",
          "tool_calls" => calls
        }

        {tool_messages, next_used} =
          Enum.map_reduce(calls, tools_used, fn call, acc ->
            name = get_in(call, ["function", "name"]) || ""
            args = decode_args(get_in(call, ["function", "arguments"]))

            {result, used} =
              if MapSet.member?(@allowed_dry_run_tools, name) do
                res =
                  case Toolbox.execute_read_tool(name, args, ctx) do
                    {:ok, data} ->
                      case Jason.encode(data) do
                        {:ok, encoded} -> encoded
                        {:error, _} -> Jason.encode!(%{error: "not_previewable"})
                      end

                    {:error, err} ->
                      Jason.encode!(%{error: inspect(err)})
                  end

                {res, acc ++ [name]}
              else
                {Jason.encode!(%{error: "tool_not_permitted_in_dry_run", tool: name}), acc}
              end

            tool_msg = %{
              "role" => "tool",
              "tool_call_id" => call["id"] || "dry_call_#{round}",
              "content" => result
            }

            {tool_msg, used}
          end)

        run_loop(
          model,
          messages ++ [assistant_msg | tool_messages],
          tools,
          ctx,
          opts,
          round + 1,
          Enum.uniq(next_used)
        )

      {:ok, %{content: content, model: used_model}} when is_binary(content) and content != "" ->
        {:ok, %{content: content, model: used_model, tools_used: tools_used}}

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :empty_response}
    end
  end

  defp dry_run_tool_definitions do
    Toolbox.conversation_tool_definitions()
    |> Enum.filter(fn defn ->
      MapSet.member?(@allowed_dry_run_tools, get_in(defn, ["function", "name"]))
    end)
  end

  defp build_system_prompt(ws, doc, readiness, repo_path) do
    secrets_status =
      cond do
        readiness.declared == [] ->
          "Declared secrets: none."

        readiness.ready? ->
          "Declared secrets (#{Enum.join(readiness.declared, ", ")}): all configured in Workspace Secrets (values are NOT exposed during dry-run)."

        true ->
          "Declared secrets: configured=[#{Enum.join(readiness.configured, ", ")}], missing=[#{Enum.join(readiness.missing, ", ")}] (values are NOT exposed during dry-run)."
      end

    repo_line =
      if repo_path,
        do: "Focused repository: #{Path.basename(repo_path)}",
        else: "Bound repositories: #{Enum.map_join(ws.repo_paths || [], ", ", &Path.basename/1)}"

    """
    You are running a READ-ONLY DRY-RUN preview of PAL skill `/#{doc.name}` inside workspace "#{ws.name}".
    Do NOT claim to have edited files, run shell commands, or accessed secret values.
    Explain concretely how you would follow the skill instructions for the user's sample prompt, which files/checks you inspected (using read-only tools if helpful), and highlight any ambiguity, missing secrets, or gaps in the skill instructions.

    #{repo_line}
    #{secrets_status}

    ## Skill Metadata
    - Name: /#{doc.name}
    - Description: #{doc.description}
    #{if doc.argument_hint, do: "- Argument hint: #{doc.argument_hint}\n", else: ""}
    ## Skill Instructions
    #{doc.body}
    """
    |> String.trim()
  end

  defp resolve_optional_repo(_ws, nil), do: {:ok, nil}
  defp resolve_optional_repo(_ws, ""), do: {:ok, nil}

  defp resolve_optional_repo(%Workspace{repo_paths: paths}, repo_name)
       when is_binary(repo_name) do
    case Enum.filter(paths || [], &(Path.basename(&1) == repo_name)) do
      [single] -> {:ok, single}
      [] -> {:error, :repo_not_in_workspace}
      _many -> {:error, :ambiguous_repository}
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
end
