defmodule FactoryHarnessUiWeb.ResearchLive do
  @moduledoc """
  Workspace Research Topics (`research/<slug>/`) portfolio & editorial workbench.

  Routes:
  - `/workspaces/:workspace_id/research` — Topic catalog, search, and creation
  - `/workspaces/:workspace_id/research/:slug` — Topic workbench:
    - Knowledge docs (`summary.md`, `notes.md`, `todo.md`, custom Markdown notes)
      with digest-bound CAS save and section-level conflict diffing
    - Immutable raw sources (`sources/`): guarded inert web snapshots via
      `SourceFetch` and bounded PDF/Markdown/text/image uploads via `Upload`
    - Reverse `used_by` links to initiatives, epics, threads, designs, and journeys
      plus 1-click handoff to a new linked Spec or Design thread
  """
  use FactoryHarnessUiWeb, :live_view

  on_mount FactoryHarnessUiWeb.WorkspaceSidebarHook

  alias FactoryHarnessUi.{ResearchTopics, Workspaces}
  alias FactoryHarnessUi.ResearchTopics.Upload
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.{Markdown, WorkspaceShell}

  @impl true
  def mount(%{"workspace_id" => raw_id}, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw_id),
         %{} = workspace <- Workspaces.get_workspace(id) do
      if connected?(socket), do: Workspaces.subscribe(workspace.id)
      limits = Upload.limits()

      socket =
        socket
        |> assign(
          workspace: workspace,
          workspaces: Workspaces.list_workspaces(),
          writable?: DocBridge.writable?(workspace),
          page_title: "Research · #{workspace.name}",
          notice: Phoenix.Flash.get(socket.assigns.flash, :info),
          error: Phoenix.Flash.get(socket.assigns.flash, :error),
          query: "",
          topics: [],
          visible_topics: [],
          # Index create modal
          create_modal_open?: false,
          new_title: "",
          new_slug: "",
          new_question: "",
          create_error: nil,
          # Detail workbench state
          topic: nil,
          selected_path: "summary.md",
          selected_entry: nil,
          doc_content: "",
          doc_saved_content: "",
          doc_sha256: nil,
          doc_immutable?: false,
          doc_text?: true,
          editor_tab: :preview,
          cas_conflict: nil,
          # Detail action panels
          action_drawer: nil,
          new_note_name: "",
          new_note_error: nil,
          snapshot_url: "",
          snapshot_published_at: "",
          snapshot_error: nil,
          upload_error: nil,
          link_kind: "initiative",
          link_title: "",
          link_slug: "",
          link_error: nil
        )
        |> allow_upload(:source_file,
          accept: limits.accepted_extensions,
          max_entries: limits.max_files,
          max_file_size: limits.max_file_bytes
        )
        |> reload_topics()

      {:ok, socket}
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :show ->
        slug = params["slug"] || ""
        requested_file = params["file"]
        {:noreply, load_topic(socket, slug, requested_file)}

      _index ->
        {:noreply,
         socket
         |> assign(
           topic: nil,
           cas_conflict: nil,
           action_drawer: nil,
           page_title: "Research · #{socket.assigns.workspace.name}"
         )
         |> reload_topics()}
    end
  end

  @impl true
  def handle_info({:research_updated, workspace_id, slug}, socket)
      when workspace_id == socket.assigns.workspace.id do
    socket = reload_topics(socket)

    socket =
      if socket.assigns.topic && socket.assigns.topic.slug == slug do
        case ResearchTopics.get_topic(socket.assigns.workspace, slug) do
          {:ok, fresh_topic} -> assign(socket, :topic, fresh_topic)
          _ -> socket
        end
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # -- Catalog Events -------------------------------------------------------

  @impl true
  def handle_event("filter_topics", %{"query" => query}, socket) do
    {:noreply,
     socket
     |> assign(:query, query)
     |> apply_topic_filter()}
  end

  def handle_event("open_create_modal", _params, socket) do
    {:noreply,
     assign(socket,
       create_modal_open?: true,
       new_title: "",
       new_slug: "",
       new_question: "",
       create_error: nil
     )}
  end

  def handle_event("close_create_modal", _params, socket) do
    {:noreply, assign(socket, create_modal_open?: false, create_error: nil)}
  end

  def handle_event("create_topic", params, socket) do
    title = params["title"] || ""
    slug = params["slug"] || ""
    question = params["question"] || ""

    case ResearchTopics.create_topic(socket.assigns.workspace, %{
           title: title,
           slug: slug,
           question: question
         }) do
      {:ok, topic} ->
        {:noreply,
         socket
         |> assign(
           create_modal_open?: false,
           create_error: nil,
           notice: "Created research/#{topic.slug}."
         )
         |> reload_topics()
         |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/research/#{topic.slug}")}

      {:error, :invalid_title} ->
        {:noreply,
         assign(socket,
           new_title: title,
           new_slug: slug,
           new_question: question,
           create_error: "Enter a topic title."
         )}

      {:error, :invalid_slug} ->
        {:noreply,
         assign(socket,
           new_title: title,
           new_slug: slug,
           new_question: question,
           create_error:
             "Use a lowercase alphanumeric slug (hyphens allowed; reserved slugs ideas/links/blogs are disallowed)."
         )}

      {:error, :already_exists} ->
        {:noreply,
         assign(socket,
           new_title: title,
           new_slug: slug,
           new_question: question,
           create_error: "A Research Topic with that slug already exists."
         )}

      {:error, :read_only} ->
        {:noreply, assign(socket, create_error: "This workspace is read-only.")}
    end
  end

  # -- Detail Navigation & Editing ------------------------------------------

  def handle_event("select_file", %{"path" => path}, socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        {:noreply,
         socket
         |> assign(notice: nil, error: nil, cas_conflict: nil)
         |> load_selected_file(slug, path)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("switch_editor_tab", %{"tab" => tab}, socket) do
    tab_atom = if tab == "edit" and not socket.assigns.doc_immutable?, do: :edit, else: :preview
    {:noreply, assign(socket, :editor_tab, tab_atom)}
  end

  def handle_event("update_doc_draft", %{"content" => content}, socket) do
    {:noreply, assign(socket, :doc_content, content)}
  end

  def handle_event("save_document", params, socket) do
    draft = Map.get(params, "content", socket.assigns.doc_content)

    case socket.assigns.topic do
      %{slug: slug} ->
        # An overwrite accepts only the revision shown in the conflict banner.
        # If another edit lands meanwhile, return a new conflict.
        request =
          case {params["overwrite"], socket.assigns.cas_conflict} do
            {nil, _} ->
              %{
                base: socket.assigns.doc_saved_content,
                sha256: socket.assigns.doc_sha256,
                draft: draft
              }

            {revision, %{external_revision: revision, external_content: current}} ->
              %{base: current, sha256: revision, draft: draft}

            _ ->
              %{}
          end

        case ResearchTopics.save_document(
               socket.assigns.workspace,
               slug,
               socket.assigns.selected_path,
               request
             ) do
          {:ok, saved} ->
            {:noreply,
             socket
             |> assign(
               doc_content: saved.content,
               doc_saved_content: saved.content,
               doc_sha256: saved.sha256,
               cas_conflict: nil,
               notice: "Saved #{saved.path}.",
               error: nil
             )
             |> refresh_current_topic()}

          {:error, {:cas_conflict, conflict}} ->
            {:noreply,
             assign(socket,
               doc_content: draft,
               cas_conflict: conflict,
               error: "This file changed on disk since you opened it. Review the conflict below."
             )}

          {:error, :immutable_source} ->
            {:noreply, assign(socket, :error, "Sources under sources/ are immutable.")}

          {:error, reason} ->
            {:noreply, assign(socket, :error, "Could not save file (#{reason}).")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("reload_latest_document", _params, socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        {:noreply,
         socket
         |> assign(cas_conflict: nil, error: nil, notice: "Reloaded latest version from disk.")
         |> load_selected_file(slug, socket.assigns.selected_path)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("refresh_topic_summary", _params, socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        case ResearchTopics.refresh_summary(socket.assigns.workspace, slug) do
          {:ok, result} ->
            mode_note =
              if result.mode == :deterministic,
                do: "Refreshed summary.md from topic notes and sources.",
                else: "Synthesized summary.md."

            {:noreply,
             socket
             |> assign(notice: mode_note, error: nil, cas_conflict: nil)
             |> refresh_current_topic()
             |> load_selected_file(slug, "summary.md")}

          {:error, :summary_changed} ->
            {:noreply,
             socket
             |> load_selected_file(slug, "summary.md")
             |> assign(
               notice: nil,
               error:
                 "The summary changed during refresh. Review the latest version and try again."
             )}

          {:error, reason} ->
            {:noreply, assign(socket, :error, "Could not refresh summary (#{reason}).")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # -- Action Drawers (New Note / Snapshot URL / Upload / Links) ------------

  def handle_event("toggle_action_drawer", %{"drawer" => name}, socket) do
    target =
      case name do
        "note" -> :note
        "snapshot" -> :snapshot
        "upload" -> :upload
        "link" -> :link
        _ -> nil
      end

    next = if socket.assigns.action_drawer == target, do: nil, else: target

    {:noreply,
     assign(socket,
       action_drawer: next,
       new_note_error: nil,
       snapshot_error: nil,
       upload_error: nil,
       link_error: nil
     )}
  end

  def handle_event("create_note", %{"name" => raw_name}, socket) do
    trimmed = String.trim(raw_name || "")

    leaf =
      if trimmed != "" and not String.ends_with?(String.downcase(trimmed), [".md", ".markdown"]),
        do: trimmed <> ".md",
        else: trimmed

    case socket.assigns.topic do
      %{slug: slug, title: title} ->
        heading = leaf |> Path.rootname() |> String.replace(["-", "_"], " ")
        starter = "# #{title} — #{heading}\n\n- \n"

        case ResearchTopics.create_document(socket.assigns.workspace, slug, leaf, starter) do
          {:ok, created} ->
            {:noreply,
             socket
             |> assign(
               action_drawer: nil,
               new_note_name: "",
               new_note_error: nil,
               notice: "Created #{created.path}."
             )
             |> refresh_current_topic()
             |> open_created_file(slug, created.path, :edit)}

          {:error, :filename_conflict} ->
            {:noreply,
             assign(socket,
               new_note_name: raw_name,
               new_note_error: "A note with that name already exists."
             )}

          {:error, reason} ->
            {:noreply,
             assign(socket,
               new_note_name: raw_name,
               new_note_error: "Invalid note filename (#{reason}). Use a single .md filename."
             )}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("snapshot_url", params, socket) do
    url = String.trim(params["url"] || "")
    published_at = String.trim(params["published_at"] || "")
    opts = if published_at != "", do: [published_at: published_at], else: []

    case socket.assigns.topic do
      %{slug: slug} ->
        case ResearchTopics.snapshot_source(socket.assigns.workspace, slug, url, opts) do
          {:ok, created} ->
            {:noreply,
             socket
             |> assign(
               action_drawer: nil,
               snapshot_url: "",
               snapshot_published_at: "",
               snapshot_error: nil,
               notice: "Captured immutable snapshot #{created.name}."
             )
             |> refresh_current_topic()
             |> open_created_file(slug, created.path, :preview)}

          {:error, reason} ->
            {:noreply,
             assign(socket,
               snapshot_url: url,
               snapshot_published_at: published_at,
               snapshot_error: humanize_snapshot_error(reason)
             )}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("validate_source_upload", _params, socket), do: {:noreply, socket}

  def handle_event("upload_sources", _params, socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        files =
          consume_uploaded_entries(socket, :source_file, fn %{path: tmp_path}, entry ->
            {:ok,
             %{
               name: entry.client_name,
               mime: entry.client_type,
               bytes: File.read!(tmp_path)
             }}
          end)

        case files do
          [] ->
            {:noreply, assign(socket, :upload_error, "Choose at least one file to upload.")}

          list ->
            case ResearchTopics.upload_sources(socket.assigns.workspace, slug, list) do
              {:ok, %{saved: saved, failed: failed}} ->
                first_saved = List.first(saved)

                notice =
                  case {length(saved), length(failed)} do
                    {s, 0} -> "Uploaded #{s} immutable source#{if s == 1, do: "", else: "s"}."
                    {s, f} -> "Uploaded #{s} source(s); #{f} skipped (duplicate filename)."
                  end

                socket =
                  socket
                  |> assign(action_drawer: nil, upload_error: nil, notice: notice)
                  |> refresh_current_topic()

                socket =
                  if first_saved,
                    do: open_created_file(socket, slug, first_saved.path, :preview),
                    else: socket

                {:noreply, socket}

              {:error, reason} ->
                {:noreply, assign(socket, :upload_error, humanize_upload_error(reason))}
            end
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("add_used_by_link", params, socket) do
    kind = params["kind"] || "initiative"
    title = String.trim(params["title"] || "")
    raw_slug = String.trim(params["slug"] || "")
    slug_val = if raw_slug != "", do: raw_slug, else: ResearchTopics.slugify(title)

    case socket.assigns.topic do
      %{slug: topic_slug} ->
        if title == "" and raw_slug == "" do
          {:noreply, assign(socket, :link_error, "Enter a title or slug to link.")}
        else
          case ResearchTopics.add_link(socket.assigns.workspace, topic_slug, %{
                 kind: kind,
                 id: slug_val,
                 slug: slug_val,
                 title: if(title != "", do: title, else: slug_val)
               }) do
            {:ok, _links} ->
              {:noreply,
               socket
               |> assign(
                 action_drawer: nil,
                 link_title: "",
                 link_slug: "",
                 link_error: nil,
                 notice: "Recorded used_by link."
               )
               |> refresh_current_topic()}

            {:error, reason} ->
              {:noreply, assign(socket, :link_error, "Could not add link (#{reason}).")}
          end
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_used_by_link", %{"kind" => kind, "id" => id}, socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        _ = ResearchTopics.remove_link(socket.assigns.workspace, slug, kind, id)
        {:noreply, socket |> assign(:notice, "Removed link.") |> refresh_current_topic()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("start_linked_thread", %{"type" => thread_type}, socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        case ResearchTopics.start_thread_from_topic(socket.assigns.workspace, slug, %{
               thread_type: thread_type
             }) do
          {:ok, thread} ->
            {:noreply,
             socket
             |> put_flash(:info, "Started linked #{thread.thread_type} thread ##{thread.slug}.")
             |> push_navigate(
               to: ~p"/workspaces/#{socket.assigns.workspace.id}/threads/#{thread.id}"
             )}

          {:error, reason} ->
            {:noreply, assign(socket, :error, "Could not start thread (#{inspect(reason)}).")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("dismiss_flash", _params, socket) do
    {:noreply, assign(socket, notice: nil, error: nil)}
  end

  # -- Helpers --------------------------------------------------------------

  defp reload_topics(socket) do
    topics = ResearchTopics.list_topics(socket.assigns.workspace)

    socket
    |> assign(:topics, topics)
    |> apply_topic_filter()
  end

  defp apply_topic_filter(socket) do
    q = socket.assigns.query |> to_string() |> String.trim() |> String.downcase()

    visible =
      if q == "" do
        socket.assigns.topics
      else
        Enum.filter(socket.assigns.topics, fn t ->
          String.contains?(String.downcase(t.title), q) or
            String.contains?(String.downcase(t.slug), q) or
            String.contains?(String.downcase(t.summary.gist || ""), q)
        end)
      end

    assign(socket, :visible_topics, visible)
  end

  defp load_topic(socket, slug, requested_file) do
    case ResearchTopics.get_topic(socket.assigns.workspace, slug) do
      {:ok, topic} ->
        default_path =
          cond do
            is_binary(requested_file) and requested_file != "" ->
              requested_file

            Enum.any?(topic.inventory.docs, &(&1.path == "summary.md")) ->
              "summary.md"

            match?([_ | _], topic.inventory.all) ->
              hd(topic.inventory.all).path

            true ->
              "summary.md"
          end

        socket
        |> assign(
          topic: topic,
          page_title: "#{topic.title} · Research · #{socket.assigns.workspace.name}",
          cas_conflict: nil,
          error: nil
        )
        |> load_selected_file(slug, default_path)

      {:error, _} ->
        socket
        |> assign(topic: nil, error: "Research topic '#{slug}' not found.")
        |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/research")
    end
  end

  defp refresh_current_topic(socket) do
    case socket.assigns.topic do
      %{slug: slug} ->
        case ResearchTopics.get_topic(socket.assigns.workspace, slug) do
          {:ok, fresh} -> socket |> assign(:topic, fresh) |> reload_topics()
          _ -> reload_topics(socket)
        end

      _ ->
        reload_topics(socket)
    end
  end

  defp open_created_file(socket, slug, path, tab) do
    if dirty?(socket.assigns) or not is_nil(socket.assigns.cas_conflict) do
      socket
    else
      socket |> assign(:editor_tab, tab) |> load_selected_file(slug, path)
    end
  end

  defp load_selected_file(socket, slug, rel_path) do
    socket = assign(socket, :cas_conflict, nil)

    entry =
      socket.assigns.topic &&
        Enum.find(socket.assigns.topic.inventory.all, &(&1.path == rel_path))

    case ResearchTopics.read_document(socket.assigns.workspace, slug, rel_path) do
      {:ok, doc} ->
        assign(socket,
          selected_path: doc.path,
          selected_entry: entry,
          doc_content: doc.content,
          doc_saved_content: doc.content,
          doc_sha256: doc.sha256,
          doc_immutable?: doc.immutable?,
          doc_text?: true,
          editor_tab: if(doc.immutable?, do: :preview, else: socket.assigns.editor_tab)
        )

      {:error, :non_text} ->
        assign(socket,
          selected_path: rel_path,
          selected_entry: entry,
          doc_content: "",
          doc_saved_content: "",
          doc_sha256: nil,
          doc_immutable?: true,
          doc_text?: false,
          editor_tab: :preview
        )

      {:error, _} ->
        assign(socket,
          selected_path: rel_path,
          selected_entry: entry,
          doc_content: "",
          doc_saved_content: "",
          doc_sha256: nil,
          doc_immutable?: false,
          doc_text?: true,
          editor_tab: :preview
        )
    end
  end

  defp humanize_snapshot_error(:invalid_url),
    do: "Enter a valid public http:// or https:// URL without credentials or fragments."

  defp humanize_snapshot_error(:blocked_destination),
    do: "Blocked destination: private, loopback, or non-public network addresses are refused."

  defp humanize_snapshot_error(:redirect_refused),
    do: "Redirects are refused for source snapshots. Use the final canonical URL directly."

  defp humanize_snapshot_error(:unsupported_media),
    do: "Only text/html, text/plain, and text/markdown pages can be snapshotted."

  defp humanize_snapshot_error(:response_too_large),
    do: "Remote page exceeded the 512 KB snapshot limit."

  defp humanize_snapshot_error(:filename_conflict),
    do: "An immutable snapshot for this URL already exists in sources/."

  defp humanize_snapshot_error(:timeout), do: "Timed out fetching the source URL."
  defp humanize_snapshot_error(reason), do: "Could not capture source snapshot (#{reason})."

  defp humanize_upload_error(:unsupported_type),
    do: "Unsupported file type. Allowed: .md, .markdown, .txt, .pdf, .png, .jpg, .webp."

  defp humanize_upload_error(:file_too_large), do: "File exceeds the 2 MB limit."
  defp humanize_upload_error(:too_many_files), do: "Upload at most 4 files per batch."
  defp humanize_upload_error(:invalid_content), do: "File content did not match its extension."
  defp humanize_upload_error(:filename_conflict), do: "Duplicate filename in upload batch."
  defp humanize_upload_error(reason), do: "Upload rejected (#{reason})."

  defp format_bytes(nil), do: ""
  defp format_bytes(n) when n < 1024, do: "#{n} B"
  defp format_bytes(n) when n < 1_048_576, do: "#{Float.round(n / 1024, 1)} KB"
  defp format_bytes(n), do: "#{Float.round(n / 1_048_576, 1)} MB"

  defp dirty?(assigns) do
    assigns.topic != nil and assigns.doc_text? and not assigns.doc_immutable? and
      assigns.doc_content != assigns.doc_saved_content
  end

  # -- Render ---------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :dirty?, dirty?(assigns))

    ~H"""
    <WorkspaceShell.workspace_shell
      id="research-page"
      file_dirty={to_string(@dirty?)}
      workspaces={@workspaces}
      workspace={@workspace}
      active_nav={:research}
      workspace_switch_suffix="/research"
      workspace_sidebar={@workspace_sidebar}
      settings_path={~p"/models?workspace_id=#{@workspace.id}"}
      accounts_path={~p"/accounts?workspace_id=#{@workspace.id}"}
      provider_usage={@provider_usage}
    >
      <main class="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
        <!-- Header Bar -->
        <header class="flex min-h-[52px] shrink-0 items-center justify-between gap-3 border-b border-border px-5 py-2">
          <div class="flex min-w-0 items-center gap-2.5">
            <%= if @topic do %>
              <.link
                id="research-back-link"
                patch={~p"/workspaces/#{@workspace.id}/research"}
                class="inline-flex h-7 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                ← Research
              </.link>
              <h1 class="truncate font-display text-[16px] font-bold tracking-[-0.02em] text-ink">
                {@topic.title}
              </h1>
              <span class="hidden shrink-0 rounded-pill border border-border bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted sm:inline-flex">
                research/{@topic.slug}
              </span>
            <% else %>
              <h1 class="font-display text-[16px] font-bold tracking-[-0.02em] text-ink">
                Research Topics
              </h1>
              <span class="rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted">
                {length(@topics)}
              </span>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <%= if @topic do %>
              <button
                :if={@writable?}
                id="research-action-note-btn"
                type="button"
                phx-click="toggle_action_drawer"
                phx-value-drawer="note"
                class={[
                  "inline-flex h-7 cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                  @action_drawer == :note && "border-pine bg-pine-bg text-pine-fg",
                  @action_drawer != :note && "border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                + New note
              </button>
              <button
                :if={@writable?}
                id="research-action-snapshot-btn"
                type="button"
                phx-click="toggle_action_drawer"
                phx-value-drawer="snapshot"
                class={[
                  "inline-flex h-7 cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                  @action_drawer == :snapshot && "border-pine bg-pine-bg text-pine-fg",
                  @action_drawer != :snapshot &&
                    "border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                Snapshot URL
              </button>
              <button
                :if={@writable?}
                id="research-action-upload-btn"
                type="button"
                phx-click="toggle_action_drawer"
                phx-value-drawer="upload"
                class={[
                  "inline-flex h-7 cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                  @action_drawer == :upload && "border-pine bg-pine-bg text-pine-fg",
                  @action_drawer != :upload &&
                    "border-border-strong bg-white text-ink hover:bg-surface"
                ]}
              >
                Upload source
              </button>
            <% else %>
              <button
                :if={@writable?}
                id="new-research-topic-btn"
                type="button"
                phx-click="open_create_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control bg-pine px-3 text-[12.5px] font-semibold text-white hover:bg-pine-hover"
              >
                + New topic
              </button>
            <% end %>
          </div>
        </header>

        <!-- Flash Banners -->
        <div
          :if={@notice}
          role="status"
          class="flex items-center justify-between border-b border-pine-border bg-pine-bg px-5 py-2 text-[12.5px] text-pine-fg"
        >
          <span>{@notice}</span>
          <button
            type="button"
            phx-click="dismiss_flash"
            class="cursor-pointer text-[11px] font-semibold opacity-80 hover:opacity-100"
          >
            Dismiss
          </button>
        </div>
        <div
          :if={@error}
          role="alert"
          class="flex items-center justify-between border-b border-error-border bg-error-bg px-5 py-2 text-[12.5px] text-error-fg"
        >
          <span>{@error}</span>
          <button
            type="button"
            phx-click="dismiss_flash"
            class="cursor-pointer text-[11px] font-semibold opacity-80 hover:opacity-100"
          >
            Dismiss
          </button>
        </div>

        <%= if @topic do %>
          <.topic_workbench
            workspace={@workspace}
            topic={@topic}
            writable?={@writable?}
            selected_path={@selected_path}
            selected_entry={@selected_entry}
            doc_content={@doc_content}
            doc_saved_content={@doc_saved_content}
            doc_immutable?={@doc_immutable?}
            doc_text?={@doc_text?}
            dirty?={@dirty?}
            editor_tab={@editor_tab}
            cas_conflict={@cas_conflict}
            action_drawer={@action_drawer}
            new_note_name={@new_note_name}
            new_note_error={@new_note_error}
            snapshot_url={@snapshot_url}
            snapshot_published_at={@snapshot_published_at}
            snapshot_error={@snapshot_error}
            upload_error={@upload_error}
            uploads={@uploads}
            link_kind={@link_kind}
            link_title={@link_title}
            link_slug={@link_slug}
            link_error={@link_error}
          />
        <% else %>
          <.topic_catalog
            workspace={@workspace}
            topics={@visible_topics}
            total_count={length(@topics)}
            query={@query}
            writable?={@writable?}
          />
        <% end %>

        <!-- Create Research Topic Modal -->
        <div
          :if={@create_modal_open?}
          id="create-research-topic-modal"
          role="dialog"
          aria-modal="true"
          aria-label="New Research Topic"
          class="fixed inset-0 z-50 flex items-center justify-center bg-black/45 p-4"
        >
          <div class="w-full max-w-[480px] rounded-[12px] border border-border bg-white p-5 shadow-xl">
            <div class="flex items-center justify-between">
              <h2 class="font-display text-[16px] font-bold text-ink">New Research Topic</h2>
              <button
                type="button"
                phx-click="close_create_modal"
                class="cursor-pointer text-[12px] text-muted hover:text-ink"
              >
                Close
              </button>
            </div>
            <p class="mt-1 text-[12.5px] text-muted">
              Unbounded landscape research stored under
              <code class="font-mono">research/&lt;slug&gt;/</code>
              with <code class="font-mono">summary.md</code>, <code class="font-mono">notes.md</code>, <code class="font-mono">todo.md</code>, and immutable <code class="font-mono">sources/</code>.
            </p>
            <p :if={@create_error} role="alert" class="mt-2.5 text-[12px] text-error-fg">
              {@create_error}
            </p>
            <form id="create-research-topic-form" phx-submit="create_topic" class="mt-4 space-y-3">
              <div>
                <label for="research-topic-title" class="block text-[12px] font-semibold text-ink">
                  Title
                </label>
                <input
                  id="research-topic-title"
                  type="text"
                  name="title"
                  value={@new_title}
                  required
                  placeholder="e.g. Prompt Caching Economics"
                  class="mt-1 h-9 w-full rounded-control border border-border-strong px-3 text-[13px] text-ink focus:border-pine focus:outline-none"
                />
              </div>
              <div>
                <label for="research-topic-slug" class="block text-[12px] font-semibold text-ink">
                  Slug <span class="font-normal text-muted">(optional)</span>
                </label>
                <input
                  id="research-topic-slug"
                  type="text"
                  name="slug"
                  value={@new_slug}
                  placeholder="prompt-caching-economics"
                  class="mt-1 h-9 w-full rounded-control border border-border-strong px-3 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none"
                />
              </div>
              <div>
                <label for="research-topic-question" class="block text-[12px] font-semibold text-ink">
                  Core question <span class="font-normal text-muted">(optional)</span>
                </label>
                <textarea
                  id="research-topic-question"
                  name="question"
                  rows="2"
                  placeholder="What are we trying to learn or decide?"
                  class="mt-1 w-full rounded-control border border-border-strong px-3 py-2 text-[13px] text-ink focus:border-pine focus:outline-none"
                ><%= @new_question %></textarea>
              </div>
              <div class="flex justify-end gap-2 pt-1">
                <button
                  type="button"
                  phx-click="close_create_modal"
                  class="h-8 cursor-pointer rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-canvas"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  class="h-8 cursor-pointer rounded-control bg-pine px-3.5 text-[12.5px] font-semibold text-white hover:bg-pine-hover"
                >
                  Create topic
                </button>
              </div>
            </form>
          </div>
        </div>
      </main>
    </WorkspaceShell.workspace_shell>
    """
  end

  defp topic_catalog(assigns) do
    ~H"""
    <div class="min-h-0 flex-1 overflow-y-auto px-6 py-5">
      <div class="mx-auto max-w-[980px] space-y-5">
        <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <p class="text-[13px] text-muted">
            Long-lived, forward-looking research topics with immutable web/PDF sources, compounding synthesis, and reverse links into initiatives, specs, and designs.
          </p>
          <form
            id="research-filter-form"
            phx-change="filter_topics"
            phx-submit="filter_topics"
            class="shrink-0"
          >
            <input
              type="search"
              name="query"
              value={@query}
              placeholder="Filter topics…"
              aria-label="Filter research topics"
              class="h-8 w-full rounded-control border border-border-strong bg-white px-3 text-[12.5px] text-ink sm:w-[220px] focus:border-pine focus:outline-none"
            />
          </form>
        </div>

        <%= if @topics == [] do %>
          <div class="rounded-[10px] border border-dashed border-border-strong bg-canvas/45 px-6 py-10 text-center">
            <p class="text-[14px] font-semibold text-ink">
              {if @total_count == 0, do: "No Research Topics yet", else: "No topics match your filter"}
            </p>
            <p class="mt-1 text-[12.5px] text-muted">
              Create a topic to capture web snapshots, PDFs, transcripts, and ongoing synthesis outside individual feature threads.
            </p>
            <button
              :if={@total_count == 0 and @writable?}
              type="button"
              phx-click="open_create_modal"
              class="mt-4 inline-flex h-8 cursor-pointer items-center rounded-control bg-pine px-3.5 text-[12.5px] font-semibold text-white hover:bg-pine-hover"
            >
              + Create first topic
            </button>
          </div>
        <% else %>
          <div class="grid grid-cols-1 gap-3 md:grid-cols-2">
            <.link
              :for={t <- @topics}
              id={"research-topic-card-#{t.slug}"}
              patch={~p"/workspaces/#{@workspace.id}/research/#{t.slug}"}
              class="group flex flex-col justify-between rounded-[10px] border border-border bg-white p-4 transition-colors hover:border-pine-border hover:bg-canvas/40"
            >
              <div>
                <div class="flex items-start justify-between gap-2">
                  <div>
                    <h2 class="font-display text-[15px] font-bold text-ink group-hover:text-pine-fg">
                      {t.title}
                    </h2>
                    <div class="mt-0.5 font-mono text-[11px] text-muted">
                      research/{t.slug}
                    </div>
                  </div>
                  <span class={[
                    "shrink-0 rounded-pill border px-2 py-0.5 font-mono text-[10.5px] font-semibold",
                    t.summary.still_true == false &&
                      "border-error-border bg-error-bg text-error-fg",
                    t.summary.still_true != false &&
                      "border-pine-border bg-pine-bg text-pine-fg"
                  ]}>
                    {if t.summary.still_true == false, do: "stale", else: t.summary.status}
                  </span>
                </div>
                <p :if={t.summary.gist != ""} class="mt-2 line-clamp-2 text-[12.5px] text-ink-2">
                  {t.summary.gist}
                </p>
              </div>
              <div class="mt-3 flex flex-wrap items-center gap-3 border-t border-border/70 pt-2.5 font-mono text-[11px] text-muted">
                <span>{t.doc_count} docs</span>
                <span>{t.source_count} sources</span>
                <span :if={t.open_todo_count > 0}>{t.open_todo_count} open todo</span>
                <span :if={length(t.used_by) > 0}>used by {length(t.used_by)}</span>
              </div>
            </.link>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp topic_workbench(assigns) do
    ~H"""
    <div class="flex min-h-0 flex-1 flex-col overflow-hidden">
      <!-- Action Drawers -->
      <section
        :if={@action_drawer == :note}
        id="research-new-note-drawer"
        class="shrink-0 border-b border-border bg-canvas/70 px-5 py-3"
      >
        <form phx-submit="create_note" class="flex flex-wrap items-center gap-2">
          <label for="new-note-name-input" class="text-[12px] font-semibold text-ink">
            New Markdown note:
          </label>
          <input
            id="new-note-name-input"
            type="text"
            name="name"
            value={@new_note_name}
            placeholder="benchmarks.md"
            required
            class="h-8 w-[240px] rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12.5px] text-ink focus:border-pine focus:outline-none"
          />
          <button
            type="submit"
            class="h-8 cursor-pointer rounded-control bg-pine px-3 text-[12px] font-semibold text-white hover:bg-pine-hover"
          >
            Create
          </button>
          <span :if={@new_note_error} role="alert" class="text-[12px] text-error-fg">
            {@new_note_error}
          </span>
        </form>
      </section>

      <section
        :if={@action_drawer == :snapshot}
        id="research-snapshot-drawer"
        class="shrink-0 border-b border-border bg-canvas/70 px-5 py-3"
      >
        <form phx-submit="snapshot_url" class="flex flex-wrap items-center gap-2">
          <label for="snapshot-url-input" class="text-[12px] font-semibold text-ink">
            Public URL:
          </label>
          <input
            id="snapshot-url-input"
            type="url"
            name="url"
            value={@snapshot_url}
            placeholder="https://example.org/article"
            required
            class="h-8 min-w-[260px] flex-1 rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
          />
          <input
            id="snapshot-published-input"
            type="text"
            name="published_at"
            value={@snapshot_published_at}
            placeholder="Published YYYY-MM-DD (optional)"
            class="h-8 w-[210px] rounded-control border border-border-strong bg-white px-2.5 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
          />
          <button
            type="submit"
            phx-disable-with="Capturing…"
            class="h-8 cursor-pointer rounded-control bg-pine px-3 text-[12px] font-semibold text-white hover:bg-pine-hover disabled:opacity-60"
          >
            Capture inert snapshot
          </button>
        </form>
        <p class="mt-1.5 text-[11.5px] text-muted">
          Guarded public-only fetch (no redirects, cookies, or private IPs). Saved as an immutable escaped note under <code class="font-mono">sources/</code>.
        </p>
        <p :if={@snapshot_error} role="alert" class="mt-1.5 text-[12px] text-error-fg">
          {@snapshot_error}
        </p>
      </section>

      <section
        :if={@action_drawer == :upload}
        id="research-upload-drawer"
        class="shrink-0 border-b border-border bg-canvas/70 px-5 py-3"
      >
        <form
          id="research-upload-form"
          phx-change="validate_source_upload"
          phx-submit="upload_sources"
          class="flex flex-wrap items-center gap-3"
        >
          <.live_file_input
            upload={@uploads.source_file}
            class="text-[12px] text-ink file:mr-2 file:rounded-control file:border file:border-border-strong file:bg-white file:px-2.5 file:py-1 file:text-[12px] file:font-semibold"
          />
          <button
            type="submit"
            class="h-8 cursor-pointer rounded-control bg-pine px-3 text-[12px] font-semibold text-white hover:bg-pine-hover"
          >
            Upload to sources/
          </button>
        </form>
        <p class="mt-1.5 text-[11.5px] text-muted">
          Accepted: .md, .markdown, .txt, .pdf, .png, .jpg, .webp (max 4 files, 2 MB each). Stored create-only as immutable raw sources.
        </p>
        <p :if={@upload_error} role="alert" class="mt-1.5 text-[12px] text-error-fg">
          {@upload_error}
        </p>
      </section>

      <div class="flex min-h-0 flex-1 overflow-hidden">
        <!-- Left Topic Inventory & Reverse Links -->
        <aside class="flex w-[260px] shrink-0 flex-col overflow-y-auto border-r border-border bg-canvas/35 p-3.5">
          <div>
            <div class="mb-1.5 px-1 text-[11px] font-semibold uppercase tracking-wide text-muted">
              Knowledge Docs ({length(@topic.inventory.docs)})
            </div>
            <ul class="space-y-0.5">
              <li :for={doc <- @topic.inventory.docs}>
                <button
                  type="button"
                  phx-click="select_file"
                  phx-value-path={doc.path}
                  class={[
                    "flex w-full cursor-pointer items-center justify-between rounded-control px-2.5 py-1.5 text-left font-mono text-[12px] transition-colors",
                    @selected_path == doc.path && "bg-pine-bg font-semibold text-pine-fg",
                    @selected_path != doc.path && "text-ink-2 hover:bg-white hover:text-ink"
                  ]}
                >
                  <span class="truncate">{doc.name}</span>
                  <span class="ml-1 shrink-0 text-[10px] opacity-70">
                    {format_bytes(doc.size_bytes)}
                  </span>
                </button>
              </li>
            </ul>
          </div>

          <div class="mt-5">
            <div class="mb-1.5 flex items-center justify-between px-1 text-[11px] font-semibold uppercase tracking-wide text-muted">
              <span>Immutable Sources ({length(@topic.inventory.sources)})</span>
              <span class="font-mono text-[10px] lowercase opacity-75">read-only</span>
            </div>
            <%= if @topic.inventory.sources == [] do %>
              <p class="px-1.5 text-[12px] text-muted">
                No raw sources captured yet.
              </p>
            <% else %>
              <ul class="space-y-0.5">
                <li :for={src <- @topic.inventory.sources}>
                  <button
                    type="button"
                    phx-click="select_file"
                    phx-value-path={src.path}
                    class={[
                      "flex w-full cursor-pointer items-center justify-between rounded-control px-2.5 py-1.5 text-left font-mono text-[11.5px] transition-colors",
                      @selected_path == src.path && "bg-pine-bg font-semibold text-pine-fg",
                      @selected_path != src.path && "text-ink-2 hover:bg-white hover:text-ink"
                    ]}
                  >
                    <span class="truncate" title={src.name}>{src.name}</span>
                    <span class="ml-1 shrink-0 text-[10px] uppercase opacity-70">{src.kind}</span>
                  </button>
                </li>
              </ul>
            <% end %>
          </div>

          <!-- Reverse Links (`used_by`) -->
          <div class="mt-5 border-t border-border pt-4">
            <div class="mb-1.5 flex items-center justify-between px-1">
              <span class="text-[11px] font-semibold uppercase tracking-wide text-muted">
                Used By ({length(@topic.used_by)})
              </span>
              <button
                :if={@writable?}
                id="research-add-link-toggle"
                type="button"
                phx-click="toggle_action_drawer"
                phx-value-drawer="link"
                class="cursor-pointer text-[11px] font-semibold text-pine-fg hover:underline"
              >
                + Link
              </button>
            </div>

            <form
              :if={@action_drawer == :link}
              id="research-add-link-form"
              phx-submit="add_used_by_link"
              class="mb-2.5 space-y-1.5 rounded-control border border-border bg-white p-2"
            >
              <select
                name="kind"
                class="h-7 w-full rounded-control border border-border-strong bg-white px-2 text-[11.5px] text-ink"
              >
                <option value="initiative" selected={@link_kind == "initiative"}>Initiative</option>
                <option value="epic" selected={@link_kind == "epic"}>Epic</option>
                <option value="thread" selected={@link_kind == "thread"}>Thread / Spec</option>
                <option value="design" selected={@link_kind == "design"}>Design</option>
                <option value="journey" selected={@link_kind == "journey"}>Journey</option>
              </select>
              <input
                type="text"
                name="title"
                value={@link_title}
                placeholder="Target title"
                class="h-7 w-full rounded-control border border-border-strong px-2 text-[11.5px] text-ink"
              />
              <input
                type="text"
                name="slug"
                value={@link_slug}
                placeholder="Slug or ID (optional)"
                class="h-7 w-full rounded-control border border-border-strong px-2 font-mono text-[11px] text-ink"
              />
              <p :if={@link_error} class="text-[11px] text-error-fg">{@link_error}</p>
              <button
                type="submit"
                class="h-7 w-full cursor-pointer rounded-control bg-pine text-[11.5px] font-semibold text-white hover:bg-pine-hover"
              >
                Add link
              </button>
            </form>

            <%= if @topic.used_by == [] do %>
              <p class="px-1.5 text-[12px] text-muted">
                Not linked to any initiative, spec, or journey yet.
              </p>
            <% else %>
              <ul class="space-y-1">
                <li
                  :for={link <- @topic.used_by}
                  class="flex items-center justify-between gap-1.5 rounded-control border border-border/80 bg-white px-2 py-1.5 text-[11.5px]"
                >
                  <div class="min-w-0">
                    <span class="rounded bg-canvas px-1 py-0.5 font-mono text-[10px] uppercase text-muted">
                      {link.kind}
                    </span>
                    <span class="ml-1 truncate font-medium text-ink">{link.title}</span>
                  </div>
                  <button
                    :if={@writable? and not Map.get(link, :inferred?, false)}
                    type="button"
                    phx-click="remove_used_by_link"
                    phx-value-kind={link.kind}
                    phx-value-id={link.id}
                    aria-label={"Remove #{link.title} link"}
                    class="shrink-0 cursor-pointer text-[11px] text-muted hover:text-error-fg"
                  >
                    ×
                  </button>
                </li>
              </ul>
            <% end %>

            <!-- Handoff Actions -->
            <div :if={@writable?} class="mt-3 space-y-1.5">
              <button
                id="research-start-spec-btn"
                type="button"
                phx-click="start_linked_thread"
                phx-value-type="spec"
                class="w-full cursor-pointer rounded-control border border-border-strong bg-white px-2.5 py-1.5 text-center text-[12px] font-semibold text-ink hover:bg-surface"
              >
                Start linked Spec thread →
              </button>
              <button
                id="research-start-design-btn"
                type="button"
                phx-click="start_linked_thread"
                phx-value-type="design"
                class="w-full cursor-pointer rounded-control border border-border-strong bg-white px-2.5 py-1.5 text-center text-[12px] font-semibold text-ink hover:bg-surface"
              >
                Start linked Design thread →
              </button>
            </div>
          </div>
        </aside>

        <!-- Main Reading / Editing Workbench -->
        <section class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
          <div class="flex h-10 shrink-0 items-center justify-between border-b border-border px-5">
            <div class="flex items-center gap-3">
              <span class="font-mono text-[12.5px] font-semibold text-ink">{@selected_path}</span>
              <span
                :if={@doc_immutable?}
                class="rounded-pill border border-border bg-canvas px-2 py-0.5 font-mono text-[10.5px] font-semibold text-muted"
              >
                Immutable source
              </span>
              <span
                :if={@dirty?}
                class="rounded-pill bg-amber-100 px-2 py-0.5 font-mono text-[10.5px] font-semibold text-amber-800"
              >
                Unsaved
              </span>
            </div>

            <div class="flex items-center gap-2">
              <button
                :if={@selected_path == "summary.md" and @writable? and not @dirty?}
                id="research-topic-refresh-summary-btn"
                type="button"
                phx-click="refresh_topic_summary"
                phx-disable-with="Refreshing…"
                class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-surface disabled:opacity-60"
              >
                Refresh summary
              </button>

              <div
                :if={@doc_text? and not @doc_immutable?}
                class="flex items-center gap-1 rounded-control bg-canvas p-0.5"
              >
                <button
                  id="research-tab-preview"
                  type="button"
                  phx-click="switch_editor_tab"
                  phx-value-tab="preview"
                  class={[
                    "cursor-pointer rounded-control px-2.5 py-1 text-[11.5px] font-semibold",
                    @editor_tab == :preview && "bg-white text-ink shadow-xs",
                    @editor_tab != :preview && "text-muted hover:text-ink"
                  ]}
                >
                  Preview
                </button>
                <button
                  :if={@writable?}
                  id="research-tab-edit"
                  type="button"
                  phx-click="switch_editor_tab"
                  phx-value-tab="edit"
                  class={[
                    "cursor-pointer rounded-control px-2.5 py-1 text-[11.5px] font-semibold",
                    @editor_tab == :edit && "bg-white text-ink shadow-xs",
                    @editor_tab != :edit && "text-muted hover:text-ink"
                  ]}
                >
                  Edit
                </button>
              </div>
            </div>
          </div>

          <!-- CAS Conflict Banner with Section-Level Diff Hunks -->
          <div
            :if={@cas_conflict}
            id="research-cas-conflict-banner"
            role="alert"
            class="shrink-0 border-b border-error-border bg-error-bg/70 px-5 py-3 text-[12.5px]"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="font-semibold text-error-fg">
                Concurrent edit conflict in {@selected_path}
                <span :if={@cas_conflict.affected_sections != []} class="font-normal">
                  — changed sections: {Enum.join(@cas_conflict.affected_sections, ", ")}
                </span>
              </div>
              <div class="flex items-center gap-2">
                <button
                  id="research-cas-reload-btn"
                  type="button"
                  phx-click="reload_latest_document"
                  data-confirm={@dirty? && "Discard your draft and reload the latest version?"}
                  class="h-7 cursor-pointer rounded-control border border-border-strong bg-white px-2.5 text-[11.5px] font-semibold text-ink hover:bg-canvas"
                >
                  Reload latest
                </button>
                <button
                  id="research-cas-overwrite-btn"
                  type="button"
                  phx-click="save_document"
                  phx-value-overwrite={@cas_conflict.external_revision}
                  class="h-7 cursor-pointer rounded-control bg-error-fg px-2.5 text-[11.5px] font-semibold text-white"
                >
                  Overwrite with my draft
                </button>
              </div>
            </div>
            <div
              :if={@cas_conflict.hunks != []}
              class="mt-2 max-h-[160px] overflow-y-auto rounded border border-border bg-white p-2 font-mono text-[11px]"
            >
              <div :for={hunk <- @cas_conflict.hunks} class="mb-1.5 last:mb-0">
                <div :for={line <- hunk.removed} class="bg-red-50 px-1 text-red-700">
                  - {String.trim_trailing(line, "\n")}
                </div>
                <div :for={line <- hunk.added} class="bg-emerald-50 px-1 text-emerald-700">
                  + {String.trim_trailing(line, "\n")}
                </div>
              </div>
            </div>
          </div>

          <!-- Document Body -->
          <div class="min-h-0 flex-1 overflow-y-auto p-6">
            <%= cond do %>
              <% not @doc_text? and @selected_entry != nil -> %>
                <div class="mx-auto max-w-[760px] space-y-4">
                  <div class="rounded-[10px] border border-border bg-canvas/50 p-4">
                    <div class="font-mono text-[13px] font-semibold text-ink">
                      {@selected_entry.name}
                    </div>
                    <div class="mt-1 text-[12px] text-muted">
                      Immutable {to_string(@selected_entry.kind)} source · {format_bytes(
                        @selected_entry.size_bytes
                      )}
                    </div>
                    <a
                      href={"/workspaces/#{@workspace.id}/research/#{@topic.slug}/sources/#{URI.encode(@selected_entry.name)}"}
                      target="_blank"
                      rel="noopener noreferrer"
                      class="mt-3 inline-flex h-8 items-center rounded-control bg-pine px-3 text-[12px] font-semibold text-white hover:bg-pine-hover"
                    >
                      Open / Download source ↗
                    </a>
                  </div>
                  <img
                    :if={@selected_entry.kind == :image}
                    src={"/workspaces/#{@workspace.id}/research/#{@topic.slug}/sources/#{URI.encode(@selected_entry.name)}"}
                    alt={@selected_entry.name}
                    class="max-h-[540px] rounded-[8px] border border-border object-contain"
                  />
                </div>
              <% @editor_tab == :edit and not @doc_immutable? -> %>
                <form
                  id="research-doc-edit-form"
                  phx-change="update_doc_draft"
                  phx-submit="save_document"
                  class="flex h-full flex-col gap-3"
                >
                  <textarea
                    id="research-doc-textarea"
                    name="content"
                    class="min-h-[360px] flex-1 resize-none rounded-[8px] border border-border-strong p-3.5 font-mono text-[13px] leading-relaxed text-ink focus:border-pine focus:outline-none"
                  ><%= @doc_content %></textarea>
                  <div class="flex items-center justify-end gap-2">
                    <button
                      type="submit"
                      class="h-8 cursor-pointer rounded-control bg-pine px-4 text-[12.5px] font-semibold text-white hover:bg-pine-hover"
                    >
                      Save changes
                    </button>
                  </div>
                </form>
              <% true -> %>
                <div class="mx-auto max-w-[760px]">
                  <Markdown.markdown content={@doc_content} class="prose prose-sm max-w-none" />
                </div>
            <% end %>
          </div>
        </section>
      </div>
    </div>
    """
  end
end
