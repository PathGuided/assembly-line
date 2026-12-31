defmodule FactoryHarnessUi.ContainerGenerator do
  @moduledoc """
  Scans all repositories in a workspace read-only to synthesize, refine, and
  repair a per-workspace toolchain-only Podman `Containerfile`.
  """

  alias FactoryHarnessUi.{Repo, UtilityModel, WorkspaceDocs, Workspaces}
  alias FactoryHarnessUi.Workspaces.Workspace

  @manifest_files ~w(mix.exs Cargo.toml package.json pyproject.toml requirements.txt go.mod Gemfile .tool-versions mise.toml)

  @doc "Inspects top-level manifests across `workspace.repo_paths` read-only."
  def scan_workspace_manifests(%Workspace{repo_paths: paths}) do
    Enum.map(paths, fn repo ->
      found =
        @manifest_files
        |> Enum.flat_map(fn name ->
          path = Path.join(repo, name)

          with {:ok, %{type: :regular}} <- File.lstat(path),
               {:ok, bytes} when is_binary(bytes) <-
                 File.open(path, [:binary, :read], &IO.binread(&1, 1_500)) do
            [%{file: name, excerpt: String.replace_invalid(bytes)}]
          else
            {:ok, :eof} -> [%{file: name, excerpt: ""}]
            _ -> []
          end
        end)

      stacks = detect_stacks(Enum.map(found, & &1.file))

      %{
        repo: Path.basename(repo),
        path: repo,
        manifests: found,
        stacks: stacks
      }
    end)
  end

  @doc """
  Auto-generates a toolchain-only Podman `Containerfile` for `workspace` using AI
  (with a clean deterministic multi-stack fallback when offline) and persists it
  via `WorkspaceDocs.write_containerfile/3`.
  """
  def generate(%Workspace{} = workspace, opts \\ []) do
    scan = scan_workspace_manifests(workspace)
    stacks = scan |> Enum.flat_map(& &1.stacks) |> Enum.uniq()
    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(workspace)

    sys =
      """
      You generate a clean, reproducible, toolchain-only Podman Containerfile for a multi-repository developer workspace.
      Rules:
      - Return ONLY the Containerfile text (no markdown fences, no commentary).
      - Base on `FROM docker.io/library/debian:bookworm-slim` (or official slim Linux base).
      - Install ONLY language runtimes, compilers, build essentials, git, curl, ca-certificates, and system libraries required by the detected stacks.
      - NEVER `COPY .` repository source code into the image; repositories are mounted or cloned at run time under `/workspace`.
      - Set `WORKDIR /workspace`.
      """
      |> String.trim()

    summary =
      Enum.map_join(scan, "\n\n", fn entry ->
        files =
          Enum.map_join(entry.manifests, "\n", fn m ->
            "File: #{m.file}\n#{m.excerpt}"
          end)

        "Repo: #{entry.repo} (stacks: #{Enum.join(entry.stacks, ", ")})\n#{files}"
      end)

    {content, used_model} =
      case UtilityModel.complete(
             workspace,
             sys,
             "Workspace: #{workspace.name}\n\n#{summary}",
             opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 1_400)
           ) do
        {:ok, %{content: generated, model: m}} ->
          {clean_containerfile(generated), m}

        {:error, _} ->
          {deterministic_containerfile(workspace, stacks), "deterministic"}
      end

    with {:ok, saved} <- WorkspaceDocs.write_containerfile(workspace, content, opts) do
      meta =
        Map.merge(workspace.container_meta || %{}, %{
          "source_repos" => Enum.map(scan, & &1.repo),
          "detected_stacks" => stacks,
          "last_generated_at" =>
            DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
          "last_generator_model" => used_model
        })

      _ = update_container_meta(workspace, meta)
      {:ok, %{content: saved, stacks: stacks, model: used_model}}
    end
  end

  @doc "Refines the workspace `Containerfile` from a natural-language instruction."
  def refine(%Workspace{} = workspace, instruction, opts \\ []) when is_binary(instruction) do
    current =
      case WorkspaceDocs.read_containerfile(workspace, opts) do
        {:ok, content} -> content
        _ -> deterministic_containerfile(workspace, [])
      end

    model = Keyword.get(opts, :model) || Workspaces.effective_conversation_model(workspace)

    sys =
      """
      You modify an existing workspace Podman Containerfile according to the user's request.
      Return ONLY the complete updated Containerfile (no markdown fences, no commentary).
      Keep it toolchain-only (never COPY repository source code into the image) and preserve `WORKDIR /workspace`.
      """
      |> String.trim()

    user =
      "Current Containerfile:\n\n#{current}\n\n---\nRequested change:\n#{String.trim(instruction)}"

    case UtilityModel.complete(
           workspace,
           sys,
           user,
           opts |> Keyword.put(:model, model) |> Keyword.put_new(:max_tokens, 1_400)
         ) do
      {:ok, %{content: updated, model: used_model}} ->
        cleaned = clean_containerfile(updated)
        {:ok, %{previous: current, proposed: cleaned, model: used_model}}

      {:error, _} ->
        comment =
          "# Requested adjustment: " <>
            String.replace(String.trim(instruction), ~r/\R/u, "\n# ") <> "\n"

        {:ok,
         %{
           previous: current,
           proposed: String.trim_trailing(current) <> "\n" <> comment,
           model: "deterministic"
         }}
    end
  end

  @doc "Asks AI to repair the workspace `Containerfile` given a failing Podman build log."
  def repair_from_error(%Workspace{} = workspace, build_log, opts \\ [])
      when is_binary(build_log) do
    case refine(
           workspace,
           "Fix the following Podman build failure while keeping all required workspace toolchains:\n\n#{String.slice(build_log, -3_000, 3_000)}",
           opts
         ) do
      {:ok, %{model: "deterministic"}} -> {:error, :repair_unavailable}
      result -> result
    end
  end

  defp update_container_meta(workspace, meta) do
    workspace
    |> Ecto.Changeset.change(container_meta: meta)
    |> Repo.update()
  end

  defp detect_stacks(filenames) do
    []
    |> then(fn s -> if "mix.exs" in filenames, do: ["Elixir / Erlang" | s], else: s end)
    |> then(fn s -> if "Cargo.toml" in filenames, do: ["Rust" | s], else: s end)
    |> then(fn s -> if "package.json" in filenames, do: ["Node.js" | s], else: s end)
    |> then(fn s ->
      if "pyproject.toml" in filenames or "requirements.txt" in filenames,
        do: ["Python" | s],
        else: s
    end)
    |> then(fn s -> if "go.mod" in filenames, do: ["Go" | s], else: s end)
    |> then(fn s -> if "Gemfile" in filenames, do: ["Ruby" | s], else: s end)
    |> Enum.reverse()
  end

  defp deterministic_containerfile(workspace, stacks) do
    extra_steps =
      stacks
      |> Enum.map(fn
        "Elixir / Erlang" ->
          "# Elixir / Erlang toolchain\nRUN apt-get update && apt-get install -y --no-install-recommends elixir erlang-dev && rm -rf /var/lib/apt/lists/*"

        "Rust" ->
          "# Rust toolchain\nRUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal\nENV PATH=\"/root/.cargo/bin:${PATH}\""

        "Node.js" ->
          "# Node.js toolchain\nRUN apt-get update && apt-get install -y --no-install-recommends nodejs npm && rm -rf /var/lib/apt/lists/*"

        "Python" ->
          "# Python toolchain\nRUN apt-get update && apt-get install -y --no-install-recommends python3 python3-pip python3-venv && rm -rf /var/lib/apt/lists/*"

        "Go" ->
          "# Go toolchain\nRUN apt-get update && apt-get install -y --no-install-recommends golang-go && rm -rf /var/lib/apt/lists/*"

        _ ->
          nil
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n\n")

    body =
      """
      # Workspace environment Containerfile for #{workspace.name}
      # Toolchain-only image: repositories are mounted or cloned at run time under /workspace.
      FROM docker.io/library/debian:bookworm-slim

      RUN apt-get update && apt-get install -y --no-install-recommends \\
          bash ca-certificates curl git build-essential pkg-config libssl-dev sqlite3 \\
          && rm -rf /var/lib/apt/lists/*

      #{extra_steps}

      WORKDIR /workspace
      """
      |> String.replace(~r/\n{3,}/, "\n\n")

    String.trim(body) <> "\n"
  end

  defp clean_containerfile(text) do
    text
    |> String.trim()
    |> String.replace(~r/\A```[a-zA-Z0-9_-]*\s*\n/, "")
    |> String.replace(~r/\n```\z/, "")
    |> then(&(&1 <> "\n"))
  end
end
