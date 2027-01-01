defmodule FactoryHarnessUi.Skills.Authoring do
  @moduledoc """
  Conversational AI authoring assistant for `SKILL.md` bundles.

  Generates, revises, and repairs `SKILL.md` candidates using PAL's workspace
  conversation model (`UtilityModel.complete/4`) and ALWAYS validates every
  candidate through `FactoryHarnessUi.Skills.Frontmatter.validate_document/2`
  before returning it to the caller — invalid AI output is never applied silently.
  """

  alias FactoryHarnessUi.{Skills, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Skills.Frontmatter
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_brief_chars 4_000
  @max_content_bytes 262_144

  @system_prompt """
  You author canonical SKILL.md files for PathGuided Assembly Line (PAL).
  Return ONLY the complete raw SKILL.md file content with no surrounding markdown code fences or commentary.

  Strict frontmatter contract (every rule is mandatory):
  1. Start on line 1 with `---` and close frontmatter with `---` using LF line endings only.
  2. Allowed frontmatter keys ONLY: `name`, `description`, `argument-hint`, `secrets`.
  3. Required keys: `name` (must equal the exact bundle slug given) and `description` (single-line unquoted, <= 500 chars).
  4. Use exact `: ` separator, no tabs, no quotes around scalars, no block scalars (`|`, `>`), no trailing spaces.
  5. Optional `secrets` MUST be a closed flow array of uppercase env var names only, e.g. `secrets: [STRIPE_KEY, SENTRY_TOKEN]`. Never include secret values or `=` assignments, and never use reserved OS/runtime names (PATH, HOME, LD_*, GIT_*, OPENROUTER_API_KEY, etc.).
  6. After the closing `---`, write clear, actionable Markdown instructions (`# Title`, `## When to use`, `## Steps`, `## Verification`).
  """

  @doc """
  Drafts a fresh `SKILL.md` candidate for `slug` from a plain-English `brief`.
  """
  @spec draft_from_brief(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, %{content: String.t(), document: Frontmatter.document(), model: String.t()}}
          | {:error, term()}
  def draft_from_brief(%Workspace{} = ws, slug, brief, opts \\ [])
      when is_binary(slug) and is_binary(brief) do
    trimmed = String.trim(brief)

    cond do
      not Frontmatter.valid_slug?(slug) ->
        {:error, :invalid_slug}

      trimmed == "" or String.length(trimmed) > @max_brief_chars ->
        {:error, :invalid_brief}

      true ->
        prompt =
          """
          Create a new SKILL.md for bundle slug `#{slug}`.
          Workspace: #{ws.name}
          Bound repositories: #{repo_list(ws)}

          User brief:
          #{trimmed}
          """
          |> String.trim()

        generate_and_validate(ws, slug, prompt, opts)
    end
  end

  @doc """
  Revises an existing `SKILL.md` draft according to `instruction`, returning a
  validated candidate and line-level diff against `current_content`.
  """
  @spec revise_draft(Workspace.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok,
           %{
             content: String.t(),
             document: Frontmatter.document(),
             diff: [map()],
             model: String.t()
           }}
          | {:error, term()}
  def revise_draft(%Workspace{} = ws, slug, current_content, instruction, opts \\ [])
      when is_binary(slug) and is_binary(current_content) and is_binary(instruction) do
    trimmed = String.trim(instruction)

    cond do
      not Frontmatter.valid_slug?(slug) ->
        {:error, :invalid_slug}

      trimmed == "" or String.length(trimmed) > @max_brief_chars ->
        {:error, :invalid_brief}

      byte_size(current_content) > @max_content_bytes ->
        {:error, :file_too_large}

      secret_assignment?(current_content) ->
        {:error, :secret_assignment}

      true ->
        prompt =
          """
          Revise the following SKILL.md for bundle slug `#{slug}` according to the user's instruction.
          Keep `name: #{slug}` exact and preserve valid frontmatter.

          Instruction:
          #{trimmed}

          Current SKILL.md:
          #{current_content}
          """
          |> String.trim()

        with {:ok, res} <- generate_and_validate(ws, slug, prompt, opts) do
          {:ok, Map.put(res, :diff, Skills.diff_lines(current_content, res.content))}
        end
    end
  end

  @doc """
  Revises a fork without losing invocation metadata omitted by the model.
  """
  def remix_draft(ws, source, slug, instruction) do
    # Leave malformed headers in place so revise_draft checks the original
    # secrets field before sending anything to the model.
    base = if source.document, do: Frontmatter.rename(source, slug), else: source.content

    with {:ok, candidate} <- revise_draft(ws, slug, base, instruction),
         {:ok, content} <- retain_metadata(source, candidate) do
      cond do
        content == candidate.content ->
          {:ok, candidate}

        byte_size(content) > @max_content_bytes ->
          {:error, :file_too_large}

        true ->
          with {:ok, doc} <- Frontmatter.validate_document(slug, content) do
            {:ok,
             %{
               candidate
               | content: content,
                 document: doc,
                 diff: Skills.diff_lines(base, content)
             }}
          end
      end
    end
  end

  defp retain_metadata(source, %{document: doc, content: content}) do
    content =
      if source.argument_hint && is_nil(doc.argument_hint) do
        String.replace_prefix(content, "---\n", "---\nargument-hint: #{source.argument_hint}\n")
      else
        content
      end

    secrets = Enum.uniq(doc.declared_secrets ++ source.declared_secrets)

    if secrets == doc.declared_secrets do
      {:ok, content}
    else
      Frontmatter.upsert_declared_secrets(doc.name, content, secrets)
    end
  end

  @doc """
  Repairs frontmatter validation errors in `invalid_content` for `slug`, feeding
  exact 1-based validator diagnostics to the model and validating the output.
  """
  @spec fix_validation_errors(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok,
           %{
             content: String.t(),
             document: Frontmatter.document(),
             diff: [map()],
             model: String.t()
           }}
          | {:error, term()}
  def fix_validation_errors(%Workspace{} = ws, slug, invalid_content, opts \\ [])
      when is_binary(slug) and is_binary(invalid_content) do
    cond do
      not Frontmatter.valid_slug?(slug) ->
        {:error, :invalid_slug}

      byte_size(invalid_content) > @max_content_bytes ->
        {:error, :file_too_large}

      secret_assignment?(invalid_content) ->
        {:error, :secret_assignment}

      true ->
        case Frontmatter.validate_document(slug, invalid_content) do
          {:ok, doc} ->
            {:ok, %{content: invalid_content, document: doc, diff: [], model: "validator"}}

          {:error, {:validation, problems}} ->
            diag =
              Enum.map_join(problems, "\n", fn p ->
                "- Line #{p.line || 1} [#{p.code}]: #{p.message}"
              end)

            prompt =
              """
              Fix ALL frontmatter validation problems in this SKILL.md for bundle slug `#{slug}` while preserving the author's intent and body instructions.

              Validation errors:
              #{diag}

              Current SKILL.md:
              #{invalid_content}
              """
              |> String.trim()

            with {:ok, res} <- generate_and_validate(ws, slug, prompt, opts) do
              {:ok, Map.put(res, :diff, Skills.diff_lines(invalid_content, res.content))}
            end
        end
    end
  end

  # --- Internal -----------------------------------------------------------

  # Check before parsing. A malformed fence or CRLF can stop validation
  # before it reaches the secrets field in a draft submitted for repair.
  defp secret_assignment?(content) do
    [header | _] = :binary.split(String.trim_leading(content), "\n---")
    Regex.match?(~r/^[ \t]*secrets[ \t]*:[^\r\n]*[=:]/m, header)
  end

  defp generate_and_validate(ws, slug, prompt, opts) do
    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(ws)

    complete_fn =
      Keyword.get(opts, :complete_fn) ||
        Application.get_env(:factory_harness_ui, :skills_authoring_complete_fn) ||
        (&UtilityModel.complete/4)

    call_opts =
      opts
      |> Keyword.drop([:complete_fn])
      |> Keyword.put(:model, model)
      |> Keyword.put_new(:max_tokens, 1_800)

    case complete_fn.(ws, String.trim(@system_prompt), prompt, call_opts) do
      {:ok, %{content: raw, model: used_model}} when is_binary(raw) ->
        candidate = normalize_candidate(raw)

        if byte_size(candidate) > @max_content_bytes do
          {:error, :file_too_large}
        else
          case Frontmatter.validate_document(slug, candidate) do
            {:ok, doc} ->
              {:ok, %{content: candidate, document: doc, model: used_model || model}}

            {:error, {:validation, problems}} ->
              {:error, {:invalid_candidate, problems, candidate}}
          end
        end

      {:ok, _} ->
        {:error, :empty_response}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp normalize_candidate(raw) do
    text =
      raw
      |> String.trim()
      |> strip_outer_code_fence()
      |> String.replace("\r\n", "\n")
      |> String.replace("\r", "\n")
      |> String.trim_leading("\uFEFF")

    if String.ends_with?(text, "\n"), do: text, else: text <> "\n"
  end

  defp strip_outer_code_fence(text) do
    lines = String.split(text, "\n")

    case lines do
      [first | rest] when rest != [] ->
        if Regex.match?(~r/\A```[a-zA-Z0-9_-]*\s*\z/, first) and List.last(rest) == "```" do
          rest |> Enum.drop(-1) |> Enum.join("\n")
        else
          text
        end

      _ ->
        text
    end
  end

  defp repo_list(%Workspace{repo_paths: paths}) when is_list(paths) and paths != [] do
    Enum.map_join(paths, ", ", &Path.basename/1)
  end

  defp repo_list(_), do: "none"
end
