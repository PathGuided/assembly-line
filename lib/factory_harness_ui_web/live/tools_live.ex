defmodule FactoryHarnessUiWeb.ToolsLive do
  @moduledoc """
  Secret-Safe User Tools Registry, Editorial Workbench, Secret Readiness, and
  Dry-Run Tester.

  Routes:
  - `/workspaces/:workspace_id/tools` — Starter templates, installed tools, and audit trail
  - `/workspaces/:workspace_id/tools/:slug` — Manifest editor (`tool.yaml`),
    write-only `LocalVault` secret binding, Dry-Run tester, and per-tool audit log
  """
  use FactoryHarnessUiWeb, :live_view

  on_mount FactoryHarnessUiWeb.WorkspaceSidebarHook

  alias FactoryHarnessUi.{UserTools, WorkspaceSecrets, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUi.UserTools.{Audit, Manifest, Runner, Templates}
  alias FactoryHarnessUiWeb.WorkspaceShell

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
          page_title: "User Tools · #{workspace.name}",
          notice: Phoenix.Flash.get(socket.assigns.flash, :info),
          error: Phoenix.Flash.get(socket.assigns.flash, :error),
          templates: Templates.list(),
          tools: [],
          audit_entries: [],
          # Detail workbench state
          tool: nil,
          yaml_draft: "",
          yaml_saved: "",
          yaml_errors: [],
          secret_name_input: "",
          secret_value_input: "",
          secret_error: nil,
          dry_run_args_json: "{}",
          dry_run_error: nil,
          dry_run_result: nil
        )
        |> reload_tools()

      {:ok, socket}
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :show ->
        {:noreply, load_tool_detail(socket, params["slug"] || "")}

      _index ->
        {:noreply,
         socket
         |> assign(
           tool: nil,
           dry_run_result: nil,
           dry_run_error: nil,
           page_title: "User Tools · #{socket.assigns.workspace.name}"
         )
         |> reload_tools()}
    end
  end

  @impl true
  def handle_info({:user_tools_updated, workspace_id, slug}, socket)
      when workspace_id == socket.assigns.workspace.id do
    socket = reload_tools(socket)

    socket =
      if socket.assigns.tool && socket.assigns.tool.slug == slug do
        case UserTools.get_tool(socket.assigns.workspace, slug) do
          {:ok, fresh} -> assign(socket, :tool, fresh)
          _ -> socket
        end
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # -- Catalog Actions ------------------------------------------------------

  @impl true
  def handle_event("install_template", %{"id" => template_id}, socket) do
    case UserTools.install_template(socket.assigns.workspace, template_id) do
      {:ok, tool} ->
        {:noreply,
         socket
         |> assign(notice: "Installed #{tool.manifest.name} (#{tool.slug}).", error: nil)
         |> reload_tools()
         |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/tools/#{tool.slug}")}

      {:error, :already_exists} ->
        {:noreply,
         socket
         |> assign(notice: "Tool '#{template_id}' is already installed.", error: nil)
         |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/tools/#{template_id}")}

      {:error, reason} ->
        {:noreply, assign(socket, :error, "Could not install template (#{inspect(reason)}).")}
    end
  end

  def handle_event("toggle_enabled", %{"slug" => slug, "enabled" => raw}, socket) do
    next = raw == "true"

    case UserTools.set_enabled(socket.assigns.workspace, slug, next) do
      {:ok, updated} ->
        socket =
          socket
          |> assign(
            notice: "#{updated.manifest.name} #{if next, do: "enabled", else: "disabled"}.",
            error: nil
          )
          |> reload_tools()

        socket =
          if socket.assigns.tool && socket.assigns.tool.slug == slug do
            assign(socket,
              tool: updated,
              yaml_draft: updated.raw_yaml,
              yaml_saved: updated.raw_yaml,
              yaml_saved_sha: updated.sha256,
              yaml_errors: []
            )
          else
            socket
          end

        {:noreply, socket}

      {:error, reason} ->
        {:noreply, assign(socket, :error, "Could not update tool (#{inspect(reason)}).")}
    end
  end

  # -- Detail Workbench Actions ---------------------------------------------

  def handle_event("update_yaml_draft", %{"yaml" => yaml}, socket) do
    slug = socket.assigns.tool && socket.assigns.tool.slug

    errors =
      case Manifest.parse(yaml, slug: slug) do
        {:ok, _} -> []
        {:error, errs} -> errs
      end

    {:noreply, assign(socket, yaml_draft: yaml, yaml_errors: errors)}
  end

  def handle_event("save_tool_yaml", %{"yaml" => yaml}, socket) do
    case socket.assigns.tool do
      %{slug: slug} ->
        sha = socket.assigns.yaml_saved_sha

        case UserTools.save_tool(socket.assigns.workspace, slug, yaml, expected_sha256: sha) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> assign(
               tool: updated,
               yaml_draft: updated.raw_yaml,
               yaml_saved: updated.raw_yaml,
               yaml_saved_sha: updated.sha256,
               yaml_errors: [],
               notice: "Saved #{slug}/tool.yaml.",
               error: nil
             )
             |> reload_tools()}

          {:error, errs} when is_list(errs) ->
            {:noreply, assign(socket, yaml_draft: yaml, yaml_errors: errs)}

          {:error, :stale} ->
            {:noreply, assign(socket, :error, "tool.yaml changed on disk. Reload before saving.")}

          {:error, reason} ->
            {:noreply, assign(socket, :error, "Could not save tool.yaml (#{inspect(reason)}).")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save_tool_secret", %{"name" => name, "secret_value" => value}, socket) do
    case socket.assigns.tool do
      %{slug: slug, manifest: manifest} ->
        scope =
          if manifest.tier == "exec" and manifest.secret_mode == "tool_env",
            do: WorkspaceSecrets.tool_env_scope(slug),
            else: "host_only"

        case WorkspaceSecrets.put(socket.assigns.workspace, name, value, scope: scope) do
          {:ok, meta} ->
            {:noreply,
             socket
             |> assign(
               secret_value_input: "",
               secret_error: nil,
               notice: "Stored #{meta.name} (#{meta.masked}) in LocalVault (#{meta.scope})."
             )
             |> reload_current_tool()}

          {:error, reason} ->
            {:noreply,
             assign(socket, :secret_error, "Could not save secret (#{inspect(reason)}).")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("update_dry_run_args", %{"args_json" => raw}, socket) do
    {:noreply, assign(socket, :dry_run_args_json, raw)}
  end

  def handle_event("run_dry_run", %{"args_json" => raw_json}, socket) do
    case socket.assigns.tool do
      %{slug: slug} ->
        case Jason.decode(raw_json) do
          {:ok, %{} = args} ->
            extra_opts = Application.get_env(:factory_harness_ui, :user_tool_dry_run_opts, [])

            case Runner.execute(
                   socket.assigns.workspace,
                   slug,
                   args,
                   Keyword.merge(
                     [dry_run: true, allow_write: false, caller: "dry_run"],
                     extra_opts
                   )
                 ) do
              {:ok, result} ->
                {:noreply,
                 socket
                 |> assign(
                   dry_run_args_json: raw_json,
                   dry_run_error: nil,
                   dry_run_result: result
                 )
                 |> reload_current_tool()}

              {:error, reason} ->
                {:noreply,
                 socket
                 |> assign(
                   dry_run_args_json: raw_json,
                   dry_run_result: nil,
                   dry_run_error: "Dry-run failed: #{inspect(reason)}"
                 )
                 |> reload_current_tool()}
            end

          _ ->
            {:noreply,
             assign(socket,
               dry_run_args_json: raw_json,
               dry_run_error: "Enter a valid JSON object for sample arguments."
             )}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("delete_tool", %{"slug" => slug}, socket) do
    case UserTools.delete_tool(socket.assigns.workspace, slug) do
      :ok ->
        {:noreply,
         socket
         |> assign(tool: nil, notice: "Deleted tool '#{slug}'.", error: nil)
         |> reload_tools()
         |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/tools")}

      {:error, reason} ->
        {:noreply, assign(socket, :error, "Could not delete tool (#{inspect(reason)}).")}
    end
  end

  def handle_event("dismiss_flash", _params, socket) do
    {:noreply, assign(socket, notice: nil, error: nil)}
  end

  # -- Helpers --------------------------------------------------------------

  defp reload_tools(socket) do
    ws = socket.assigns.workspace
    tools = UserTools.list_tools(ws)

    audit_opts =
      if socket.assigns[:tool],
        do: [tool_slug: socket.assigns.tool.slug, limit: 20],
        else: [limit: 20]

    assign(socket,
      tools: tools,
      audit_entries: Audit.list_recent(ws.id, audit_opts)
    )
  end

  defp reload_current_tool(socket) do
    case socket.assigns.tool do
      %{slug: slug} ->
        case UserTools.get_tool(socket.assigns.workspace, slug) do
          {:ok, fresh} -> socket |> assign(:tool, fresh) |> reload_tools()
          _ -> reload_tools(socket)
        end

      _ ->
        reload_tools(socket)
    end
  end

  defp load_tool_detail(socket, slug) do
    case UserTools.get_tool(socket.assigns.workspace, slug) do
      {:ok, tool} ->
        sample =
          case Templates.get(slug) do
            %{sample_args: args} -> Jason.encode!(args, pretty: true)
            _ -> "{}"
          end

        socket
        |> assign(
          tool: tool,
          page_title: "#{tool.manifest.name} · User Tools · #{socket.assigns.workspace.name}",
          yaml_draft: tool.raw_yaml,
          yaml_saved: tool.raw_yaml,
          yaml_saved_sha: tool.sha256,
          yaml_errors: [],
          secret_name_input: List.first(tool.manifest.secrets) || "",
          secret_value_input: "",
          secret_error: nil,
          dry_run_args_json: sample,
          dry_run_error: nil,
          dry_run_result: nil
        )
        |> reload_tools()

      {:error, _} ->
        socket
        |> assign(tool: nil, error: "User tool '#{slug}' not found.")
        |> push_patch(to: ~p"/workspaces/#{socket.assigns.workspace.id}/tools")
    end
  end

  # -- Render ---------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :dirty?,
        assigns.tool != nil and assigns.yaml_draft != assigns.yaml_saved
      )

    ~H"""
    <WorkspaceShell.workspace_shell
      id="tools-page"
      file_dirty={to_string(@dirty?)}
      workspaces={@workspaces}
      workspace={@workspace}
      active_nav={:tools}
      workspace_switch_suffix="/tools"
      workspace_sidebar={@workspace_sidebar}
      settings_path={~p"/models?workspace_id=#{@workspace.id}"}
      accounts_path={~p"/accounts?workspace_id=#{@workspace.id}"}
      provider_usage={@provider_usage}
    >
      <main class="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
        <header class="flex min-h-[52px] shrink-0 items-center justify-between gap-3 border-b border-border px-5 py-2">
          <div class="flex min-w-0 items-center gap-2.5">
            <%= if @tool do %>
              <.link
                id="tools-back-link"
                patch={~p"/workspaces/#{@workspace.id}/tools"}
                class="inline-flex h-7 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                ← User Tools
              </.link>
              <h1 class="truncate font-display text-[16px] font-bold text-ink">
                {@tool.manifest.name}
              </h1>
              <span class="rounded-pill border border-border bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted">
                user_tool__{@tool.slug}
              </span>
            <% else %>
              <h1 class="font-display text-[16px] font-bold text-ink">
                Secret-Safe User Tools
              </h1>
              <span class="rounded-pill bg-canvas px-2 py-0.5 font-mono text-[11px] text-muted">
                {length(@tools)}
              </span>
            <% end %>
          </div>

          <div :if={@tool && @writable?} class="flex shrink-0 items-center gap-2">
            <button
              id="tool-toggle-enabled-btn"
              type="button"
              phx-click="toggle_enabled"
              phx-value-slug={@tool.slug}
              phx-value-enabled={to_string(not @tool.manifest.enabled)}
              class={[
                "inline-flex h-7 cursor-pointer items-center rounded-control border px-2.5 text-[12px] font-semibold",
                @tool.manifest.enabled && "border-pine bg-pine-bg text-pine-fg",
                not @tool.manifest.enabled &&
                  "border-border-strong bg-white text-muted hover:text-ink"
              ]}
            >
              {if @tool.manifest.enabled, do: "Enabled", else: "Disabled"}
            </button>
            <button
              :if={@tool.scope == :workspace}
              id="tool-delete-btn"
              type="button"
              phx-click="delete_tool"
              phx-value-slug={@tool.slug}
              class="inline-flex h-7 cursor-pointer items-center rounded-control border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
            >
              Delete
            </button>
          </div>
        </header>

        <div
          :if={@notice}
          role="status"
          class="flex items-center justify-between border-b border-pine-border bg-pine-bg px-5 py-2 text-[12.5px] text-pine-fg"
        >
          <span>{@notice}</span>
          <button
            type="button"
            phx-click="dismiss_flash"
            class="cursor-pointer text-[11px] font-semibold"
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
            class="cursor-pointer text-[11px] font-semibold"
          >
            Dismiss
          </button>
        </div>

        <%= if @tool do %>
          <.tool_detail
            tool={@tool}
            writable?={@writable?}
            yaml_draft={@yaml_draft}
            yaml_errors={@yaml_errors}
            dirty?={@dirty?}
            secret_name_input={@secret_name_input}
            secret_value_input={@secret_value_input}
            secret_error={@secret_error}
            dry_run_args_json={@dry_run_args_json}
            dry_run_error={@dry_run_error}
            dry_run_result={@dry_run_result}
            audit_entries={@audit_entries}
          />
        <% else %>
          <.tool_catalog
            workspace={@workspace}
            templates={@templates}
            tools={@tools}
            audit_entries={@audit_entries}
            writable?={@writable?}
          />
        <% end %>
      </main>
    </WorkspaceShell.workspace_shell>
    """
  end

  defp tool_catalog(assigns) do
    ~H"""
    <div class="min-h-0 flex-1 overflow-y-auto px-6 py-5">
      <div class="mx-auto max-w-[1040px] space-y-6">
        <p class="text-[13px] text-muted">
          Register host-managed HTTP APIs and sandboxed local scripts exposed uniformly to HTTP models, Claude, Codex, Pi, and Antigravity. Secrets live encrypted in
          <code class="font-mono">LocalVault</code>
          and are injected strictly at the host boundary—agents never see raw API keys.
        </p>

        <!-- Starter Templates -->
        <section>
          <h2 class="mb-2.5 text-[12px] font-semibold uppercase tracking-wide text-muted">
            Starter Templates
          </h2>
          <div class="grid grid-cols-1 gap-3 md:grid-cols-3">
            <div
              :for={tpl <- @templates}
              id={"tool-template-#{tpl.id}"}
              class="flex flex-col justify-between rounded-[10px] border border-border bg-canvas/35 p-3.5"
            >
              <div>
                <div class="flex items-center justify-between gap-2">
                  <span class="font-display text-[14px] font-bold text-ink">{tpl.name}</span>
                  <span class="rounded-pill border border-border bg-white px-2 py-0.5 font-mono text-[10px] uppercase text-muted">
                    {tpl.manifest["tier"]}
                  </span>
                </div>
                <p class="mt-1 text-[12px] text-muted">{tpl.tagline}</p>
              </div>
              <button
                :if={@writable?}
                id={"install-template-#{tpl.id}"}
                type="button"
                phx-click="install_template"
                phx-value-id={tpl.id}
                class="mt-3 h-7 w-full cursor-pointer rounded-control border border-border-strong bg-white text-[12px] font-semibold text-ink hover:border-pine hover:text-pine-fg"
              >
                Install {tpl.slug}
              </button>
            </div>
          </div>
        </section>

        <!-- Installed Tools -->
        <section>
          <h2 class="mb-2.5 text-[12px] font-semibold uppercase tracking-wide text-muted">
            Installed Tools ({length(@tools)})
          </h2>
          <%= if @tools == [] do %>
            <div class="rounded-[10px] border border-dashed border-border-strong bg-canvas/40 px-6 py-8 text-center text-[13px] text-muted">
              No custom tools installed yet. Install a starter template above (such as EXA Web Search) to get started.
            </div>
          <% else %>
            <div class="divide-y divide-border rounded-[10px] border border-border bg-white">
              <div
                :for={t <- @tools}
                id={"installed-tool-#{t.slug}"}
                class="flex flex-wrap items-center justify-between gap-3 px-4 py-3"
              >
                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <.link
                      patch={~p"/workspaces/#{@workspace.id}/tools/#{t.slug}"}
                      class="font-display text-[14px] font-bold text-ink hover:text-pine-fg"
                    >
                      {t.manifest.name}
                    </.link>
                    <span class="font-mono text-[11px] text-muted">{t.slug}</span>
                    <span class="rounded-pill border border-border bg-canvas px-1.5 py-0.5 font-mono text-[10px] uppercase text-ink-2">
                      {t.manifest.tier}
                    </span>
                    <span class={[
                      "rounded-pill px-1.5 py-0.5 font-mono text-[10px] font-semibold",
                      t.manifest.side_effects == "read_only" && "bg-pine-bg text-pine-fg",
                      t.manifest.side_effects == "write" && "bg-amber-100 text-amber-800"
                    ]}>
                      {t.manifest.side_effects}
                    </span>
                    <span
                      :if={not t.secret_readiness.ready?}
                      class="rounded-pill bg-error-bg px-1.5 py-0.5 font-mono text-[10px] font-semibold text-error-fg"
                    >
                      Missing: {Enum.join(
                        t.secret_readiness.missing ++ t.secret_readiness.wrong_scope,
                        ", "
                      )}
                    </span>
                  </div>
                  <p class="mt-0.5 truncate text-[12px] text-muted">{t.manifest.description}</p>
                </div>
                <div class="flex items-center gap-2">
                  <.link
                    patch={~p"/workspaces/#{@workspace.id}/tools/#{t.slug}"}
                    class="inline-flex h-7 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas"
                  >
                    Configure & Test →
                  </.link>
                </div>
              </div>
            </div>
          <% end %>
        </section>

        <!-- Recent Audit Trail -->
        <section :if={@audit_entries != []}>
          <h2 class="mb-2 text-[12px] font-semibold uppercase tracking-wide text-muted">
            Recent Invocations (Audit Trail)
          </h2>
          <div class="overflow-x-auto rounded-[10px] border border-border">
            <table class="w-full text-left font-mono text-[11.5px]">
              <thead class="border-b border-border bg-canvas/60 text-muted">
                <tr>
                  <th class="px-3 py-2">Tool</th>
                  <th class="px-3 py-2">Caller</th>
                  <th class="px-3 py-2">Status</th>
                  <th class="px-3 py-2">Duration</th>
                  <th class="px-3 py-2">Bytes</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-border/70">
                <tr :for={a <- @audit_entries}>
                  <td class="px-3 py-1.5 font-semibold text-ink">{a.tool_slug}</td>
                  <td class="px-3 py-1.5 text-muted">{a.caller}</td>
                  <td class="px-3 py-1.5">
                    <span class={if a.status == "ok", do: "text-pine-fg", else: "text-error-fg"}>
                      {a.status}
                    </span>
                  </td>
                  <td class="px-3 py-1.5 text-muted">{a.duration_ms}ms</td>
                  <td class="px-3 py-1.5 text-muted">{a.response_bytes}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>
      </div>
    </div>
    """
  end

  defp tool_detail(assigns) do
    ~H"""
    <div class="grid min-h-0 flex-1 grid-cols-1 overflow-y-auto lg:grid-cols-12">
      <!-- Left: Manifest Editor -->
      <section class="flex flex-col border-b border-border p-5 lg:col-span-7 lg:border-r lg:border-b-0">
        <div class="flex items-center justify-between">
          <div>
            <h2 class="font-mono text-[13px] font-semibold text-ink">tool.yaml</h2>
            <p class="text-[11.5px] text-muted">
              Tier: <strong>{@tool.manifest.tier}</strong>
              · Side effects: <strong>{@tool.manifest.side_effects}</strong>
              · Domains:
              <code class="font-mono">{Enum.join(@tool.manifest.allowed_domains, ", ")}</code>
            </p>
          </div>
          <span
            :if={@dirty?}
            class="rounded-pill bg-amber-100 px-2 py-0.5 font-mono text-[10.5px] font-semibold text-amber-800"
          >
            Unsaved
          </span>
        </div>

        <ul
          :if={@yaml_errors != []}
          id="tool-yaml-errors"
          role="alert"
          class="mt-3 list-disc space-y-0.5 rounded-control border border-error-border bg-error-bg px-6 py-2 text-[12px] text-error-fg"
        >
          <li :for={err <- @yaml_errors}>{err}</li>
        </ul>

        <form
          id="tool-yaml-form"
          phx-change="update_yaml_draft"
          phx-submit="save_tool_yaml"
          class="mt-3 flex flex-1 flex-col gap-3"
        >
          <textarea
            id="tool-yaml-textarea"
            name="yaml"
            rows="18"
            class="min-h-[340px] flex-1 rounded-[8px] border border-border-strong p-3 font-mono text-[12.5px] leading-relaxed text-ink focus:border-pine focus:outline-none"
          ><%= @yaml_draft %></textarea>
          <div class="flex justify-end">
            <button
              :if={@writable?}
              type="submit"
              disabled={@yaml_errors != []}
              class="h-8 cursor-pointer rounded-control bg-pine px-4 text-[12.5px] font-semibold text-white hover:bg-pine-hover disabled:opacity-50"
            >
              Save tool.yaml
            </button>
          </div>
        </form>
      </section>

      <!-- Right: Secrets Readiness, Dry-Run Tester, and Audit Log -->
      <aside class="space-y-5 bg-canvas/30 p-5 lg:col-span-5">
        <!-- Secrets Readiness (Write-Only LocalVault) -->
        <section class="rounded-[10px] border border-border bg-white p-4">
          <h3 class="text-[12.5px] font-bold text-ink">Secrets Readiness (LocalVault)</h3>
          <p class="mt-0.5 text-[11.5px] text-muted">
            Secrets are AES-256-GCM encrypted in LocalVault and never readable back by agents or the UI.
          </p>

          <div :if={@tool.manifest.secrets == []} class="mt-2.5 text-[12px] text-pine-fg">
            No secrets required for this tool.
          </div>

          <ul :if={@tool.manifest.secrets != []} class="mt-2.5 space-y-1.5">
            <li
              :for={sec_name <- @tool.manifest.secrets}
              class="flex items-center justify-between rounded border border-border/80 bg-canvas/40 px-2.5 py-1.5 font-mono text-[11.5px]"
            >
              <span class="font-semibold text-ink">{sec_name}</span>
              <%= cond do %>
                <% sec_name in @tool.secret_readiness.present -> %>
                  <span class="rounded-pill bg-pine-bg px-2 py-0.5 text-[10.5px] font-semibold text-pine-fg">
                    Ready
                  </span>
                <% sec_name in @tool.secret_readiness.wrong_scope -> %>
                  <span class="rounded-pill bg-amber-100 px-2 py-0.5 text-[10.5px] font-semibold text-amber-800">
                    Needs tool_env:{@tool.slug}
                  </span>
                <% true -> %>
                  <span class="rounded-pill bg-error-bg px-2 py-0.5 text-[10.5px] font-semibold text-error-fg">
                    Missing
                  </span>
              <% end %>
            </li>
          </ul>

          <form
            :if={@writable? and @tool.manifest.secrets != []}
            id="tool-secret-form"
            phx-submit="save_tool_secret"
            class="mt-3 space-y-2 border-t border-border pt-3"
          >
            <select
              name="name"
              class="h-8 w-full rounded-control border border-border-strong bg-white px-2 font-mono text-[12px] text-ink"
            >
              <option
                :for={sec_name <- @tool.manifest.secrets}
                value={sec_name}
                selected={@secret_name_input == sec_name}
              >
                {sec_name}
              </option>
            </select>
            <input
              id="tool-secret-value-input"
              type="password"
              name="secret_value"
              value={@secret_value_input}
              placeholder="Paste secret key (write-only)…"
              required
              class="h-8 w-full rounded-control border border-border-strong px-2.5 font-mono text-[12px] text-ink"
            />
            <p :if={@secret_error} role="alert" class="text-[11.5px] text-error-fg">
              {@secret_error}
            </p>
            <button
              type="submit"
              class="h-8 w-full cursor-pointer rounded-control bg-pine text-[12px] font-semibold text-white hover:bg-pine-hover"
            >
              Save secret in LocalVault
            </button>
          </form>
        </section>

        <!-- Dry-Run Tester -->
        <section class="rounded-[10px] border border-border bg-white p-4">
          <h3 class="text-[12.5px] font-bold text-ink">Dry-Run Tester</h3>
          <p class="mt-0.5 text-[11.5px] text-muted">
            Invoke with sample JSON arguments and inspect redacted output before exposing to agents.
          </p>
          <form
            id="tool-dry-run-form"
            phx-change="update_dry_run_args"
            phx-submit="run_dry_run"
            class="mt-2.5 space-y-2"
          >
            <textarea
              id="tool-dry-run-args"
              name="args_json"
              rows="4"
              class="w-full rounded-control border border-border-strong p-2 font-mono text-[12px] text-ink"
            ><%= @dry_run_args_json %></textarea>
            <button
              id="tool-dry-run-btn"
              type="submit"
              phx-disable-with="Running…"
              class="h-8 w-full cursor-pointer rounded-control border border-border-strong bg-canvas text-[12px] font-semibold text-ink hover:border-pine hover:text-pine-fg"
            >
              Run Dry-Run
            </button>
          </form>

          <p
            :if={@dry_run_error}
            id="tool-dry-run-error"
            role="alert"
            class="mt-2 text-[12px] text-error-fg"
          >
            {@dry_run_error}
          </p>

          <div
            :if={@dry_run_result}
            id="tool-dry-run-result"
            class="mt-3 rounded border border-pine-border bg-pine-bg/40 p-2.5 font-mono text-[11.5px]"
          >
            <div class="mb-1 flex items-center justify-between text-pine-fg">
              <span>Status: {@dry_run_result.status} · {@dry_run_result.duration_ms}ms</span>
              <span>{@dry_run_result.response_bytes} B</span>
            </div>
            <pre class="max-h-[200px] overflow-auto whitespace-pre-wrap text-[11px] text-ink">{Jason.encode!(@dry_run_result.data, pretty: true)}</pre>
          </div>
        </section>
      </aside>
    </div>
    """
  end
end
