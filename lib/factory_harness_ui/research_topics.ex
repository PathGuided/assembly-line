defmodule FactoryHarnessUi.ResearchTopics do
  @moduledoc """
  Workspace-scoped unbounded Research Topics (`research/<slug>/`), ported from
  `RestoryBackend.ResearchDetail` and integrated with PAL's knowledge standards.

  Each Research Topic lives under `<workspace_dir>/research/<slug>/`:

  - `summary.md` — concise topic state, takeaways, validity (`Status` / `Still true`)
  - `notes.md` — compounding synthesis updated as new sources arrive
  - `todo.md` — open research questions and watch conditions
  - `<other>.md` — additional topic notes
  - `sources/` — **immutable** raw sources:
    - guarded inert web snapshots (`source-<sha256>.md`) via `SourceFetch`
    - uploaded PDFs, transcripts, Markdown captures, and images via `Upload`
  - `meta.json` — lightweight metadata (`title`, timestamps, explicit `used_by` links)

  Notes use digest-bound compare-and-swap (`sha256`) with section-level conflict
  hunks so humans and agents never overwrite each other silently. Files under
  `sources/` are create-only and immutable once captured.
  """

  alias FactoryHarnessUi.{
    Journeys,
    RuntimeConfig,
    Search,
    SpecFiles,
    ThreadKnowledge,
    Threads,
    UtilityModel,
    WorkspaceDocs,
    Workspaces
  }

  alias FactoryHarnessUi.ResearchTopics.{SourceFetch, Upload}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.Workspaces.Workspace

  @reserved_slugs ["ideas", "links", "blogs"]
  @standard_order %{"summary.md" => 0, "notes.md" => 1, "todo.md" => 2}
  @markdown_extensions ~w(.md .markdown)
  @max_slug_bytes 64
  @max_note_name_bytes 255
  @max_diff_lines 10_000
  @valid_link_kinds ~w(initiative epic design thread journey)
  @link_kind_order %{"initiative" => 0, "epic" => 1, "design" => 2, "thread" => 3, "journey" => 4}

  # -- Paths & Slug Validation ----------------------------------------------

  @doc "Root `research/` directory for `workspace`."
  def research_root(%Workspace{} = workspace, opts \\ []) do
    Path.join(WorkspaceDocs.workspace_dir(workspace, opts), "research")
  end

  @doc "Filesystem directory for a validated topic slug."
  def topic_dir(%Workspace{} = workspace, slug, opts \\ []) do
    Path.join(research_root(workspace, opts), slug)
  end

  def writable?(%Workspace{id: id}), do: DocBridge.writable?(Workspaces.get_workspace(id))

  @doc "Validates a topic slug (lowercase alphanumerics + hyphens, non-reserved)."
  @spec validate_slug(term()) :: {:ok, String.t()} | {:error, :invalid_slug}
  def validate_slug(slug) when is_binary(slug) do
    slug = String.trim(slug)

    cond do
      slug == "" or byte_size(slug) > @max_slug_bytes ->
        {:error, :invalid_slug}

      slug in @reserved_slugs ->
        {:error, :invalid_slug}

      Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/, slug) ->
        {:ok, slug}

      true ->
        {:error, :invalid_slug}
    end
  end

  def validate_slug(_), do: {:error, :invalid_slug}

  @doc "Derives a valid slug from a human title."
  @spec slugify(String.t()) :: String.t()
  def slugify(title) when is_binary(title) do
    base =
      title
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 56)
      |> String.trim("-")

    cond do
      base == "" -> "research-topic"
      base in @reserved_slugs -> base <> "-research"
      true -> base
    end
  end

  def slugify(_), do: "research-topic"

  # -- Topic CRUD & Listing -------------------------------------------------

  @doc "Lists all Research Topics in `workspace`, sorted by most recently updated."
  @spec list_topics(Workspace.t(), keyword()) :: [map()]
  def list_topics(%Workspace{} = workspace, opts \\ []) do
    root = research_root(workspace, opts)

    case File.ls(root) do
      {:ok, entries} ->
        opts = Keyword.put_new_lazy(opts, :journey_links, fn -> journey_links(workspace) end)

        entries
        |> Enum.sort()
        |> Enum.flat_map(fn entry ->
          dir = Path.join(root, entry)

          with {:ok, slug} <- validate_slug(entry),
               true <- File.dir?(dir),
               {:ok, topic} <- load_topic_card(workspace, slug, opts) do
            [topic]
          else
            _ -> []
          end
        end)
        |> Enum.sort_by(fn t -> t.updated_at_ms || 0 end, :desc)

      _ ->
        []
    end
  end

  @doc "Loads full topic metadata, inventory, summary card, and `used_by` links."
  @spec get_topic(Workspace.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, :invalid_slug | :not_found}
  def get_topic(%Workspace{} = workspace, slug, opts \\ []) do
    with {:ok, slug} <- validate_slug(slug),
         dir = topic_dir(workspace, slug, opts),
         true <- File.dir?(dir) do
      load_topic_detail(workspace, slug, opts)
    else
      {:error, _} = err -> err
      false -> {:error, :not_found}
    end
  end

  @doc """
  Creates a new Research Topic directory with standard `summary.md`, `notes.md`,
  `todo.md`, `sources/`, and `meta.json`.
  """
  @spec create_topic(Workspace.t(), map(), keyword()) ::
          {:ok, map()} | {:error, :invalid_slug | :already_exists | :read_only | :invalid_title}
  def create_topic(%Workspace{} = workspace, attrs, opts \\ []) when is_map(attrs) do
    title =
      (Map.get(attrs, :title) || Map.get(attrs, "title") || "")
      |> to_string()
      |> String.trim()

    raw_slug =
      (Map.get(attrs, :slug) || Map.get(attrs, "slug") || "")
      |> to_string()
      |> String.trim()

    question =
      (Map.get(attrs, :question) || Map.get(attrs, "question") || "")
      |> to_string()
      |> String.trim()

    candidate_slug = if raw_slug != "", do: String.downcase(raw_slug), else: slugify(title)

    cond do
      not writable?(workspace) ->
        {:error, :read_only}

      title == "" ->
        {:error, :invalid_title}

      true ->
        with {:ok, slug} <- validate_slug(candidate_slug) do
          dir = topic_dir(workspace, slug, opts)

          :global.trans(
            {{__MODULE__, :topic, dir}, self()},
            fn ->
              if File.exists?(dir) do
                {:error, :already_exists}
              else
                now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
                File.mkdir_p!(Path.join(dir, "sources"))

                meta = %{
                  "schema_version" => 1,
                  "slug" => slug,
                  "title" => title,
                  "created_at" => now,
                  "updated_at" => now,
                  "used_by" => []
                }

                RuntimeConfig.atomic_write_private!(
                  Path.join(dir, "meta.json"),
                  Jason.encode!(meta, pretty: true) <> "\n"
                )

                RuntimeConfig.atomic_write_private!(
                  Path.join(dir, "summary.md"),
                  starter_summary(title, slug, question)
                )

                RuntimeConfig.atomic_write_private!(
                  Path.join(dir, "notes.md"),
                  starter_notes(title, question)
                )

                RuntimeConfig.atomic_write_private!(
                  Path.join(dir, "todo.md"),
                  starter_todo(title, question)
                )

                notify_changed(workspace, slug)
                load_topic_detail(workspace, slug, opts)
              end
            end
          )
        end
    end
  end

  @doc "Deletes a Research Topic directory."
  def delete_topic(%Workspace{} = workspace, slug, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug) do
        dir = topic_dir(workspace, slug, opts)

        if File.dir?(dir) do
          File.rm_rf!(dir)
          notify_changed(workspace, slug)
          :ok
        else
          {:error, :not_found}
        end
      end
    end
  end

  # -- Inventory & Document Read / CAS Save ---------------------------------

  @doc "Lists docs and immutable sources inside `research/<slug>/`."
  @spec inventory(Workspace.t(), String.t(), keyword()) ::
          {:ok, %{docs: [map()], sources: [map()], all: [map()]}}
          | {:error, :invalid_slug | :not_found}
  def inventory(%Workspace{} = workspace, slug, opts \\ []) do
    with {:ok, slug} <- validate_slug(slug),
         dir = topic_dir(workspace, slug, opts),
         true <- File.dir?(dir) do
      docs = list_topic_docs(dir)
      sources = list_topic_sources(dir)
      {:ok, %{docs: docs, sources: sources, all: docs ++ sources}}
    else
      {:error, _} = err -> err
      false -> {:error, :not_found}
    end
  end

  @doc """
  Reads a text/Markdown document inside `research/<slug>/` with its current
  `sha256` digest and `immutable?` flag.
  """
  @spec read_document(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, :invalid_slug | :invalid_path | :not_found | :non_text}
  def read_document(%Workspace{} = workspace, slug, rel_path, opts \\ []) do
    with {:ok, slug} <- validate_slug(slug),
         {:ok, normalized, immutable?} <- normalize_rel_path(rel_path),
         :ok <- ensure_text_path(normalized),
         full_path = Path.join(topic_dir(workspace, slug, opts), normalized),
         {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} <-
           File.stat(full_path, time: :posix),
         {:ok, content} <- File.read(full_path),
         true <- String.valid?(content) and not String.contains?(content, <<0>>) do
      {:ok,
       %{
         path: normalized,
         name: Path.basename(normalized),
         content: content,
         sha256: sha256(content),
         size_bytes: size,
         mtime_ms: mtime * 1000,
         immutable?: immutable?,
         editable?: not immutable?,
         kind: file_kind(normalized)
       }}
    else
      {:error, :enoent} -> {:error, :not_found}
      {:error, :enotdir} -> {:error, :not_found}
      {:error, reason} when is_atom(reason) -> {:error, reason}
      false -> {:error, :non_text}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Digest-bound compare-and-swap save for a mutable Markdown note in `research/<slug>/`.

  Refuses any write under `sources/` (`:immutable_source`). When the on-disk
  `sha256` does not match `request.sha256`, returns `{:error, {:cas_conflict, details}}`
  with heading-aware diff hunks comparing `base` against the current disk revision.
  """
  @spec save_document(Workspace.t(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()}
          | {:error,
             :invalid_slug
             | :invalid_path
             | :immutable_source
             | :not_found
             | :non_text
             | :invalid_request
             | :read_only}
          | {:error, {:cas_conflict, map()}}
  def save_document(%Workspace{} = workspace, slug, rel_path, request, opts \\ [])
      when is_map(request) do
    cond do
      not writable?(workspace) ->
        {:error, :read_only}

      true ->
        with {:ok, slug} <- validate_slug(slug),
             {:ok, normalized, immutable?} <- normalize_rel_path(rel_path),
             :ok <- if(immutable?, do: {:error, :immutable_source}, else: :ok),
             :ok <- ensure_text_path(normalized),
             {:ok, base, expected_sha, draft} <- parse_save_request(request),
             true <- editable_text?(draft) do
          dir = topic_dir(workspace, slug, opts)
          full_path = Path.join(dir, normalized)

          :global.trans(
            {{__MODULE__, full_path}, self()},
            fn ->
              case File.read(full_path) do
                {:ok, current} ->
                  current_sha = sha256(current)

                  if current_sha == expected_sha do
                    RuntimeConfig.atomic_write_private!(full_path, draft)
                    touch_meta_updated_at(dir)
                    notify_changed(workspace, slug)

                    {:ok,
                     %{
                       path: normalized,
                       content: draft,
                       sha256: sha256(draft),
                       size_bytes: byte_size(draft)
                     }}
                  else
                    conflict = build_cas_conflict(base, expected_sha, current, current_sha)
                    {:error, {:cas_conflict, conflict}}
                  end

                {:error, :enoent} ->
                  {:error, :not_found}

                {:error, _} ->
                  {:error, :not_found}
              end
            end
          )
        else
          false -> {:error, :non_text}
          other -> other
        end
    end
  end

  @doc """
  Create-only Markdown leaf inside `research/<slug>/`. Refuses case-insensitive
  duplicates (`:filename_conflict`), subdirectories (`:unsupported_leaf`), and
  non-Markdown names (`:unsupported_leaf`).
  """
  @spec create_document(Workspace.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()}
          | {:error,
             :invalid_slug
             | :invalid_request
             | :unsupported_leaf
             | :filename_conflict
             | :not_found
             | :read_only}
  def create_document(%Workspace{} = workspace, slug, name, content, opts \\ []) do
    cond do
      not writable?(workspace) ->
        {:error, :read_only}

      true ->
        with {:ok, slug} <- validate_slug(slug),
             {:ok, leaf} <- validate_note_leaf(name),
             true <- is_binary(content) and content != "" and editable_text?(content),
             dir = topic_dir(workspace, slug, opts),
             true <- File.dir?(dir) do
          full_path = Path.join(dir, leaf)

          :global.trans(
            {{__MODULE__, :create_note, dir}, self()},
            fn ->
              case File.ls(dir) do
                {:ok, existing} ->
                  if Enum.any?(existing, &(String.downcase(&1) == String.downcase(leaf))) do
                    {:error, :filename_conflict}
                  else
                    RuntimeConfig.atomic_write_private!(full_path, content)
                    touch_meta_updated_at(dir)
                    notify_changed(workspace, slug)

                    {:ok,
                     %{
                       path: leaf,
                       name: leaf,
                       sha256: sha256(content),
                       size_bytes: byte_size(content)
                     }}
                  end

                _ ->
                  {:error, :not_found}
              end
            end
          )
        else
          false -> {:error, :invalid_request}
          other -> other
        end
    end
  end

  # -- Guarded Web Source Snapshot (Immutable) ------------------------------

  @doc """
  Fetches a public URL through `SourceFetch` and writes an immutable, inert
  Markdown snapshot under `research/<slug>/sources/source-<sha256>.md`.
  """
  @spec snapshot_source(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, atom()}
  def snapshot_source(%Workspace{} = workspace, slug, url, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug),
           dir = topic_dir(workspace, slug, opts),
           true <- File.dir?(dir),
           {:ok, snapshot} <- SourceFetch.fetch(url, opts) do
        sources_dir = Path.join(dir, "sources")
        File.mkdir_p!(sources_dir)

        leaf = "source-" <> snapshot.url_sha256 <> ".md"
        rel_path = "sources/" <> leaf
        full_path = Path.join(sources_dir, leaf)

        :global.trans(
          {{__MODULE__, :source, full_path}, self()},
          fn ->
            if File.exists?(full_path) do
              {:error, :filename_conflict}
            else
              note = render_snapshot_note(snapshot)
              RuntimeConfig.atomic_write_private!(full_path, note)
              touch_meta_updated_at(dir)
              notify_changed(workspace, slug)

              {:ok,
               %{
                 path: rel_path,
                 name: leaf,
                 sha256: sha256(note),
                 size_bytes: byte_size(note),
                 provenance: snapshot.provenance
               }}
            end
          end
        )
      else
        false -> {:error, :not_found}
        other -> other
      end
    end
  end

  # -- Bounded Immutable Uploads --------------------------------------------

  @doc """
  Validates and writes a batch of uploaded raw sources (PDF, Markdown, TXT,
  PNG/JPEG/WEBP) create-only into `research/<slug>/sources/`.
  """
  @spec upload_sources(Workspace.t(), String.t(), [map()], keyword()) ::
          {:ok, %{saved: [map()], failed: [map()]}} | {:error, atom()}
  def upload_sources(%Workspace{} = workspace, slug, files, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug),
           dir = topic_dir(workspace, slug, opts),
           true <- File.dir?(dir),
           {:ok, batch} <- Upload.admit_files(files) do
        sources_dir = Path.join(dir, "sources")
        File.mkdir_p!(sources_dir)

        :global.trans(
          {{__MODULE__, :upload, sources_dir}, self()},
          fn ->
            existing =
              case File.ls(sources_dir) do
                {:ok, names} -> MapSet.new(names, &String.downcase/1)
                _ -> MapSet.new()
              end

            {saved, failed, _seen} =
              Enum.reduce(batch.files, {[], [], existing}, fn file, {ok_acc, err_acc, seen} ->
                key = String.downcase(file.name)

                if MapSet.member?(seen, key) do
                  {ok_acc, [%{name: file.name, reason: :filename_conflict} | err_acc], seen}
                else
                  full_path = Path.join(sources_dir, file.name)
                  RuntimeConfig.atomic_write_private!(full_path, file.bytes)

                  entry = %{
                    name: file.name,
                    path: "sources/" <> file.name,
                    sha256: file.sha256,
                    size_bytes: file.size_bytes,
                    mime: file.mime
                  }

                  {[entry | ok_acc], err_acc, MapSet.put(seen, key)}
                end
              end)

            saved = Enum.reverse(saved)
            failed = Enum.reverse(failed)

            if saved != [] do
              touch_meta_updated_at(dir)
              notify_changed(workspace, slug)
            end

            {:ok, %{saved: saved, failed: failed}}
          end
        )
      else
        false -> {:error, :not_found}
        other -> other
      end
    end
  end

  @doc "Reads raw bytes of an immutable file in `research/<slug>/sources/<leaf>`."
  @spec read_source_binary(Workspace.t(), String.t(), String.t(), keyword()) ::
          {:ok, %{bytes: binary(), name: String.t(), content_type: String.t()}}
          | {:error, :invalid_slug | :invalid_path | :not_found}
  def read_source_binary(%Workspace{} = workspace, slug, leaf, opts \\ []) when is_binary(leaf) do
    with {:ok, slug} <- validate_slug(slug),
         {:ok, normalized, true} <- normalize_rel_path("sources/" <> leaf),
         full_path = Path.join(topic_dir(workspace, slug, opts), normalized),
         true <- File.regular?(full_path),
         {:ok, bytes} <- File.read(full_path) do
      name = Path.basename(normalized)
      {:ok, %{bytes: bytes, name: name, content_type: Upload.content_type_for(name)}}
    else
      {:ok, _, false} -> {:error, :invalid_path}
      {:error, _} = err -> err
      _ -> {:error, :not_found}
    end
  end

  # -- Summary Refresh ------------------------------------------------------

  @doc """
  Synthesizes an updated `summary.md` for a Research Topic from its `notes.md`,
  `todo.md`, extra Markdown notes, and captured `sources/`. Uses `UtilityModel`
  when configured, falling back to a clean deterministic summary offline.
  """
  @spec refresh_summary(Workspace.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, atom()}
  def refresh_summary(%Workspace{} = workspace, slug, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug),
           {:ok, topic} <- get_topic(workspace, slug, opts) do
        dir = topic_dir(workspace, slug, opts)
        summary_path = Path.join(dir, "summary.md")
        existing_summary = read_if_present(summary_path)
        notes = read_if_present(Path.join(dir, "notes.md"))
        todo = read_if_present(Path.join(dir, "todo.md"))

        extra_docs =
          topic.inventory.docs
          |> Enum.reject(&(&1.path in ["summary.md", "notes.md", "todo.md"]))
          |> Enum.take(5)
          |> Enum.map(fn doc ->
            body = read_if_present(Path.join(dir, doc.path)) || ""
            "### #{doc.path}\n" <> String.slice(body, 0, 2_000)
          end)

        source_names = Enum.map(topic.inventory.sources, & &1.name)

        {content, mode} =
          case synthesize_topic_summary(
                 workspace,
                 topic,
                 existing_summary,
                 notes,
                 todo,
                 extra_docs,
                 source_names,
                 opts
               ) do
            {:ok, text} ->
              {text, :llm}

            {:error, _} ->
              {deterministic_topic_summary(topic, existing_summary, notes, todo, source_names),
               :deterministic}
          end

        result =
          if is_binary(existing_summary) do
            request = %{base: existing_summary, sha256: sha256(existing_summary), draft: content}
            save_document(workspace, slug, "summary.md", request, opts)
          else
            create_document(workspace, slug, "summary.md", content, opts)
          end

        case result do
          {:ok, saved} -> {:ok, Map.put(saved, :mode, mode)}
          {:error, {:cas_conflict, _}} -> {:error, :summary_changed}
          {:error, :filename_conflict} -> {:error, :summary_changed}
          error -> error
        end
      end
    end
  end

  # -- Reverse Links (`used_by`) & Handoff ----------------------------------

  @doc """
  Returns deduplicated, sorted reverse links (`used_by`) referencing `research/<slug>`
  across explicit `meta.json` links plus live references in `initiatives.md`,
  workspace threads, and journeys.
  """
  @spec used_by(Workspace.t(), String.t(), keyword()) :: [map()]
  def used_by(%Workspace{} = workspace, slug, opts \\ []) do
    dir = topic_dir(workspace, slug, opts)
    meta = read_meta(dir, slug)

    explicit =
      meta
      |> Map.get("used_by", [])
      |> List.wrap()
      |> Enum.flat_map(&normalize_link/1)

    inferred =
      inferred_initiative_links(workspace, slug, opts) ++
        inferred_thread_links(workspace, slug) ++
        inferred_journey_links(workspace, slug, opts)

    (explicit ++ inferred)
    |> Enum.uniq_by(&{&1.kind, &1.id})
    |> Enum.sort_by(&{Map.get(@link_kind_order, &1.kind, 99), &1.id})
  end

  @doc "Records an explicit `used_by` link in `meta.json`."
  @spec add_link(Workspace.t(), String.t(), map(), keyword()) ::
          {:ok, [map()]} | {:error, atom()}
  def add_link(%Workspace{} = workspace, slug, attrs, opts \\ []) when is_map(attrs) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug),
           dir = topic_dir(workspace, slug, opts),
           true <- File.dir?(dir),
           [link] <- normalize_link(attrs) do
        :global.trans(
          {{__MODULE__, :meta, dir}, self()},
          fn ->
            meta = read_meta(dir, slug)
            existing = meta |> Map.get("used_by", []) |> List.wrap()

            updated =
              (existing ++ [serialize_link(link)])
              |> Enum.uniq_by(&{&1["kind"], &1["id"]})

            write_meta(dir, Map.put(meta, "used_by", updated))
            notify_changed(workspace, slug)
            {:ok, used_by(workspace, slug, opts)}
          end
        )
      else
        [] -> {:error, :invalid_link}
        false -> {:error, :not_found}
        other -> other
      end
    end
  end

  @doc "Removes an explicit `used_by` link from `meta.json`."
  @spec remove_link(Workspace.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, [map()]} | {:error, atom()}
  def remove_link(%Workspace{} = workspace, slug, kind, id, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug),
           dir = topic_dir(workspace, slug, opts),
           true <- File.dir?(dir) do
        :global.trans(
          {{__MODULE__, :meta, dir}, self()},
          fn ->
            meta = read_meta(dir, slug)

            updated =
              meta
              |> Map.get("used_by", [])
              |> List.wrap()
              |> Enum.reject(&(&1["kind"] == to_string(kind) and &1["id"] == to_string(id)))

            write_meta(dir, Map.put(meta, "used_by", updated))
            notify_changed(workspace, slug)
            {:ok, used_by(workspace, slug, opts)}
          end
        )
      else
        false -> {:error, :not_found}
        other -> other
      end
    end
  end

  @doc """
  Creates a linked Spec, Design, or Research thread seeded with a handoff
  `summary.md` and `notes.md` referencing `research/<slug>`, and records the
  reverse `used_by` link in the topic's `meta.json`.
  """
  @spec start_thread_from_topic(Workspace.t(), String.t(), map(), keyword()) ::
          {:ok, Threads.Thread.t()} | {:error, term()}
  def start_thread_from_topic(%Workspace{} = workspace, slug, attrs \\ %{}, opts \\ []) do
    if not writable?(workspace) do
      {:error, :read_only}
    else
      with {:ok, slug} <- validate_slug(slug),
           {:ok, topic} <- get_topic(workspace, slug, opts) do
        thread_type =
          case to_string(Map.get(attrs, :thread_type) || Map.get(attrs, "thread_type") || "spec") do
            t when t in ["spec", "design", "research"] -> t
            _ -> "spec"
          end

        title =
          case (Map.get(attrs, :title) || Map.get(attrs, "title") || "")
               |> to_string()
               |> String.trim() do
            "" -> topic.title
            custom -> custom
          end

        thread_attrs = %{
          title: title,
          thread_type: thread_type,
          repo_path: List.first(workspace.repo_paths || [])
        }

        with {:ok, thread} <- Threads.create_thread(workspace, thread_attrs) do
          handoff_notes =
            """
            # #{title} — Notes

            Seeded from Research Topic `research/#{slug}` (**#{topic.title}**).

            ## Context from Research
            #{if topic.summary.gist != "", do: "- " <> topic.summary.gist, else: "- See `research/#{slug}/summary.md` and `research/#{slug}/notes.md`."}
            """
            |> String.trim()
            |> Kernel.<>("\n")

          handoff_summary =
            """
            # #{title} — Summary

            **Status:** active
            **Still true:** yes

            ## Where this landed
            - Initialized from Research Topic `research/#{slug}`.

            ## Related links
            - Research: `research/#{slug}`
            """
            |> String.trim()
            |> Kernel.<>("\n")

          _ = SpecFiles.write_file(thread, "notes.md", handoff_notes)
          _ = SpecFiles.write_file(thread, "summary.md", handoff_summary)

          link_kind = if thread_type == "design", do: "design", else: "thread"

          _ =
            add_link(
              workspace,
              slug,
              %{
                kind: link_kind,
                id: to_string(thread.id),
                slug: thread.slug,
                title: thread.title
              },
              opts
            )

          {:ok, thread}
        end
      end
    end
  end

  # -- Search Enumeration ---------------------------------------------------

  @doc """
  Enumerates indexable text/Markdown files across all Research Topics in
  `workspace` for `FactoryHarnessUi.Search.Indexer`.
  """
  @spec indexable_entries(Workspace.t(), keyword()) :: [map()]
  def indexable_entries(%Workspace{} = workspace, opts \\ []) do
    root = research_root(workspace, opts)

    case File.ls(root) do
      {:ok, entries} ->
        entries
        |> Enum.sort()
        |> Enum.flat_map(fn entry ->
          dir = Path.join(root, entry)

          with {:ok, slug} <- validate_slug(entry),
               true <- File.dir?(dir),
               {:ok, inv} <- inventory(workspace, slug, opts) do
            inv.all
            |> Enum.filter(&(&1.kind in [:markdown, :transcript]))
            |> Enum.map(fn file ->
              %{
                key: "research:#{slug}:#{file.path}",
                path: Path.join(dir, file.path),
                updated_at:
                  if(is_integer(file.mtime_ms),
                    do: DateTime.from_unix!(div(file.mtime_ms, 1000)),
                    else: nil
                  )
              }
            end)
          else
            _ -> []
          end
        end)

      _ ->
        []
    end
  end

  # -- Internal Loading & Helpers -------------------------------------------

  defp load_topic_card(%Workspace{} = workspace, slug, opts) do
    dir = topic_dir(workspace, slug, opts)
    meta = read_meta(dir, slug)
    docs = list_topic_docs(dir)
    sources = list_topic_sources(dir)
    summary_raw = read_if_present(Path.join(dir, "summary.md"))
    parsed_summary = ThreadKnowledge.parse_summary(summary_raw)
    todo_raw = read_if_present(Path.join(dir, "todo.md")) || ""
    todo_items = WorkspaceDocs.parse_todo_items(todo_raw)
    open_todos = Enum.count(todo_items, &(not &1.checked?))
    done_todos = Enum.count(todo_items, & &1.checked?)

    updated_at_ms =
      (docs ++ sources)
      |> Enum.map(& &1.mtime_ms)
      |> Enum.reject(&is_nil/1)
      |> Enum.max(fn -> nil end)

    {:ok,
     %{
       slug: slug,
       title: meta["title"] || humanize_slug(slug),
       path: "research/#{slug}",
       created_at: meta["created_at"],
       updated_at: meta["updated_at"],
       updated_at_ms: updated_at_ms,
       summary: parsed_summary,
       has_summary?: is_binary(summary_raw),
       doc_count: length(docs),
       source_count: length(sources),
       open_todo_count: open_todos,
       done_todo_count: done_todos,
       used_by: used_by(workspace, slug, opts)
     }}
  end

  defp load_topic_detail(%Workspace{} = workspace, slug, opts) do
    with {:ok, card} <- load_topic_card(workspace, slug, opts),
         {:ok, inv} <- inventory(workspace, slug, opts) do
      {:ok, Map.put(card, :inventory, inv)}
    end
  end

  defp list_topic_docs(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.reject(&(&1 in ["sources", "meta.json"] or String.starts_with?(&1, ".")))
        |> Enum.flat_map(fn name ->
          full = Path.join(dir, name)

          case File.stat(full, time: :posix) do
            {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} ->
              [
                %{
                  name: name,
                  path: name,
                  kind: file_kind(name),
                  size_bytes: size,
                  mtime_ms: mtime * 1000,
                  immutable?: false
                }
              ]

            _ ->
              []
          end
        end)
        |> Enum.sort_by(fn entry ->
          {Map.get(@standard_order, String.downcase(entry.name), 50), String.downcase(entry.name)}
        end)

      _ ->
        []
    end
  end

  defp list_topic_sources(dir) do
    sources_dir = Path.join(dir, "sources")

    case File.ls(sources_dir) do
      {:ok, names} ->
        names
        |> Enum.reject(&String.starts_with?(&1, "."))
        |> Enum.flat_map(fn name ->
          full = Path.join(sources_dir, name)

          case File.stat(full, time: :posix) do
            {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} ->
              [
                %{
                  name: name,
                  path: "sources/" <> name,
                  kind: file_kind(name),
                  size_bytes: size,
                  mtime_ms: mtime * 1000,
                  immutable?: true
                }
              ]

            _ ->
              []
          end
        end)
        |> Enum.sort_by(&{-(&1.mtime_ms || 0), &1.name})

      _ ->
        []
    end
  end

  defp file_kind(path) do
    case path |> Path.extname() |> String.downcase() do
      ext when ext in @markdown_extensions -> :markdown
      ".txt" -> :transcript
      ".pdf" -> :pdf
      ext when ext in [".png", ".jpg", ".jpeg", ".webp"] -> :image
      _ -> :other
    end
  end

  defp normalize_rel_path(rel_path) when is_binary(rel_path) do
    cond do
      not String.valid?(rel_path) ->
        {:error, :invalid_path}

      rel_path == "" or String.starts_with?(rel_path, "/") or
          String.contains?(rel_path, ["\\", <<0>>]) ->
        {:error, :invalid_path}

      true ->
        case String.split(rel_path, "/") do
          [leaf] ->
            if valid_segment?(leaf) and leaf not in ["meta.json", "sources"],
              do: {:ok, leaf, false},
              else: {:error, :invalid_path}

          ["sources", leaf] ->
            if valid_segment?(leaf),
              do: {:ok, "sources/" <> leaf, true},
              else: {:error, :invalid_path}

          _ ->
            {:error, :invalid_path}
        end
    end
  end

  defp normalize_rel_path(_), do: {:error, :invalid_path}

  defp valid_segment?(seg) do
    seg not in ["", ".", ".."] and
      not String.starts_with?(seg, ".") and
      byte_size(seg) <= @max_note_name_bytes and
      not Regex.match?(~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u, seg)
  end

  defp ensure_text_path(rel_path) do
    case file_kind(rel_path) do
      kind when kind in [:markdown, :transcript] -> :ok
      _ -> {:error, :non_text}
    end
  end

  defp validate_note_leaf(name) when is_binary(name) do
    segments = String.split(name, "/")

    cond do
      not String.valid?(name) ->
        {:error, :invalid_request}

      name == "" or byte_size(name) > @max_note_name_bytes ->
        {:error, :invalid_request}

      String.contains?(name, [<<0>>, "\\"]) or String.starts_with?(name, "/") ->
        {:error, :invalid_request}

      Regex.match?(~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u, name) ->
        {:error, :invalid_request}

      Enum.any?(segments, &(&1 in ["", ".", ".."] or String.starts_with?(&1, "."))) ->
        {:error, :invalid_request}

      length(segments) > 1 ->
        {:error, :unsupported_leaf}

      (name |> Path.extname() |> String.downcase()) not in @markdown_extensions ->
        {:error, :unsupported_leaf}

      true ->
        {:ok, name}
    end
  end

  defp validate_note_leaf(_), do: {:error, :invalid_request}

  defp parse_save_request(request) do
    draft = Map.get(request, :draft) || Map.get(request, "draft")
    base = Map.get(request, :base) || Map.get(request, "base")
    sha = Map.get(request, :sha256) || Map.get(request, "sha256")

    cond do
      not is_binary(draft) ->
        {:error, :invalid_request}

      is_binary(sha) and byte_size(sha) == 64 ->
        {:ok, base, String.downcase(sha), draft}

      true ->
        {:error, :invalid_request}
    end
  end

  defp editable_text?(text) when is_binary(text) do
    String.valid?(text) and not String.contains?(text, <<0>>)
  end

  defp editable_text?(_), do: false

  # -- Section-Level Conflict Diffing (ported from ResearchDetail) ----------

  defp build_cas_conflict(base, base_sha, external, external_sha) do
    {hunks, sections} =
      if is_binary(base) do
        case section_diff(base, external) do
          {:ok, hunks, sections} -> {hunks, sections}
          {:error, _} -> {[], []}
        end
      else
        {[], []}
      end

    %{
      base_revision: base_sha,
      external_revision: external_sha,
      external_content: external,
      hunks: hunks,
      affected_sections: sections
    }
  end

  @doc false
  def section_diff(old_text, new_text) when is_binary(old_text) and is_binary(new_text) do
    with {:ok, old_lines} <- split_lines(old_text),
         {:ok, new_lines} <- split_lines(new_text) do
      script = List.myers_difference(old_lines, new_lines)
      hunks = build_hunks(script, 1, 1, [], nil)

      sections =
        hunks
        |> Enum.map(fn hunk ->
          {old_start, _} = hunk.old_lines
          heading_before(old_lines, old_start) || "Top of document"
        end)
        |> Enum.uniq()

      {:ok, hunks, sections}
    end
  end

  defp split_lines(binary) do
    lines = do_split_lines(binary, [])
    if length(lines) <= @max_diff_lines, do: {:ok, lines}, else: {:error, :budget_exhausted}
  end

  defp do_split_lines("", acc), do: Enum.reverse(acc)

  defp do_split_lines(binary, acc) do
    case :binary.match(binary, "\n") do
      :nomatch ->
        Enum.reverse([binary | acc])

      {pos, 1} ->
        <<line::binary-size(pos + 1), rest::binary>> = binary
        do_split_lines(rest, [line | acc])
    end
  end

  defp build_hunks([], _old_pos, _new_pos, hunks, nil), do: Enum.reverse(hunks)

  defp build_hunks([], _old_pos, _new_pos, hunks, pending),
    do: Enum.reverse([finish_hunk(pending) | hunks])

  defp build_hunks([{:eq, lines} | rest], old_pos, new_pos, hunks, pending) do
    hunks = if pending, do: [finish_hunk(pending) | hunks], else: hunks
    count = length(lines)
    build_hunks(rest, old_pos + count, new_pos + count, hunks, nil)
  end

  defp build_hunks([{:del, lines} | rest], old_pos, new_pos, hunks, pending) do
    pending = pending || new_pending(old_pos, new_pos)
    pending = %{pending | removed: pending.removed ++ lines}
    build_hunks(rest, old_pos + length(lines), new_pos, hunks, pending)
  end

  defp build_hunks([{:ins, lines} | rest], old_pos, new_pos, hunks, pending) do
    pending = pending || new_pending(old_pos, new_pos)
    pending = %{pending | added: pending.added ++ lines}
    build_hunks(rest, old_pos, new_pos + length(lines), hunks, pending)
  end

  defp new_pending(old_start, new_start),
    do: %{old_start: old_start, new_start: new_start, removed: [], added: []}

  defp finish_hunk(pending) do
    %{
      old_lines: {pending.old_start, length(pending.removed)},
      new_lines: {pending.new_start, length(pending.added)},
      removed: pending.removed,
      added: pending.added
    }
  end

  defp heading_before(lines, prefix) do
    lines
    |> Enum.take(prefix)
    |> Enum.reverse()
    |> Enum.find_value(fn line ->
      case Regex.run(~r/\A\#{1,6}\s+(.+?)\s*\z/, String.trim_trailing(line, "\n")) do
        [_, heading] -> heading
        _ -> nil
      end
    end)
  end

  # -- Snapshot Note Rendering ----------------------------------------------

  defp render_snapshot_note(snapshot) do
    captured =
      snapshot.provenance.captured_at
      |> DateTime.truncate(:second)
      |> DateTime.to_iso8601()

    source =
      escape_text(snapshot.provenance.origin) <> escape_code_points(snapshot.provenance.path)

    published_line =
      case snapshot.provenance.published_at do
        pub when is_binary(pub) and pub != "" -> "- Published: #{escape_text(pub)}\n"
        _ -> ""
      end

    """
    # Source snapshot

    - Captured: #{captured}
    #{published_line}- Source: #{source}
    - Media-Type: #{escape_text(snapshot.media_type)}

    #{snapshot.content}
    """
  end

  defp escape_text(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp escape_code_points(text) do
    text
    |> String.to_charlist()
    |> Enum.map_join(fn code -> "&#" <> Integer.to_string(code) <> ";" end)
  end

  # -- Summary Synthesis ----------------------------------------------------

  defp synthesize_topic_summary(
         workspace,
         topic,
         existing_summary,
         notes,
         todo,
         extra_docs,
         source_names,
         opts
       ) do
    sys =
      """
      You maintain `summary.md` for a workspace Research Topic (`research/#{topic.slug}`).
      Write a concise (20–35 lines) Markdown state-of-the-world card with this exact structure:
      # #{topic.title} — Summary

      **Status:** <active | exploring | settled | stale>
      **Still true:** <yes | no — reason>

      ## Key takeaways
      - 2–5 concrete bullets grounded in the notes and sources.

      ## Open questions
      - Unresolved questions or watch conditions from todo.md.

      ## Sources & links
      - Brief list of key raw sources or related workspace artifacts.

      Return ONLY raw Markdown with no outer code fences.
      """
      |> String.trim()

    user =
      [
        "Topic: #{topic.title} (research/#{topic.slug})",
        if(is_binary(existing_summary),
          do: "## Existing summary.md\n" <> String.slice(existing_summary, 0, 2_000),
          else: nil
        ),
        if(is_binary(notes),
          do: "## notes.md\n" <> String.slice(notes, 0, 6_000),
          else: nil
        ),
        if(is_binary(todo),
          do: "## todo.md\n" <> String.slice(todo, 0, 2_000),
          else: nil
        ),
        if(extra_docs != [], do: Enum.join(extra_docs, "\n\n"), else: nil),
        if(source_names != [],
          do: "## Captured sources\n" <> Enum.map_join(source_names, "\n", &"- sources/#{&1}"),
          else: nil
        )
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n\n")

    case UtilityModel.complete(workspace, sys, user, Keyword.put_new(opts, :max_tokens, 900)) do
      {:ok, %{content: text}} when is_binary(text) ->
        cleaned = strip_fences(text)
        if String.trim(cleaned) != "", do: {:ok, cleaned <> "\n"}, else: {:error, :empty}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp deterministic_topic_summary(topic, existing_summary, notes, todo, source_names) do
    parsed = ThreadKnowledge.parse_summary(existing_summary)
    status = if parsed.status != "unknown", do: parsed.status, else: "active"

    still_true =
      case parsed.still_true do
        false -> "no"
        _ -> "yes"
      end

    note_bullets =
      (notes || "")
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&Regex.match?(~r/\A[-*]\s+\S/, &1))
      |> Enum.take(5)

    open_todos =
      (todo || "")
      |> WorkspaceDocs.parse_todo_items()
      |> Enum.reject(& &1.checked?)
      |> Enum.take(5)
      |> Enum.map(&"- #{&1.text}")

    takeaways =
      case note_bullets do
        [] -> "- Synthesis in progress; see `notes.md`."
        list -> Enum.join(list, "\n")
      end

    questions =
      case open_todos do
        [] -> "- None currently tracked in `todo.md`."
        list -> Enum.join(list, "\n")
      end

    sources_block =
      case source_names do
        [] -> "- No raw sources captured yet."
        list -> Enum.map_join(Enum.take(list, 8), "\n", &"- `sources/#{&1}`")
      end

    """
    # #{topic.title} — Summary

    **Status:** #{status}
    **Still true:** #{still_true}

    ## Key takeaways
    #{takeaways}

    ## Open questions
    #{questions}

    ## Sources
    #{sources_block}
    """
  end

  defp strip_fences(text) do
    text
    |> String.trim()
    |> String.replace(~r/\A```(?:markdown|md)?\s*\n/i, "")
    |> String.replace(~r/\n```\s*\z/, "")
    |> String.trim()
  end

  # -- Reverse Link Discovery -----------------------------------------------

  defp inferred_initiative_links(workspace, slug, opts) do
    md = WorkspaceDocs.read_initiatives(workspace, opts)

    if md == "" do
      []
    else
      md
      |> WorkspaceDocs.parse_initiatives()
      |> Enum.filter(fn init ->
        text = "#{init.title} #{init.summary}"

        String.contains?(text, "research/#{slug}") or
          slug in (init.linked_slugs || [])
      end)
      |> Enum.map(fn init ->
        %{
          kind: "initiative",
          id: slugify(init.title),
          slug: slugify(init.title),
          title: init.title,
          inferred?: true
        }
      end)
    end
  end

  defp inferred_thread_links(workspace, slug) do
    needle = "research/#{slug}"

    workspace.id
    |> Threads.list_threads(archived: :active)
    |> Enum.reject(&(&1.thread_type == "general"))
    |> Enum.flat_map(fn thread ->
      docs = ThreadKnowledge.read_docs(thread)
      spec = read_if_present(Path.join(thread.spec_dir || "", "spec.md"))

      haystack =
        Enum.join([docs.summary || "", docs.notes || "", docs.todo || "", spec || ""], "\n")

      if String.contains?(haystack, needle) do
        [
          %{
            kind: if(thread.thread_type == "design", do: "design", else: "thread"),
            id: to_string(thread.id),
            slug: thread.slug,
            title: thread.title,
            inferred?: true
          }
        ]
      else
        []
      end
    end)
  end

  defp inferred_journey_links(workspace, slug, opts) do
    opts
    |> Keyword.get_lazy(:journey_links, fn -> journey_links(workspace) end)
    |> Map.get(slug, [])
  end

  # The SQLite projection omits research references. Read the owner documents
  # once per catalog load, even when many topics share the same journey.
  defp journey_links(workspace) do
    for journey <- Journeys.list_journeys(workspace),
        {:ok, %{doc: %{"research" => refs}}} <- [
          Journeys.get_journey(workspace, journey.journey_id)
        ],
        ref <- List.wrap(refs),
        is_binary(ref),
        reduce: %{} do
      acc ->
        link = %{
          kind: "journey",
          id: journey.journey_id,
          slug: journey.journey_id,
          title: journey.title,
          inferred?: true
        }

        Map.update(acc, String.replace_prefix(ref, "research/", ""), [link], &[link | &1])
    end
  end

  defp normalize_link(link) when is_map(link) do
    kind = to_string(Map.get(link, :kind) || Map.get(link, "kind") || "") |> String.downcase()
    id = to_string(Map.get(link, :id) || Map.get(link, "id") || "") |> String.trim()
    slug = to_string(Map.get(link, :slug) || Map.get(link, "slug") || id) |> String.trim()
    title = to_string(Map.get(link, :title) || Map.get(link, "title") || slug) |> String.trim()

    if kind in @valid_link_kinds and id != "" do
      [%{kind: kind, id: id, slug: slug, title: title, inferred?: false}]
    else
      []
    end
  end

  defp normalize_link(_), do: []

  defp serialize_link(link) do
    %{
      "kind" => link.kind,
      "id" => link.id,
      "slug" => link.slug,
      "title" => link.title
    }
  end

  # -- Meta & Starter Templates ---------------------------------------------

  defp read_meta(dir, slug) do
    path = Path.join(dir, "meta.json")

    case File.read(path) do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, %{} = map} -> map
          _ -> default_meta(slug)
        end

      _ ->
        default_meta(slug)
    end
  end

  defp write_meta(dir, meta) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    updated = Map.put(meta, "updated_at", now)

    RuntimeConfig.atomic_write_private!(
      Path.join(dir, "meta.json"),
      Jason.encode!(updated, pretty: true) <> "\n"
    )
  end

  defp touch_meta_updated_at(dir) do
    path = Path.join(dir, "meta.json")

    if File.regular?(path) do
      slug = Path.basename(dir)
      write_meta(dir, read_meta(dir, slug))
    end
  end

  defp default_meta(slug) do
    %{
      "schema_version" => 1,
      "slug" => slug,
      "title" => humanize_slug(slug),
      "created_at" => nil,
      "updated_at" => nil,
      "used_by" => []
    }
  end

  defp starter_summary(title, slug, question) do
    focus =
      if question != "",
        do: "- Investigating: #{question}",
        else:
          "- Initial topic created; capture raw sources under `sources/` and synthesize in `notes.md`."

    """
    # #{title} — Summary

    **Status:** exploring
    **Still true:** yes

    ## Where this landed
    #{focus}

    ## Open questions
    - Track open research questions and watch conditions in `todo.md`.

    ## Related links
    - Topic path: `research/#{slug}`
    """
  end

  defp starter_notes(title, question) do
    lead =
      if question != "",
        do: "## Core Question\n\n#{question}\n\n",
        else: ""

    """
    # #{title} — Notes

    #{lead}## Synthesis

    - Add key findings, comparisons, and citations to `sources/` here.
    """
  end

  defp starter_todo(title, question) do
    first_item =
      if question != "",
        do: "- [ ] Answer: #{question}",
        else: "- [ ] Capture primary sources and synthesize key trade-offs"

    """
    # #{title} — Research Todo

    #{first_item}
    """
  end

  defp notify_changed(%Workspace{id: workspace_id}, slug) do
    Workspaces.broadcast(workspace_id, {:research_updated, workspace_id, slug})

    Phoenix.PubSub.broadcast(
      FactoryHarnessUi.PubSub,
      "research_activity",
      {:research_updated, workspace_id, slug}
    )

    Search.Indexer.request_workspace(workspace_id)
    :ok
  end

  defp read_if_present(path) do
    case File.read(path) do
      {:ok, content} -> content
      _ -> nil
    end
  end

  defp humanize_slug(slug) do
    slug
    |> String.split("-", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
