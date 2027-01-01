defmodule FactoryHarnessUiWeb.FrozenDataLive do
  @moduledoc """
  Workspace Frozen Data Catalog & Revision Inspector LiveView.

  Routes:
  - `/workspaces/:workspace_id/frozen-data` — Dataset catalog, active ephemeral
    seeded DB leases, default workspace fixture selector, custom root linkage,
    and Research thread launcher (`frozen-data-create` skill).
  - `/workspaces/:workspace_id/frozen-data/:dataset_id` — Content-addressed
    revision inspector (Lineage & Parameters, Revisions, Files & Checksums,
    Usage Docs, SHA-256 verification, dry-boot check, and ephemeral DB boot).
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{FrozenData, Runtime, Skills, Threads, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.FrozenDataLive.Components, as: FrozenComponents

  @write_events ~w(
    save_root
    reset_root
    set_default
    clear_default
    verify_checksums
    dry_boot_verify
    boot_temp_db
    release_run
    freeze_new_dataset
  )

  @impl true
  def mount(%{"workspace_id" => raw_id}, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw_id),
         %{} = workspace <- Workspaces.get_workspace(id) do
      if connected?(socket), do: Workspaces.subscribe(workspace.id)

      socket =
        socket
        |> assign(
          workspace: workspace,
          writable?: DocBridge.writable?(workspace),
          page_title: "Frozen Data · #{workspace.name}",
          query: "",
          datasets: [],
          diagnostics: [],
          capped?: false,
          active_runs: [],
          settings: nil,
          resolved_root: nil,
          # Detail state
          dataset: nil,
          selected_revision: nil,
          detail_tab: :lineage,
          selected_doc_path: nil,
          selected_doc: nil,
          doc_error: nil,
          checksum_report: nil,
          dry_boot_report: nil,
          last_booted_run: nil,
          # Modals
          modal: nil,
          root_input: "",
          modal_error: nil
        )
        |> attach_hook(:frozen_write_guard, :handle_event, &check_write_access/3)
        |> reload_workspace_data()

      {:ok, socket}
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :show ->
        {:noreply, load_dataset(socket, params["dataset_id"], params["revision"])}

      _index ->
        {:noreply,
         socket
         |> assign(
           dataset: nil,
           selected_revision: nil,
           selected_doc_path: nil,
           selected_doc: nil,
           doc_error: nil,
           checksum_report: nil,
           dry_boot_report: nil,
           last_booted_run: nil,
           modal: nil,
           modal_error: nil,
           page_title: "Frozen Data · #{socket.assigns.workspace.name}"
         )
         |> reload_workspace_data()}
    end
  end

  @impl true
  def handle_info({:frozen_data_updated, ws_id}, socket) do
    if ws_id == socket.assigns.workspace.id do
      socket = reload_workspace_data(socket)

      socket =
        if socket.assigns.live_action == :show and socket.assigns.dataset do
          rev = socket.assigns.selected_revision && socket.assigns.selected_revision.revision
          load_dataset(socket, socket.assigns.dataset.id, rev)
        else
          socket
        end

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # --- Catalog Events -----------------------------------------------------

  @impl true
  def handle_event("search_datasets", %{"q" => q}, socket) do
    {:noreply, socket |> assign(:query, String.trim(q || "")) |> reload_workspace_data()}
  end

  def handle_event("open_root_modal", _params, socket) do
    current = (socket.assigns.settings && socket.assigns.settings.root_path) || ""
    {:noreply, assign(socket, modal: :root_modal, root_input: current, modal_error: nil)}
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply, assign(socket, modal: nil, modal_error: nil)}
  end

  def handle_event("save_root", %{"root_path" => raw_path}, socket) do
    path = String.trim(raw_path || "")

    case FrozenData.configure_root(socket.assigns.workspace, path) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> assign(modal: nil, modal_error: nil)
         |> reload_workspace_data()
         |> put_flash(:info, "Frozen Data folder updated.")}

      {:error, reason} ->
        {:noreply, assign(socket, root_input: path, modal_error: format_error(reason))}
    end
  end

  def handle_event("reset_root", _params, socket) do
    case FrozenData.configure_root(socket.assigns.workspace, nil) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> assign(modal: nil, modal_error: nil)
         |> reload_workspace_data()
         |> put_flash(:info, "Reset Frozen Data folder to the workspace default.")}

      {:error, reason} ->
        {:noreply, assign(socket, modal_error: format_error(reason))}
    end
  end

  def handle_event("set_default", %{"ref" => ref}, socket) do
    case FrozenData.set_default_dataset(socket.assigns.workspace, ref) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> reload_workspace_data()
         |> put_flash(:info, "Workspace default fixture set to #{ref}.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, format_error(reason))}
    end
  end

  def handle_event("clear_default", _params, socket) do
    case FrozenData.set_default_dataset(socket.assigns.workspace, nil) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> reload_workspace_data()
         |> put_flash(:info, "Cleared workspace default fixture.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, format_error(reason))}
    end
  end

  def handle_event("release_run", %{"id" => raw_id}, socket) do
    ws_id = socket.assigns.workspace.id

    with {run_id, ""} when run_id > 0 <- Integer.parse(raw_id),
         true <- Enum.any?(FrozenData.list_active_runs(ws_id), &(&1.id == run_id)) do
      case FrozenData.release_run(run_id, reason: "Stopped from Frozen Data UI.") do
        {:ok, _run} ->
          {:noreply,
           socket
           |> reload_workspace_data()
           |> put_flash(:info, "Stopped and cleaned up ephemeral database ##{run_id}.")}

        {:error, :cleanup_pending} ->
          {:noreply,
           socket
           |> reload_workspace_data()
           |> put_flash(:info, "Cancellation requested for ephemeral database ##{run_id}.")}

        {:error, reason} ->
          {:noreply,
           socket
           |> reload_workspace_data()
           |> put_flash(:error, format_error(reason))}
      end
    else
      _ ->
        {:noreply, put_flash(socket, :error, "Active ephemeral run not found in this workspace.")}
    end
  end

  def handle_event("freeze_new_dataset", _params, socket) do
    ws = socket.assigns.workspace
    repo = List.first(ws.repo_paths || [])
    prompt = build_freeze_dataset_prompt(ws)

    attrs = %{
      title: "Freeze new dataset",
      thread_type: "research",
      repo_path: repo
    }

    with {:ok, thread} <- Threads.create_thread(ws, attrs),
         {:ok, _msg} <-
           Threads.create_message(thread, %{
             role: "user",
             author: "You",
             kind: "chat",
             body: prompt
           }) do
      runtime = Application.get_env(:factory_harness_ui, :runtime_module, Runtime)

      case runtime.run_planner(thread, prompt, mode: :research) do
        {:ok, _} ->
          {:noreply, push_navigate(socket, to: ~p"/workspaces/#{ws.id}/threads/#{thread.id}")}

        {:error, _} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Research did not start. Check your planner settings and retry in the new thread."
           )}
      end
    else
      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Could not start Research thread: #{inspect(reason)}")}
    end
  end

  # --- Detail Events ------------------------------------------------------

  def handle_event("select_tab", %{"tab" => tab}, socket) do
    parsed =
      case tab do
        "lineage" -> :lineage
        "revisions" -> :revisions
        "files" -> :files
        "docs" -> :docs
        _ -> :lineage
      end

    socket = assign(socket, :detail_tab, parsed)

    socket =
      if parsed == :docs and is_nil(socket.assigns.selected_doc) and
           socket.assigns.selected_revision != nil do
        load_first_usage_doc(socket, socket.assigns.selected_revision)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("select_revision", %{"revision" => rev}, socket) do
    case socket.assigns.dataset do
      %{id: id} ->
        {:noreply,
         push_patch(socket,
           to: ~p"/workspaces/#{socket.assigns.workspace.id}/frozen-data/#{id}?revision=#{rev}"
         )}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("select_doc", %{"path" => rel_path}, socket) do
    case socket.assigns.selected_revision do
      %{id: id, revision: rev} ->
        {:noreply, load_usage_doc(socket, id, rev, rel_path)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("verify_checksums", _params, socket) do
    case socket.assigns.selected_revision do
      %{id: id, revision: rev} ->
        case FrozenData.verify_payload_checksums(socket.assigns.workspace, id, rev) do
          {:ok, report} ->
            flash_kind = if report.status == :verified, do: :info, else: :error

            flash_msg =
              case report.status do
                :verified -> "All #{length(report.files)} files match their SHA-256 digests."
                :tampered -> "Checksum mismatch detected! Do not boot this revision."
                :incomplete -> "One or more declared payload files are missing."
              end

            {:noreply,
             socket
             |> assign(:checksum_report, report)
             |> reload_workspace_data()
             |> load_dataset(id, rev)
             |> put_flash(flash_kind, flash_msg)}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, format_error(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("dry_boot_verify", _params, socket) do
    case socket.assigns.selected_revision do
      %{id: id, revision: rev} ->
        case FrozenData.verify_revision(socket.assigns.workspace, id, rev) do
          {:ok, report} ->
            msg =
              case report.boot do
                :ok -> "Verified checksums and dry-booted cleanly on #{report.engine}."
                :skipped -> "Verified checksums (no bootable database payload in this revision)."
              end

            {:noreply,
             socket
             |> assign(:dry_boot_report, report)
             |> reload_workspace_data()
             |> load_dataset(id, rev)
             |> put_flash(:info, msg)}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:dry_boot_report, %{error: format_error(reason)})
             |> reload_workspace_data()
             |> load_dataset(id, rev)
             |> put_flash(:error, format_error(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("boot_temp_db", _params, socket) do
    case socket.assigns.selected_revision do
      %{ref: ref} ->
        case FrozenData.prepare_run(socket.assigns.workspace, ref,
               owner_kind: "manual",
               monitor_owner: false,
               ttl_seconds: 1_800
             ) do
          {:ok, %{run: run}} ->
            {:noreply,
             socket
             |> assign(:last_booted_run, run)
             |> reload_workspace_data()
             |> put_flash(
               :info,
               "Booted ephemeral #{run.engine} database (##{run.id}) for #{ref}."
             )}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, format_error(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # --- Helpers ------------------------------------------------------------

  defp check_write_access(event, _params, socket) do
    if event in @write_events do
      case Workspaces.get_workspace(socket.assigns.workspace.id) do
        %{} = fresh ->
          writable? = DocBridge.writable?(fresh)
          socket = assign(socket, workspace: fresh, writable?: writable?)

          if writable? do
            {:cont, socket}
          else
            {:halt,
             put_flash(
               socket,
               :error,
               "This workspace is read-only. Enable writes in workspace settings to modify Frozen Data."
             )}
          end

        nil ->
          {:halt, put_flash(socket, :error, "Workspace not found.")}
      end
    else
      {:cont, socket}
    end
  end

  defp reload_workspace_data(socket) do
    ws = Workspaces.get_workspace(socket.assigns.workspace.id) || socket.assigns.workspace
    settings = FrozenData.get_settings(ws.id)
    catalog = FrozenData.list_datasets(ws, search: socket.assigns.query)
    active_runs = FrozenData.list_active_runs(ws.id)
    last_run = socket.assigns.last_booted_run

    resolved_root =
      case FrozenData.resolve_root(ws, settings && settings.root_path) do
        {:ok, path} -> path
        _ -> FrozenData.default_root(ws.id)
      end

    assign(socket,
      workspace: ws,
      writable?: DocBridge.writable?(ws),
      settings: settings,
      resolved_root: resolved_root,
      datasets: catalog.items,
      diagnostics: catalog.diagnostics,
      capped?: catalog.capped?,
      active_runs: active_runs,
      last_booted_run: last_run && Enum.find(active_runs, &(&1.id == last_run.id))
    )
  end

  defp load_dataset(socket, dataset_id, requested_rev) do
    ws = socket.assigns.workspace

    with {:ok, dataset} <- FrozenData.get_dataset(ws, dataset_id),
         {:ok, dataset, selected} <- select_revision(ws, dataset, requested_rev) do
      previous = socket.assigns.selected_revision

      socket =
        if previous && previous.dir == selected.dir do
          socket
        else
          assign(socket, checksum_report: nil, dry_boot_report: nil, last_booted_run: nil)
        end

      socket =
        assign(socket,
          dataset: dataset,
          selected_revision: selected,
          page_title: "#{dataset.id} · Frozen Data · #{ws.name}",
          selected_doc_path: nil,
          selected_doc: nil,
          doc_error: nil
        )

      if socket.assigns.detail_tab == :docs do
        load_first_usage_doc(socket, selected)
      else
        socket
      end
    else
      {:error, _reason} ->
        socket
        |> assign(dataset: nil, selected_revision: nil)
        |> put_flash(:error, "The requested frozen dataset or revision is unavailable.")
        |> push_navigate(to: ~p"/workspaces/#{ws.id}/frozen-data")
    end
  end

  defp select_revision(_ws, dataset, nil), do: {:ok, dataset, hd(dataset.revisions)}

  defp select_revision(ws, dataset, revision) when is_binary(revision) do
    case Enum.find(dataset.revisions, &(&1.revision == revision)) do
      nil ->
        # A Journey can pin a revision older than the catalog's latest 50.
        with {:ok, pinned} <- FrozenData.get_revision(ws, dataset.id, revision) do
          {:ok, %{dataset | revisions: dataset.revisions ++ [pinned]}, pinned}
        end

      selected ->
        {:ok, dataset, selected}
    end
  end

  defp select_revision(_, _, _), do: {:error, :invalid_revision}

  defp load_first_usage_doc(socket, %{id: id, revision: rev, usage_docs: [first | _]}) do
    load_usage_doc(socket, id, rev, first["path"])
  end

  defp load_first_usage_doc(socket, _rev) do
    assign(socket, selected_doc_path: nil, selected_doc: nil, doc_error: nil)
  end

  defp load_usage_doc(socket, dataset_id, revision, rel_path) do
    case FrozenData.read_usage_doc(socket.assigns.workspace, dataset_id, revision, rel_path) do
      {:ok, doc} ->
        assign(socket, selected_doc_path: rel_path, selected_doc: doc, doc_error: nil)

      {:error, reason} ->
        assign(socket,
          selected_doc_path: rel_path,
          selected_doc: nil,
          doc_error: format_error(reason)
        )
    end
  end

  defp build_freeze_dataset_prompt(ws) do
    skill_hint =
      case Skills.detail(ws, :builtin, "frozen-data-create") do
        {:ok, _} -> "Follow the `/frozen-data-create` skill procedure."
        _ -> "Follow the Frozen Data creation workflow."
      end

    """
    Freeze a new reproducible dataset for workspace **#{ws.name}**.

    #{skill_hint}

    1. Inspect the repository schema/seed tooling and propose a deterministic dataset ID, parameters (including `service_date`), and source commit.
    2. Generate or export the seed payload (`sqlite` or `postgresql-sql`/`postgresql-dump`) plus `recipe/USAGE.md` and `evidence/validation.md`.
    3. Publish the immutable revision into this workspace's Frozen Data store (outside all Git repositories) and verify both its SHA-256 checksums and a dry-boot restore.
    """
    |> String.trim()
  end

  defp format_error(:read_only), do: "This workspace is read-only."

  defp format_error(:inside_repository),
    do: "Frozen Data storage must live outside all Git repositories in this workspace."

  defp format_error(:podman_unavailable),
    do: "Rootless Podman is not installed or unavailable on PATH for PostgreSQL datasets."

  defp format_error(:tampered),
    do: "Checksum mismatch detected! Payload was modified on disk and cannot be booted."

  defp format_error(:incomplete),
    do: "Dataset revision is incomplete — one or more declared payload files are missing."

  defp format_error(:not_found), do: "Requested dataset, revision, or file was not found."
  defp format_error(:forbidden), do: "Access denied for this file or path."
  defp format_error(:invalid_sqlite), do: "SQLite file failed readability validation."
  defp format_error(:invalid_ref), do: "Invalid frozen dataset reference."
  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: "Operation failed: #{inspect(reason)}"

  @impl true
  def render(assigns) do
    ~H"""
    <main id="frozen-data-page" class="flex min-h-screen flex-col bg-canvas text-ink">
      <Layouts.flash_group flash={@flash} />

      <header class="sticky top-0 z-20 shrink-0 border-b border-border bg-white/95 backdrop-blur-xs">
        <div class="mx-auto flex h-14 max-w-[1440px] items-center justify-between gap-4 px-6">
          <div class="flex min-w-0 items-center gap-2 text-[13px]">
            <.link
              navigate={~p"/workspaces/#{@workspace.id}"}
              class="truncate font-medium text-muted hover:text-ink"
            >
              {@workspace.name}
            </.link>
            <span class="text-border-strong" aria-hidden="true">/</span>
            <%= if @live_action == :show and not is_nil(@dataset) do %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/frozen-data"}
                class="font-medium text-muted hover:text-ink"
              >
                Frozen Data
              </.link>
              <span class="text-border-strong" aria-hidden="true">/</span>
              <span class="truncate font-mono text-[12.5px] font-semibold text-ink">
                {@dataset.id}
              </span>
              <span
                :if={@selected_revision}
                class="rounded-badge border border-border bg-canvas px-1.5 py-0.5 font-mono text-[10.5px] font-semibold text-ink-2"
              >
                @{@selected_revision.revision}
              </span>
            <% else %>
              <h1 class="font-display text-[17px] font-semibold tracking-[-0.015em] text-ink">
                Frozen Data
              </h1>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <%= if @live_action == :show and not is_nil(@selected_revision) do %>
              <button
                id="verify-checksums-btn"
                type="button"
                phx-click="verify_checksums"
                disabled={not @writable?}
                class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:opacity-50"
              >
                Verify checksums
              </button>
              <button
                id="dry-boot-verify-btn"
                type="button"
                phx-click="dry_boot_verify"
                disabled={not @writable?}
                class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface disabled:opacity-50"
              >
                Dry-boot verify
              </button>
              <button
                :if={@writable?}
                id="set-default-fixture-btn"
                type="button"
                phx-click="set_default"
                phx-value-ref={@selected_revision.ref}
                class="inline-flex h-8 items-center rounded-control border border-pine-border bg-pine-bg px-2.5 text-[12.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
              >
                Set as workspace default
              </button>
              <button
                :if={@writable?}
                id="boot-temp-db-btn"
                type="button"
                phx-click="boot_temp_db"
                class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Boot temporary DB
              </button>
            <% else %>
              <button
                :if={@writable?}
                id="open-root-modal-btn"
                type="button"
                phx-click="open_root_modal"
                class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
              >
                Link folder
              </button>
              <button
                :if={@writable?}
                id="freeze-new-dataset-btn"
                type="button"
                phx-click="freeze_new_dataset"
                class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Freeze new dataset
              </button>
            <% end %>
          </div>
        </div>
      </header>

      <div class="mx-auto flex w-full max-w-[1440px] flex-1 flex-col px-6 py-6">
        <%= if @live_action == :show and not is_nil(@dataset) and not is_nil(@selected_revision) do %>
          <FrozenComponents.detail_view
            workspace={@workspace}
            writable?={@writable?}
            dataset={@dataset}
            revision={@selected_revision}
            active_runs={@active_runs}
            settings={@settings}
            detail_tab={@detail_tab}
            selected_doc_path={@selected_doc_path}
            selected_doc={@selected_doc}
            doc_error={@doc_error}
            checksum_report={@checksum_report}
            dry_boot_report={@dry_boot_report}
            last_booted_run={@last_booted_run}
          />
        <% else %>
          <FrozenComponents.catalog_view
            workspace={@workspace}
            writable?={@writable?}
            datasets={@datasets}
            diagnostics={@diagnostics}
            capped?={@capped?}
            active_runs={@active_runs}
            settings={@settings}
            resolved_root={@resolved_root}
            query={@query}
          />
        <% end %>
      </div>

      <FrozenComponents.root_modal
        :if={@modal == :root_modal}
        root_input={@root_input}
        resolved_root={@resolved_root}
        custom_set?={
          @settings != nil and is_binary(@settings.root_path) and @settings.root_path != ""
        }
        error={@modal_error}
      />
    </main>
    """
  end
end
