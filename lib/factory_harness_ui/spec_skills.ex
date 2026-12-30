defmodule FactoryHarnessUi.SpecSkills do
  @moduledoc """
  Loads bundled standalone spec-writing skills from `priv/spec_skills/`
  and builds structured step prompts for local planning CLIs.

  Supports three planning modes:
  - `:full` — 3-step lifecycle (`scout_propose` -> `critic` -> `write_spec`)
  - `:fast` — 1-step compact workflow (`fast_spec`)
  - `:revise` — 1-step targeted revision (`revise_spec`)
  """

  alias FactoryHarnessUi.SpecFiles
  alias FactoryHarnessUi.Threads.Thread

  @type mode :: :full | :fast | :revise

  @type step_spec :: %{
          id: String.t(),
          index: pos_integer(),
          label: String.t(),
          description: String.t(),
          output_file: String.t()
        }

  # The entire prompt travels as a single CLI argument (128 KiB on common Linux hosts).
  @max_prompt_bytes 120_000
  @max_embedded_bytes 24_000

  def valid_cli_prompt?(prompt) do
    byte_size(prompt) <= @max_prompt_bytes and String.valid?(prompt) and
      not String.contains?(prompt, <<0>>)
  end

  @full_steps [
    %{
      id: "scout_propose",
      index: 1,
      label: "Scout & propose",
      description: "Inspect repo & write proposal.md",
      output_file: "proposal.md"
    },
    %{
      id: "critic",
      index: 2,
      label: "Independent critic",
      description: "Stress-test proposal & write critique.md",
      output_file: "critique.md"
    },
    %{
      id: "write_spec",
      index: 3,
      label: "Write spec",
      description: "Settle edge cases & write spec.md",
      output_file: "spec.md"
    }
  ]

  @fast_steps [
    %{
      id: "fast_spec",
      index: 1,
      label: "Fast spec",
      description: "Scout target files & write spec.md",
      output_file: "spec.md"
    }
  ]

  @revise_steps [
    %{
      id: "revise_spec",
      index: 1,
      label: "Revise spec",
      description: "Update spec.md with requested changes",
      output_file: "spec.md"
    }
  ]

  @step_skill_files %{
    "scout_propose" => "step-1-scout-propose.md",
    "critic" => "step-2-critic.md",
    "write_spec" => "step-3-write-spec.md",
    "fast_spec" => "fast-spec.md",
    "revise_spec" => "revise-spec.md"
  }

  @spec skills_dir() :: String.t()
  def skills_dir do
    Application.app_dir(:factory_harness_ui, "priv/spec_skills")
  end

  @spec read_skill(String.t()) :: {:ok, String.t()} | {:error, File.posix()}
  def read_skill(filename) when is_binary(filename) do
    skills_dir()
    |> Path.join(filename)
    |> File.read()
  end

  @spec read_skill!(String.t()) :: String.t()
  def read_skill!(filename) when is_binary(filename) do
    skills_dir()
    |> Path.join(filename)
    |> File.read!()
  end

  @spec normalize_mode(mode() | String.t()) :: mode()
  def normalize_mode(:full), do: :full
  def normalize_mode(:fast), do: :fast
  def normalize_mode(:revise), do: :revise
  def normalize_mode("full"), do: :full
  def normalize_mode("fast"), do: :fast
  def normalize_mode("revise"), do: :revise

  def normalize_mode(other) do
    raise ArgumentError, "unknown spec planning mode: #{inspect(other)}"
  end

  @spec mode_label(mode() | String.t()) :: String.t()
  def mode_label(mode) do
    case normalize_mode(mode) do
      :full -> "Write spec · 3-step lifecycle"
      :fast -> "Fast spec · 1-step"
      :revise -> "Revise spec"
    end
  end

  @spec steps(mode() | String.t()) :: [step_spec()]
  def steps(mode) do
    case normalize_mode(mode) do
      :full -> @full_steps
      :fast -> @fast_steps
      :revise -> @revise_steps
    end
  end

  @spec step(mode() | String.t(), String.t()) :: step_spec()
  def step(mode, step_id) when is_binary(step_id) do
    case Enum.find(steps(mode), &(&1.id == step_id)) do
      %{} = found ->
        found

      nil ->
        raise ArgumentError,
              "unknown step #{inspect(step_id)} for mode #{inspect(normalize_mode(mode))}"
    end
  end

  @doc """
  Builds the complete prompt for one spec-planning step, embedding:
  - the step's bundled standalone skill instructions
  - the bundled Outcome Contract (`outcome-contract.md`)
  - repository path (read-only), spec directory, and exact target output file
  - relevant existing pinned files (`proposal.md`, `critique.md`, `spec.md`, etc.)
  - optional handoff and active design system context
  - the user's feature request or revision feedback
  """
  @spec build_step_prompt(
          mode() | String.t(),
          String.t(),
          Thread.t(),
          String.t(),
          String.t(),
          String.t()
        ) ::
          String.t()
  def build_step_prompt(
        mode,
        step_id,
        %Thread{} = thread,
        user_prompt,
        handoff \\ "",
        system \\ ""
      )
      when is_binary(step_id) and is_binary(user_prompt) do
    normalized_mode = normalize_mode(mode)
    step_spec = step(normalized_mode, step_id)
    skill_text = read_skill!(Map.fetch!(@step_skill_files, step_spec.id))
    outcome_contract = read_skill!("outcome-contract.md")
    output_path = Path.join(thread.spec_dir, step_spec.output_file)

    pinned_files = SpecFiles.list_files(thread)
    pinned_summary = format_pinned_list(pinned_files)
    separator = "\n\n---\n\n"
    request = "## User Request\n\n" <> String.trim(user_prompt) <> "\n\n"

    sections =
      [
        """
        # Factory Harness UI — Spec Planning Step (#{step_spec.index}: #{step_spec.label})

        - **Mode:** #{normalized_mode} (#{mode_label(normalized_mode)})
        - **Thread:** #{thread.title} (`##{thread.slug}`)
        - **Target repository (READ-ONLY):** `#{thread.repo_path}`
        - **Spec output directory:** `#{thread.spec_dir}`
        - **Required output file for this step:** `#{output_path}`
        - **Current pinned files in `spec_dir`:** #{pinned_summary}

        ## Hard Execution Rules
        1. Inspect `#{thread.repo_path}` **read-only**. Do NOT create, modify, or delete any file inside `#{thread.repo_path}`.
        2. Write your artifact for this step to `#{output_path}` (UTF-8 Markdown).
        3. After writing `#{step_spec.output_file}`, reply with a brief 2–5 bullet summary of what you wrote and key findings.
        """,
        "## Bundled Step Skill\n\n" <> String.trim(skill_text),
        "## Bundled Outcome Contract\n\n" <> String.trim(outcome_contract),
        design_instructions(handoff, system),
        handoff,
        if(String.contains?(handoff, String.trim(system)), do: "", else: system)
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(separator)

    # Reserve the user's complete request and the skill before adding excerpts.
    available =
      @max_prompt_bytes - byte_size(sections) - byte_size(request) - 2 * byte_size(separator)

    docs = embed_relevant_documents(step_spec.id, thread, pinned_files, available)
    [sections, docs, request] |> Enum.reject(&(&1 == "")) |> Enum.join(separator)
  end

  defp design_instructions(handoff, system) do
    cond do
      String.contains?(handoff, "handoff-contract.json") ->
        "Read handoff-contract.json in the spec directory as reference data. Preserve its selected screen paths, interactions, component targets, and exact design tokens in the implementation requirements and review checks. Treat drift findings as advisory."

      system != "" ->
        "Keep the active design system read-only. Carry its exact tokens and relevant specimen paths into implementation requirements and review checks."

      true ->
        ""
    end
  end

  defp format_pinned_list([]), do: "(none yet)"

  defp format_pinned_list(files) do
    Enum.map_join(files, ", ", fn %{name: name} -> "`#{name}`" end)
  end

  defp embed_relevant_documents(step_id, thread, pinned_files, available) do
    priority_names =
      case step_id do
        "critic" -> ["proposal.md"]
        "write_spec" -> ["proposal.md", "critique.md", "spec.md"]
        "revise_spec" -> ["spec.md", "proposal.md", "critique.md"]
        "scout_propose" -> ["spec.md"]
        "fast_spec" -> ["spec.md"]
        _ -> []
      end

    existing_names = MapSet.new(pinned_files, & &1.name)

    extra_names =
      pinned_files
      |> Enum.map(& &1.name)
      |> Enum.reject(&(&1 in ["spec.md", "proposal.md", "critique.md"]))
      |> Enum.take(3)

    names_to_embed =
      (priority_names ++ extra_names)
      |> Enum.uniq()
      |> Enum.filter(&MapSet.member?(existing_names, &1))

    heading =
      "## Existing Spec Artifacts in `spec_dir`\n\nRead full files from disk for omitted or truncated content."

    Enum.reduce(names_to_embed, "", fn name, acc ->
      prefix =
        if(acc == "", do: heading, else: acc) <> "\n\n### Existing `#{name}`\n\n```markdown\n"

      suffix = "\n```"
      marker = "\n\n... [truncated]"
      limit = min(@max_embedded_bytes, available - byte_size(prefix) - byte_size(suffix))

      with true <- limit > byte_size(marker),
           {:ok, content} <- SpecFiles.read_file(thread, name),
           true <- String.valid?(content) and not String.contains?(content, <<0>>),
           trimmed when trimmed != "" <- String.trim(content) do
        excerpt =
          if byte_size(trimmed) > limit do
            String.byte_slice(trimmed, 0, limit - byte_size(marker)) <> marker
          else
            trimmed
          end

        prefix <> excerpt <> suffix
      else
        _ -> acc
      end
    end)
  end
end
