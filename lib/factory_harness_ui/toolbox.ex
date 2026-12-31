defmodule FactoryHarnessUi.Toolbox do
  @moduledoc """
  Unified Tool & Skill Registry and deterministic directive resolver for
  PathGuided Assembly Line.

  Separates capabilities into three safety tiers:
  - `:read_only` — safe retrieval and inspection tools callable by Conversation models and `@model` summons.
  - `:scoped_proposal` — structured workspace proposals (create spec/design/epic, patch todo/Containerfile).
  - `:heavy_skill` — multi-step bundled or workspace skills executed via `PlannerRunner` / harness.
  """

  alias FactoryHarnessUi.{
    ChatAttachments,
    ModelCatalog,
    ModelPreferences,
    Models,
    Search,
    Threads,
    Workspaces
  }

  alias FactoryHarnessUi.Workspaces.Workspace

  @type tier :: :read_only | :scoped_proposal | :heavy_skill

  @type tool_spec :: %{
          id: String.t(),
          label: String.t(),
          description: String.t(),
          tier: tier(),
          kind: :tool | :skill,
          requires_vision?: boolean(),
          source_path: String.t() | nil
        }

  @read_only_tools [
    %{
      id: "code-search",
      label: "Code search",
      description: "Search code and symbols across workspace repositories",
      tier: :read_only,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "thread-search",
      label: "Thread history search",
      description: "Search full thread history and other workspace channels via FTS5 + semantic RAG",
      tier: :read_only,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "read-file",
      label: "Read repo file",
      description: "Read a file inside one of the workspace's bound repositories",
      tier: :read_only,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "git-diff",
      label: "Git status & diff",
      description: "Inspect branch status and uncommitted changes in a workspace repository",
      tier: :read_only,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "inspect-image",
      label: "Inspect image attachment",
      description: "Run the Image Analysis (Vision) model on an attached screenshot with a specific question",
      tier: :read_only,
      kind: :tool,
      requires_vision?: true,
      source_path: nil
    }
  ]

  @proposal_tools [
    %{
      id: "create-spec",
      label: "Create spec",
      description: "Propose and pre-populate a new Spec thread from this conversation",
      tier: :scoped_proposal,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "create-design",
      label: "Create design",
      description: "Propose and pre-populate a new Design thread from this conversation",
      tier: :scoped_proposal,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "create-epic",
      label: "Create epic",
      description: "Propose and pre-populate a new Epic from this conversation",
      tier: :scoped_proposal,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "update-todo",
      label: "Update workspace todo",
      description: "Propose an edit to the workspace #general todo.md list",
      tier: :scoped_proposal,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    },
    %{
      id: "update-containerfile",
      label: "Update Containerfile",
      description: "Propose an edit to the per-workspace Podman Containerfile",
      tier: :scoped_proposal,
      kind: :tool,
      requires_vision?: false,
      source_path: nil
    }
  ]

  @bundled_heavy_skills [
    %{
      id: "fast-spec",
      label: "Fast spec",
      description: "Run 1-step spec scouting and write spec.md",
      tier: :heavy_skill,
      kind: :skill,
      requires_vision?: false,
      source_path: "priv/spec_skills/fast-spec.md"
    },
    %{
      id: "write-spec",
      label: "Write spec (3-step)",
      description: "Run full Scout -> Critic -> Write spec lifecycle",
      tier: :heavy_skill,
      kind: :skill,
      requires_vision?: false,
      source_path: "priv/spec_skills/step-1-scout-propose.md"
    },
    %{
      id: "revise-spec",
      label: "Revise spec",
      description: "Update spec.md with targeted revision feedback",
      tier: :heavy_skill,
      kind: :skill,
      requires_vision?: false,
      source_path: "priv/spec_skills/revise-spec.md"
    },
    %{
      id: "architecture-map",
      label: "Architecture map",
      description: "Generate or refresh repository architecture documentation",
      tier: :heavy_skill,
      kind: :skill,
      requires_vision?: false,
      source_path: "priv/skills/architecture-map/SKILL.md"
    }
  ]

  @doc "Lists all available tools and skills, including any `.agents/skills/*/SKILL.md` discovered in `workspace` repos."
  @spec list_all(Workspace.t() | nil) :: [tool_spec()]
  def list_all(workspace \\ nil) do
    discovered = discover_workspace_skills(workspace)

    (@read_only_tools ++ @proposal_tools ++ @bundled_heavy_skills ++ discovered)
    |> Enum.uniq_by(& &1.id)
  end

  @spec find(String.t(), Workspace.t() | nil) :: tool_spec() | nil
  def find(id, workspace \\ nil) when is_binary(id) do
    clean = id |> String.trim() |> String.trim_leading("/") |> String.downcase()
    Enum.find(list_all(workspace), &(String.downcase(&1.id) == clean))
  end

  @doc "Builds autocomplete data for the TipTap rich composer (`@` models/repos/people, `#` channels, `/` skills)."
  def autocomplete_catalog(%Workspace{} = workspace, opts \\ []) do
    preferred = Keyword.get(opts, :preferred_models) || ModelPreferences.list()
    catalog = Keyword.get(opts, :model_catalog) || ModelCatalog.snapshot()
    threads = Keyword.get(opts, :threads) || Threads.list_threads(workspace.id, archived: :all)
    people = Keyword.get(opts, :people) || []

    model_items =
      preferred
      |> Enum.reject(&Models.decision_model?(&1, catalog))
      |> Enum.map(fn key ->
        family = Models.family(key)
        alias_handle = family || (key |> String.split("/") |> List.last())

        %{
          entity: "model",
          id: key,
          alias: alias_handle,
          label: Models.display_name(key),
          sublabel: "#{String.capitalize(Atom.to_string(Models.tier(key, catalog)))} · #{key}"
        }
      end)

    repo_items =
      workspace.repo_paths
      |> Enum.map(fn path ->
        base = Path.basename(path)

        %{
          entity: "repo",
          id: base,
          alias: base,
          label: base,
          sublabel: path
        }
      end)

    person_items =
      Enum.map(people, fn person ->
        name = person[:name] || person["name"] || "Teammate"
        id = person[:id] || person["id"] || name
        handle = name |> String.downcase() |> String.replace(~r/[^a-z0-9_-]/, "")

        %{
          entity: "person",
          id: to_string(id),
          alias: if(handle == "", do: "user", else: handle),
          label: name,
          sublabel: "Workspace member"
        }
      end)

    thread_items =
      Enum.map(threads, fn t ->
        %{
          entity: "thread",
          id: to_string(t.id),
          alias: t.slug,
          label: "##{t.slug}",
          sublabel: t.title
        }
      end)

    thread_type = Keyword.get(opts, :thread_type)

    skill_items =
      list_all(workspace)
      |> Enum.reject(fn item ->
        thread_type in ["research", "design"] and item.id in ["write-spec", "fast-spec"]
      end)
      |> Enum.map(fn item ->
        %{
          entity: "skill",
          id: item.id,
          alias: item.id,
          label: "/#{item.id}",
          sublabel: item.description,
          tier: Atom.to_string(item.tier)
        }
      end)

    %{
      models: model_items,
      repos: repo_items,
      people: person_items,
      threads: thread_items,
      skills: skill_items
    }
  end

  @doc """
  Deterministically resolves composer chips (`metadata["mentions"]`, `metadata["skills"]`)
  plus inline fallback syntax (`@alias`, `#slug`, `/skill`) into concrete model, repo,
  thread, and tool bindings before any LLM runs.
  """
  def parse_composer_directives(body, metadata, %Workspace{} = workspace, opts \\ [])
      when is_binary(body) do
    preferred = Keyword.get(opts, :preferred_models) || ModelPreferences.list()
    catalog = Keyword.get(opts, :model_catalog) || ModelCatalog.snapshot()
    meta = if is_map(metadata), do: metadata, else: %{}
    chips = Map.get(meta, "entities") || Map.get(meta, :entities) || []

    # A typed chip already identifies its target. Only resolve untyped @names as prose.
    typed_aliases =
      for chip <- chips,
          entity_type(chip) in ~w(model person repo),
          name = chip["alias"] || chip[:alias],
          is_binary(name),
          into: MapSet.new(),
          do: String.downcase(name)

    prose =
      Regex.replace(~r/@([a-zA-Z0-9._-]+)\b/, body, fn match, name ->
        if MapSet.member?(typed_aliases, String.downcase(name)), do: "", else: match
      end)

    model_chips =
      chips
      |> Enum.filter(&(entity_type(&1) == "model"))
      |> Enum.map(&resolve_model_chip(&1, preferred, catalog))
      |> Enum.reject(&is_nil/1)

    inline_models =
      if model_chips == [] do
        extract_inline_model_mentions(prose, preferred, catalog)
      else
        []
      end

    model_mentions = Enum.uniq_by(model_chips ++ inline_models, & &1.resolved_key)

    repo_mentions =
      resolve_repo_mentions(prose, chips, workspace)

    thread_mentions =
      resolve_thread_mentions(body, chips, workspace)

    person_mentions =
      chips
      |> Enum.filter(&(entity_type(&1) == "person"))
      |> Enum.map(fn c -> %{user_id: c["id"] || c[:id], label: c["label"] || c[:label]} end)

    skill_directives =
      resolve_skill_directives(body, chips, workspace)

    target_model =
      case model_mentions do
        [first | _] -> first.resolved_key
        [] -> nil
      end

    effective_model = target_model || Workspaces.effective_conversation_model(workspace)

    requires_prepass? =
      (repo_mentions != [] or Enum.any?(skill_directives, &(&1.tier == :read_only))) and
        not Models.supports_tools?(effective_model, catalog)

    %{
      model_mentions: model_mentions,
      repo_mentions: repo_mentions,
      thread_mentions: thread_mentions,
      person_mentions: person_mentions,
      skill_directives: skill_directives,
      target_model_override: target_model,
      requires_retrieval_prepass?: requires_prepass?
    }
  end

  @doc "OpenAI-compatible JSON tool schemas exposed to tool-capable Conversation models."
  def conversation_tool_definitions do
    [
      %{
        "type" => "function",
        "function" => %{
          "name" => "search_thread_history",
          "description" => "Search older messages and notes in this thread or workspace channels.",
          "parameters" => %{
            "type" => "object",
            "properties" => %{
              "query" => %{"type" => "string", "description" => "Keywords or question to search for"}
            },
            "required" => ["query"]
          }
        }
      },
      %{
        "type" => "function",
        "function" => %{
          "name" => "read_repo_file",
          "description" => "Read lines from a file inside one of the workspace repositories.",
          "parameters" => %{
            "type" => "object",
            "properties" => %{
              "repo" => %{"type" => "string", "description" => "Repository folder basename"},
              "path" => %{"type" => "string", "description" => "Relative file path inside the repo"},
              "max_bytes" => %{"type" => "integer", "description" => "Optional max bytes (default 8000)"}
            },
            "required" => ["path"]
          }
        }
      },
      %{
        "type" => "function",
        "function" => %{
          "name" => "list_repo_files",
          "description" => "List files in a directory inside a workspace repository.",
          "parameters" => %{
            "type" => "object",
            "properties" => %{
              "repo" => %{"type" => "string", "description" => "Repository folder basename"},
              "dir" => %{"type" => "string", "description" => "Relative directory (default '.')"}
            }
          }
        }
      },
      %{
        "type" => "function",
        "function" => %{
          "name" => "read_attachment_summary",
          "description" => "Read the cached Vision summary or text content of an attachment in this thread.",
          "parameters" => %{
            "type" => "object",
            "properties" => %{
              "attachment_id" => %{"type" => "integer", "description" => "Attachment ID"}
            },
            "required" => ["attachment_id"]
          }
        }
      }
    ]
  end

  @doc "Executes a Tier 1 read-only tool confined strictly to `workspace` and `thread`."
  def execute_read_tool("search_thread_history", %{"query" => query}, %{workspace: ws})
      when is_binary(query) do
    case Search.query(ws.id, query, "threads") do
      {:ok, %{results: results}} ->
        formatted =
          results
          |> Enum.take(6)
          |> Enum.map(fn r ->
            %{
              thread_id: r[:thread_id] || r["thread_id"],
              title: r[:title] || r["title"],
              excerpt: r[:excerpt] || r["excerpt"] || r[:snippet]
            }
          end)

        {:ok, %{matches: formatted}}

      {:error, reason} ->
        {:ok, %{matches: [], note: "Search unavailable: #{inspect(reason)}"}}
    end
  end

  def execute_read_tool("read_repo_file", args, %{workspace: ws} = ctx) when is_map(args) do
    with {:ok, repo_root} <- resolve_bound_repo(ws, args["repo"], ctx[:thread]),
         {:ok, full_path} <- safe_join_repo(repo_root, args["path"] || ""),
         {:ok, bytes} <- File.read(full_path) do
      max_bytes = min(args["max_bytes"] || 8_000, 24_000)
      excerpt = binary_part(bytes, 0, min(byte_size(bytes), max_bytes))
      {:ok, %{repo: Path.basename(repo_root), path: args["path"], content: excerpt, truncated: byte_size(bytes) > max_bytes}}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  def execute_read_tool("list_repo_files", args, %{workspace: ws} = ctx) when is_map(args) do
    with {:ok, repo_root} <- resolve_bound_repo(ws, args["repo"], ctx[:thread]),
         {:ok, dir_path} <- safe_join_repo(repo_root, args["dir"] || "."),
         {:ok, entries} <- File.ls(dir_path) do
      filtered =
        entries
        |> Enum.reject(&(&1 in [".git", "node_modules", "_build", "deps", "target"]))
        |> Enum.sort()
        |> Enum.take(100)

      {:ok, %{repo: Path.basename(repo_root), dir: args["dir"] || ".", entries: filtered}}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  def execute_read_tool("read_attachment_summary", %{"attachment_id" => id}, %{thread: thread}) do
    case ChatAttachments.get(id) do
      %ChatAttachments{thread_id: tid} = att when tid == thread.id ->
        {:ok,
         %{
           id: att.id,
           filename: att.filename,
           content_type: att.content_type,
           vision_summary: att.vision_summary
         }}

      _ ->
        {:error, :not_found}
    end
  end

  def execute_read_tool(name, _args, _ctx), do: {:error, {:unknown_tool, name}}

  # --- Helpers ---

  defp resolve_bound_repo(%Workspace{repo_paths: paths}, requested, thread) do
    cond do
      is_binary(requested) and String.trim(requested) != "" ->
        needle = String.trim(requested)

        case Enum.find(paths, fn p -> Path.basename(p) == needle or p == needle end) do
          nil -> {:error, :repo_not_in_workspace}
          path -> {:ok, Path.expand(path)}
        end

      thread && is_binary(thread.repo_path) and thread.repo_path != "" ->
        root = Path.expand(thread.repo_path)

        if Enum.any?(paths, &(Path.expand(&1) == root)),
          do: {:ok, root},
          else: {:error, :repo_not_in_workspace}

      first = List.first(paths) ->
        {:ok, Path.expand(first)}

      true ->
        {:error, :no_repo_configured}
    end
  end

  defp safe_join_repo(repo_root, rel_path) when is_binary(rel_path) do
    case :filelib.safe_relative_path(rel_path, repo_root) do
      :unsafe -> {:error, :path_outside_repo}
      [] -> {:ok, repo_root}
      relative -> {:ok, Path.join(repo_root, relative)}
    end
  end

  defp discover_workspace_skills(nil), do: []

  defp discover_workspace_skills(%Workspace{repo_paths: paths}) do
    paths
    |> Enum.flat_map(fn repo ->
      skills_root = Path.join([repo, ".agents", "skills"])

      if File.dir?(skills_root) do
        case File.ls(skills_root) do
          {:ok, dirs} ->
            Enum.flat_map(dirs, fn dir ->
              skill_file = Path.join([skills_root, dir, "SKILL.md"])

              if File.regular?(skill_file) do
                [
                  %{
                    id: dir,
                    label: dir,
                    description: "Workspace skill from #{Path.basename(repo)}",
                    tier: :heavy_skill,
                    kind: :skill,
                    requires_vision?: false,
                    source_path: skill_file
                  }
                ]
              else
                []
              end
            end)

          _ ->
            []
        end
      else
        []
      end
    end)
  end

  defp entity_type(%{"entity" => e}), do: e
  defp entity_type(%{entity: e}), do: to_string(e)
  defp entity_type(_), do: nil

  defp resolve_model_chip(chip, preferred, catalog) do
    id = chip["id"] || chip[:id]
    alias_name = chip["alias"] || chip[:alias] || id

    resolved =
      cond do
        is_binary(id) and (String.contains?(id, "/") or String.contains?(id, ":")) ->
          id

        is_binary(alias_name) ->
          case Models.resolve_alias(alias_name, preferred, catalog) do
            {:ok, key} -> key
            :error -> nil
          end

        true ->
          nil
      end

    if is_binary(resolved) and not Models.decision_model?(resolved, catalog),
      do: %{alias: alias_name, resolved_key: resolved}
  end

  defp extract_inline_model_mentions(body, preferred, catalog) do
    ~r/(?:^|[\s(])@([a-zA-Z0-9._-]{2,40})\b/
    |> Regex.scan(body)
    |> Enum.flat_map(fn [_, token] ->
      case Models.resolve_alias(token, preferred, catalog) do
        {:ok, key} -> [%{alias: String.downcase(token), resolved_key: key}]
        :error -> []
      end
    end)
    |> Enum.uniq_by(& &1.resolved_key)
  end

  defp resolve_repo_mentions(body, chips, %Workspace{repo_paths: paths}) do
    by_base = Map.new(paths, &{String.downcase(Path.basename(&1)), &1})

    from_chips =
      chips
      |> Enum.filter(&(entity_type(&1) == "repo"))
      |> Enum.flat_map(fn c ->
        alias_name = to_string(c["alias"] || c[:alias] || c["id"] || c[:id] || "")

        case Map.get(by_base, String.downcase(alias_name)) do
          nil -> []
          path -> [%{alias: Path.basename(path), path: path}]
        end
      end)

    from_inline =
      ~r/(?:^|[\s(])@([a-zA-Z0-9._-]{2,64})\b/
      |> Regex.scan(body)
      |> Enum.flat_map(fn [_, token] ->
        case Map.get(by_base, String.downcase(token)) do
          nil -> []
          path -> [%{alias: Path.basename(path), path: path}]
        end
      end)

    Enum.uniq_by(from_chips ++ from_inline, & &1.path)
  end

  defp resolve_thread_mentions(body, chips, %Workspace{id: workspace_id}) do
    threads = Threads.list_threads(workspace_id, archived: :all)
    by_slug = Map.new(threads, &{String.downcase(&1.slug), &1})

    from_chips =
      chips
      |> Enum.filter(&(entity_type(&1) == "thread"))
      |> Enum.flat_map(fn c ->
        slug = to_string(c["alias"] || c[:alias] || "") |> String.trim_leading("#")

        case Map.get(by_slug, String.downcase(slug)) do
          nil -> []
          t -> [%{thread_id: t.id, slug: t.slug, title: t.title}]
        end
      end)

    from_inline =
      ~r/(?:^|[\s(])#([a-z0-9][a-z0-9-]{1,64})\b/
      |> Regex.scan(body)
      |> Enum.flat_map(fn [_, slug] ->
        case Map.get(by_slug, String.downcase(slug)) do
          nil -> []
          t -> [%{thread_id: t.id, slug: t.slug, title: t.title}]
        end
      end)

    Enum.uniq_by(from_chips ++ from_inline, & &1.thread_id)
  end

  defp resolve_skill_directives(body, chips, workspace) do
    from_chips =
      chips
      |> Enum.filter(&(entity_type(&1) == "skill"))
      |> Enum.flat_map(fn c ->
        case find(to_string(c["id"] || c[:id] || ""), workspace) do
          nil -> []
          spec -> [spec]
        end
      end)

    from_inline =
      ~r/(?:^|\s)\/([a-z][a-z0-9-]{1,48})\b/
      |> Regex.scan(body)
      |> Enum.flat_map(fn [_, id] ->
        case find(id, workspace) do
          nil -> []
          spec -> [spec]
        end
      end)

    Enum.uniq_by(from_chips ++ from_inline, & &1.id)
  end
end
