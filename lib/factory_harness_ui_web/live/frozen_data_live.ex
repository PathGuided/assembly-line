defmodule FactoryHarnessUiWeb.FrozenDataLive do
  @moduledoc """
  Workspace Frozen Data Catalog & Editorial Integrity Workbench LiveView.

  Routes:
  - `/workspaces/:workspace_id/frozen-data` — Prompt-to-Freeze hero (launches a
    tailored `/frozen-data-create` Research thread), active ephemeral DB leases,
    store root & default fixture strip, and high-density hairline dataset table
    with 1-click ephemeral DB boot.
  - `/workspaces/:workspace_id/frozen-data/:dataset_id` — Centered Editorial
    Integrity Workbench (`Usage & Accounts` | `Lineage & Params` | `Files &
    SHA-256` | `Revisions`) paired with a toggleable right-hand Integrity &
    Ephemeral Boot drawer.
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
    boot_catalog_db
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
          workspaces: Workspaces.list_workspaces(),
          writable?: DocBridge.writable?(workspace),
          page_title: "Frozen Data · #{workspace.name}",
          # Catalog & Prompt-to-Freeze Hero state
          freeze_brief: "",
          query: "",
          datasets: [],
          total_dataset_count: 0,
          diagnostics: [],
          capped?: false,
          active_runs: [],
          settings: nil,
          resolved_root: nil,
          # Editorial Integrity Workbench state
          dataset: nil,
          selected_revision: nil,
          detail_tab: :docs,
          drawer_open?: true,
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
         |> reset_revision_state()
         |> assign(
           dataset: nil,
           selected_revision: nil,
           selected_doc_path: nil,
           selected_doc: nil,
           doc_error: nil,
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

  # --- Inline Notice Dismissal --------------------------------------------

  @impl true
  def handle_event("dismiss_notice", _params, socket) do
    {:noreply, clear_flash(socket)}
  end

  # --- Catalog Events -----------------------------------------------------

  def handle_event("freeze_brief_change", %{"brief" => brief}, socket) when is_binary(brief) do
    {:noreply, assign(socket, :freeze_brief, brief)}
  end

  def handle_event("freeze_brief_change", _params, socket), do: {:noreply, socket}

  def handle_event("pick_freeze_starter", %{"brief" => brief}, socket) when is_binary(brief) do
    {:noreply, assign(socket, :freeze_brief, brief)}
  end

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
         |> set_notice("Frozen Data folder updated.")}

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
         |> set_notice("Reset Frozen Data folder to the workspace default.")}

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
         |> set_notice("Workspace default fixture set to #{ref}.")}

      {:error, reason} ->
        {:noreply, set_error(socket, format_error(reason))}
    end
  end

  def handle_event("clear_default", _params, socket) do
    case FrozenData.set_default_dataset(socket.assigns.workspace, nil) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> reload_workspace_data()
         |> set_notice("Cleared workspace default fixture.")}

      {:error, reason} ->
        {:noreply, set_error(socket, format_error(reason))}
    end
  end

  def handle_event("boot_catalog_db", %{"ref" => ref}, socket) when is_binary(ref) do
    case FrozenData.prepare_run(socket.assigns.workspace, ref,
           owner_kind: "manual",
           monitor_owner: false,
           ttl_seconds: 1_800
         ) do
      {:ok, %{run: run}} ->
        {:noreply,
         socket
         |> reload_workspace_data()
         |> set_notice("Booted ephemeral #{run.engine} database (##{run.id}) for #{ref}.")}

      {:error, reason} ->
        {:noreply, boot_error(socket, reason)}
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
           |> set_notice("Stopped and cleaned up ephemeral database ##{run_id}.")}

        {:error, :cleanup_pending} ->
          {:noreply,
           socket
           |> reload_workspace_data()
           |> set_notice("Cancellation requested for ephemeral database ##{run_id}.")}

        {:error, reason} ->
          {:noreply,
           socket
           |> reload_workspace_data()
           |> set_error(format_error(reason))}
      end
    else
      _ ->
        {:noreply, set_error(socket, "Active ephemeral run not found in this workspace.")}
    end
  end

  def handle_event("freeze_new_dataset", params, socket) when is_map(params) do
    ws = socket.assigns.workspace
    repo = List.first(ws.repo_paths || [])

    brief =
      params
      |> Map.get("brief", Map.get(socket.assigns, :freeze_brief, ""))
      |> to_string()
      |> String.trim()

    prompt = build_freeze_dataset_prompt(ws, brief)

    thread_title =
      if brief == "" do
        "Freeze new dataset"
      else
        "Freeze dataset: #{brief |> String.slice(0, 48) |> String.trim()}"
      end

    attrs = %{
      title: thread_title,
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
           set_error(
             socket,
             "Research did not start. Check your planner settings and retry in the new thread."
           )}
      end
    else
      {:error, reason} ->
        {:noreply, set_error(socket, "Could not start Research thread: #{inspect(reason)}")}
    end
  end

  # --- Detail Events ------------------------------------------------------

  def handle_event("toggle_drawer", _params, socket) do
    {:noreply, assign(socket, drawer_open?: not socket.assigns.drawer_open?)}
  end

  def handle_event("select_tab", %{"tab" => tab}, socket) do
    parsed =
      case tab do
        "lineage" -> :lineage
        "revisions" -> :revisions
        "files" -> :files
        "docs" -> :docs
        _ -> :docs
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
            msg =
              case report.status do
                :verified -> "All #{length(report.files)} files match their SHA-256 digests."
                :tampered -> "Checksum mismatch detected! Do not boot this revision."
                :incomplete -> "One or more declared payload files are missing."
              end

            socket =
              socket
              |> assign(:checksum_report, report)
              |> reload_workspace_data()
              |> load_dataset(id, rev)

            socket =
              if report.status == :verified,
                do: set_notice(socket, msg),
                else: set_error(socket, msg)

            {:noreply, socket}

          {:error, reason} ->
            {:noreply, set_error(socket, format_error(reason))}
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
             |> assign(:drawer_open?, true)
             |> reload_workspace_data()
             |> load_dataset(id, rev)
             |> set_notice(msg)}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:dry_boot_report, %{error: format_error(reason)})
             |> assign(:drawer_open?, true)
             |> reload_workspace_data()
             |> load_dataset(id, rev)
             |> set_error(format_error(reason))}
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
             |> assign(:drawer_open?, true)
             |> reload_workspace_data()
             |> set_notice("Booted ephemeral #{run.engine} database (##{run.id}) for #{ref}.")}

          {:error, reason} ->
            {:noreply, boot_error(socket, reason)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # --- Helpers ------------------------------------------------------------

  defp boot_error(socket, reason) when reason in [:tampered, :incomplete] do
    # Verification writes a receipt before a lease exists to broadcast an update.
    socket = reload_workspace_data(socket)

    socket =
      case socket.assigns.selected_revision do
        nil ->
          socket

        %{id: id, revision: rev} ->
          socket
          |> assign(checksum_report: nil, dry_boot_report: nil)
          |> load_dataset(id, rev)
      end

    set_error(socket, format_error(reason))
  end

  defp boot_error(socket, reason), do: set_error(socket, format_error(reason))

  defp set_notice(socket, msg), do: socket |> clear_flash() |> put_flash(:info, msg)
  defp set_error(socket, msg), do: socket |> clear_flash() |> put_flash(:error, msg)

  defp reset_revision_state(socket) do
    # Keep incoming redirect messages on initial navigation.
    socket = if socket.assigns[:selected_revision], do: clear_flash(socket), else: socket
    assign(socket, checksum_report: nil, dry_boot_report: nil, last_booted_run: nil)
  end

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
             set_error(
               socket,
               "This workspace is read-only. Enable writes in workspace settings to modify Frozen Data."
             )}
          end

        nil ->
          {:halt, set_error(socket, "Workspace not found.")}
      end
    else
      {:cont, socket}
    end
  end

  defp reload_workspace_data(socket) do
    ws = Workspaces.get_workspace(socket.assigns.workspace.id) || socket.assigns.workspace
    settings = FrozenData.get_settings(ws.id)
    catalog = FrozenData.list_datasets(ws, search: socket.assigns.query)

    total_count =
      if socket.assigns.query == "" do
        length(catalog.items)
      else
        length(FrozenData.list_datasets(ws).items)
      end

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
      total_dataset_count: total_count,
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
      previous = Map.get(socket.assigns, :selected_revision)
      same_dir? = previous != nil and previous.dir == selected.dir

      socket = if same_dir?, do: socket, else: reset_revision_state(socket)

      default_tab =
        cond do
          same_dir? ->
            Map.get(socket.assigns, :detail_tab, :docs)

          selected.usage_docs != [] ->
            :docs

          true ->
            :lineage
        end

      socket =
        assign(socket,
          dataset: dataset,
          selected_revision: selected,
          detail_tab: default_tab,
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
        |> set_error("The requested frozen dataset or revision is unavailable.")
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

  defp load_first_usage_doc(socket, %{id: id, revision: rev, usage_docs: [first | _] = docs}) do
    doc = Enum.find(docs, first, &(&1["path"] == "recipe/USAGE.md"))
    load_usage_doc(socket, id, rev, doc["path"])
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

  defp build_freeze_dataset_prompt(ws, brief) do
    skill_hint =
      case Skills.detail(ws, :builtin, "frozen-data-create") do
        {:ok, _} -> "Follow the `/frozen-data-create` skill procedure."
        _ -> "Follow the Frozen Data creation workflow."
      end

    brief_section =
      if brief == "" do
        ""
      else
        "\n\nRequested dataset brief:\n#{brief}"
      end

    """
    Freeze a new reproducible dataset for workspace **#{ws.name}**.

    #{skill_hint}#{brief_section}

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

  defp workspace_initials(name) when is_binary(name) do
    name
    |> String.split(~r/[\s_-]+/, trim: true)
    |> Enum.take(2)
    |> Enum.map_join("", &String.first/1)
    |> String.upcase()
    |> case do
      "" -> "WS"
      abbr -> abbr
    end
  end

  defp workspace_initials(_), do: "WS"

  @impl true
  def render(assigns) do
    detail? =
      assigns.live_action == :show and not is_nil(assigns.dataset) and
        not is_nil(assigns.selected_revision)

    default_ref = assigns.settings && assigns.settings.default_dataset_ref
    is_default? = detail? and default_ref == assigns.selected_revision.ref

    assigns =
      assigns
      |> assign(:detail?, detail?)
      |> assign(:is_default?, is_default?)
      |> assign(:notice, Phoenix.Flash.get(assigns.flash, :info))
      |> assign(:error, Phoenix.Flash.get(assigns.flash, :error))

    ~H"""
    <div
      id="frozen-data-page"
      class="flex h-screen w-screen overflow-hidden bg-white text-ink antialiased"
    >
      <!-- 52px Workspace Rail -->
      <nav
        aria-label="Workspaces"
        class="flex w-[52px] shrink-0 flex-col items-center justify-between border-r border-border bg-surface py-3"
      >
        <div class="flex min-h-0 w-full flex-col items-center gap-2 overflow-y-auto pb-2">
          <.link
            navigate={~p"/"}
            title="Home"
            class="mb-1 flex h-8 w-8 shrink-0 items-center justify-center rounded-[9px]"
          >
            <.pal_brand_mark />
          </.link>
          <div :for={ws <- @workspaces} class="relative flex shrink-0 items-center justify-center">
            <span
              :if={ws.id == @workspace.id}
              class="absolute -left-[10px] h-4 w-[3px] rounded-r-full bg-pine"
              aria-hidden="true"
            ></span>
            <.link
              navigate={~p"/workspaces/#{ws.id}/frozen-data"}
              title={ws.name}
              class={[
                "flex h-8 w-8 items-center justify-center rounded-[8px] border text-[11.5px] font-semibold transition-colors",
                ws.id == @workspace.id && "border-pine-border bg-white text-pine-fg",
                ws.id != @workspace.id &&
                  "border-border bg-canvas text-ink-2 hover:bg-white hover:text-ink"
              ]}
            >
              {workspace_initials(ws.name)}
            </.link>
          </div>
        </div>
        <div class="flex shrink-0 flex-col items-center gap-1.5">
          <.link
            navigate={~p"/models"}
            title="Models"
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white text-muted hover:bg-canvas hover:text-ink"
          >
            <.sliders_icon />
          </.link>
          <.link
            navigate={~p"/accounts"}
            title="Accounts & credentials"
            class="flex h-8 w-8 items-center justify-center rounded-[8px] border border-border bg-white text-muted hover:bg-canvas hover:text-ink"
          >
            <.key_icon />
          </.link>
        </div>
      </nav>

      <!-- 224px Workspace Sidebar -->
      <aside
        aria-label="Workspace navigation"
        class="hidden w-[224px] shrink-0 flex-col border-r border-border bg-canvas md:flex"
      >
        <div class="flex h-[52px] shrink-0 items-center justify-between gap-2 border-b border-border px-3.5">
          <.link
            navigate={~p"/workspaces/#{@workspace.id}"}
            class="truncate text-[15px] font-semibold tracking-[-0.02em] text-ink hover:text-pine-fg"
          >
            {@workspace.name}
          </.link>
          <span class="shrink-0 rounded-pill bg-white px-2 py-0.5 font-mono text-[10px] text-muted ring-1 ring-border">
            {length(@workspace.repo_paths)} {if length(@workspace.repo_paths) == 1,
              do: "repo",
              else: "repos"}
          </span>
        </div>

        <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-2 py-2.5 text-[13px]">
          <div class="space-y-0.5">
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/general"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              <span class="mr-1.5 font-mono text-muted">#</span>general
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/epics"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Epics
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/journeys"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Journeys
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/design-systems"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Design Systems
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/skills"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Skills
            </.link>
            <.link
              patch={~p"/workspaces/#{@workspace.id}/frozen-data"}
              class="flex h-8 items-center justify-between rounded-control border border-pine-border bg-pine-bg px-2.5 font-semibold text-pine-fg"
            >
              <span>Frozen Data</span>
              <span class="font-mono text-[10.5px]">{@total_dataset_count}</span>
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/qa"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              QA Suites
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/environment"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Environment
            </.link>
          </div>
        </div>
      </aside>

      <!-- Main Column -->
      <main class="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
        <header class="flex h-[52px] shrink-0 items-center justify-between gap-3 border-b border-border px-6">
          <div class="flex min-w-0 items-center gap-2.5">
            <%= if @detail? do %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/frozen-data"}
                class="inline-flex h-7 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                ← Frozen Data
              </.link>
              <h1 class="truncate font-mono text-[16px] font-semibold tracking-[-0.02em] text-ink">
                {@dataset.id}
              </h1>
              <span class="shrink-0 whitespace-nowrap rounded-pill border border-border bg-canvas px-2 py-0.5 font-mono text-[10.5px] font-semibold text-ink-2">
                @{@selected_revision.revision}
              </span>
              <span
                :if={@is_default?}
                id="revision-default-badge"
                class="shrink-0 whitespace-nowrap rounded-pill border border-pine-border bg-pine-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-pine-fg"
              >
                Workspace default
              </span>
            <% else %>
              <h1 class="truncate text-[17px] font-semibold tracking-[-0.02em] text-ink">
                Frozen Data
              </h1>
              <span class="hidden shrink-0 whitespace-nowrap rounded-pill bg-canvas px-2.5 py-0.5 font-mono text-[10.5px] text-muted ring-1 ring-border sm:inline">
                {@total_dataset_count} {if @total_dataset_count == 1, do: "dataset", else: "datasets"}
                <span :if={@active_runs != []}>
                  · {length(@active_runs)} live {if length(@active_runs) == 1,
                    do: "lease",
                    else: "leases"}
                </span>
              </span>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <%= if @detail? do %>
              <form
                id="frozen-revision-form"
                phx-change="select_revision"
                class="flex items-center gap-1.5"
              >
                <label for="revision-select" class="sr-only">Select revision</label>
                <select
                  id="revision-select"
                  name="revision"
                  class="h-7 rounded-control border border-border-strong bg-white px-2 font-mono text-[11.5px] text-ink focus:border-pine focus:outline-none"
                >
                  <option
                    :for={rev <- @dataset.revisions}
                    value={rev.revision}
                    selected={rev.revision == @selected_revision.revision}
                  >
                    @{rev.revision} ({rev.verification_status})
                  </option>
                </select>
              </form>
              <button
                id="toggle-drawer-btn"
                type="button"
                phx-click="toggle_drawer"
                aria-pressed={to_string(@drawer_open?)}
                class={[
                  "inline-flex h-7 cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                  @drawer_open? && "border-pine-border bg-pine-bg text-pine-fg",
                  not @drawer_open? &&
                    "border-border-strong bg-white text-ink-2 hover:bg-canvas hover:text-ink"
                ]}
              >
                Integrity &amp; Boot
              </button>
            <% else %>
              <button
                :if={@writable?}
                id="open-root-modal-btn"
                type="button"
                phx-click="open_root_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                Link folder
              </button>
            <% end %>
          </div>
        </header>

        <!-- Inline Square-Rail Notices (Zero Floating Toasts) -->
        <div
          :if={@error}
          id="frozen-inline-error"
          role="alert"
          class="flex shrink-0 items-center justify-between gap-2 border-b border-border border-l-[3px] border-l-error bg-error-bg/75 px-6 py-2 text-[12.5px] font-medium text-error-fg"
        >
          <span>{@error}</span>
          <button
            type="button"
            phx-click="dismiss_notice"
            class="shrink-0 cursor-pointer text-[11.5px] font-semibold underline"
          >
            Dismiss
          </button>
        </div>
        <div
          :if={@notice && !@error}
          id="frozen-inline-notice"
          role="status"
          class="flex shrink-0 items-center justify-between gap-2 border-b border-border border-l-[3px] border-l-pine bg-pine-bg/60 px-6 py-2 text-[12.5px] font-medium text-pine-fg"
        >
          <span>{@notice}</span>
          <button
            type="button"
            phx-click="dismiss_notice"
            class="shrink-0 cursor-pointer text-[11.5px] font-semibold underline"
          >
            Dismiss
          </button>
        </div>

        <!-- Body -->
        <%= if @detail? do %>
          <div class="flex min-h-0 flex-1 overflow-hidden">
            <FrozenComponents.detail_view
              workspace={@workspace}
              writable?={@writable?}
              modal_open?={not is_nil(@modal)}
              drawer_open?={@drawer_open?}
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
          </div>
        <% else %>
          <div class="min-h-0 flex-1 overflow-y-auto px-6 py-6">
            <div class="mx-auto max-w-[1060px]">
              <FrozenComponents.catalog_view
                workspace={@workspace}
                writable?={@writable?}
                modal_open?={not is_nil(@modal)}
                freeze_brief={@freeze_brief}
                datasets={@datasets}
                diagnostics={@diagnostics}
                capped?={@capped?}
                active_runs={@active_runs}
                settings={@settings}
                resolved_root={@resolved_root}
                query={@query}
              />
            </div>
          </div>
        <% end %>

        <FrozenComponents.root_modal
          :if={@modal == :root_modal}
          root_input={@root_input}
          resolved_root={@resolved_root}
          custom_set?={not is_nil(@settings && @settings.root_path)}
          error={@modal_error}
        />
      </main>
    </div>
    """
  end

  defp pal_brand_mark(assigns) do
    ~H"""
    <svg class="h-8 w-8 shrink-0 rounded-[9px]" viewBox="0 0 128 128" fill="none" aria-hidden="true">
      <rect width="128" height="128" rx="28" fill="#196456" />
      <g
        fill="none"
        stroke="#F4F1EA"
        stroke-width="9.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <path d="M28 62 V26 H43 C55 26 55 46 43 46 H28" />
        <path d="M74 62 L84 31 C86 25 90 25 92 31 L102 62" />
        <path d="M78 50 H98" />
        <path d="M28 76 V91 C28 100 35 104 47 104 H88 C96 104 100 99 102 92" />
      </g>
    </svg>
    """
  end

  defp sliders_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.55"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11" />
      <circle cx="5.5" cy="4.5" r="1.4" fill="white" />
      <circle cx="10.5" cy="8" r="1.4" fill="white" />
      <circle cx="6.5" cy="11.5" r="1.4" fill="white" />
    </svg>
    """
  end

  defp key_icon(assigns) do
    ~H"""
    <svg
      class="h-3.5 w-3.5 shrink-0"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.55"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <circle cx="5.5" cy="8" r="2.7" />
      <path d="M8.2 8h5.3M11.5 8v2.2M13.5 8v1.5" />
    </svg>
    """
  end
end
