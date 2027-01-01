defmodule FactoryHarnessUiWeb.SkillsLive do
  @moduledoc """
  PAL-native Skills Browser & Editorial Prompt Workbench LiveView.

  Routes:
  - `/workspaces/:workspace_id/skills` — Two-mode Prompt Hero (`Create new skill` |
    `Remix existing skill`) above a high-density hairline Skills Table.
  - `/workspaces/:workspace_id/skills/:scope/:slug` — Editorial Docs Workbench
    (`Readable Guide` | `Edit SKILL.md` | `Diff` | `Dry-Run Test`), sticky bottom
    AI refine/remix bar, and toggleable right-hand `AI Diff & Bundle Files` drawer.
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{Skills, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.SkillsLive.Components, as: SkillComponents

  @write_events ~w(create_skill submit_prompt_hero fork_builtin save_file create_support_file
                   upload_support_file delete_support_file confirm_promote confirm_delete_skill)

  @slug_stop_words MapSet.new(~w(
    a an the for to of in on at by with from into and or but that this these those
    create build make write add draft new skill workflow command please help me my our your
    should will can could would want need about when before after
  ))

  @impl true
  def mount(%{"workspace_id" => raw_id}, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw_id),
         %{} = workspace <- Workspaces.get_workspace(id) do
      limits = Skills.limits()

      socket =
        socket
        |> assign(
          workspace: workspace,
          workspaces: Workspaces.list_workspaces(),
          writable?: DocBridge.writable?(workspace),
          page_title: "Skills · #{workspace.name}",
          notice: Phoenix.Flash.get(socket.assigns.flash, :info),
          error: Phoenix.Flash.get(socket.assigns.flash, :error),
          repo_options: unique_repo_names(workspace),
          # Catalog & Two-Mode Prompt Hero state
          hero_mode: :create,
          hero_base: "",
          hero_prompt: "",
          hero_error: nil,
          scope_filter: "all",
          query: "",
          all_skills: [],
          visible_skills: [],
          counts: %{all: 0, workspace: 0, repos: 0, builtin: 0},
          modal: nil,
          modal_error: nil,
          new_form: default_new_form(),
          promote_repo: List.first(unique_repo_names(workspace)) || "",
          promote_overwrite: false,
          # Editorial Docs Workbench state
          skill: nil,
          selected_file: "SKILL.md",
          file_content: "",
          file_saved_content: "",
          file_sha256: nil,
          file_text?: true,
          editor_tab: :preview,
          drawer_open?: true,
          live_problems: [],
          live_document: nil,
          live_secret_readiness: nil,
          secret_input: "",
          secret_error: nil,
          support_dir: "templates",
          support_name: "",
          support_error: nil,
          # AI Authoring & Read-Only Dry-Run state
          ai_prompt: "",
          ai_error: nil,
          ai_candidate: nil,
          pending_ai_candidate: nil,
          dry_run_prompt: "",
          dry_run_repo: "",
          dry_run_error: nil,
          dry_run_result: nil
        )
        |> attach_hook(:studio_actions, :handle_event, &check_studio_action/3)
        |> allow_upload(:support_file,
          accept: :any,
          max_entries: 1,
          max_file_size: limits.max_file_bytes
        )
        |> reload_catalog()

      {:ok, socket}
    else
      _ -> raise Ecto.NoResultsError, queryable: FactoryHarnessUi.Workspaces.Workspace
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :show ->
        {:noreply, load_studio(socket, params["scope"], params["slug"])}

      _index ->
        scope_filter =
          case params["scope"] do
            s when s in ~w(all workspace repos builtin) -> s
            _ -> socket.assigns.scope_filter
          end

        {:noreply,
         socket
         |> assign(
           skill: nil,
           modal: nil,
           modal_error: nil,
           scope_filter: scope_filter,
           page_title: "Skills · #{socket.assigns.workspace.name}"
         )
         |> reload_catalog()}
    end
  end

  defp check_studio_action(event, params, %{assigns: a} = socket) do
    replaces_draft? =
      event in ~w(select_file create_support_file open_promote_modal confirm_promote) or
        (event == "delete_support_file" and params["rel"] == a.selected_file)

    cond do
      replaces_draft? and a.file_content != a.file_saved_content ->
        {:halt, set_error(socket, "Save or revert your changes to #{a.selected_file} first.")}

      event in @write_events ->
        check_workspace_access(socket)

      true ->
        {:cont, socket}
    end
  end

  # A linked workspace's role and local repo bindings can change while the editor is open.
  defp check_workspace_access(socket) do
    mounted = socket.assigns.workspace

    with %{} = current <- Workspaces.get_workspace(mounted.id),
         true <- DocBridge.writable?(current),
         true <- current.repo_paths == mounted.repo_paths,
         true <- current.sync_mode == mounted.sync_mode,
         true <- current.cloud_workspace_id == mounted.cloud_workspace_id,
         true <- current.cloud_user_id == mounted.cloud_user_id do
      {:cont, assign(socket, :workspace, current)}
    else
      _ ->
        {:halt,
         set_error(
           socket,
           "Workspace access or repositories changed. Copy any edits before refreshing the page."
         )}
    end
  end

  # --- Inline Notice Dismissal --------------------------------------------

  @impl true
  def handle_event("dismiss_notice", _params, socket) do
    {:noreply, assign(socket, notice: nil, error: nil)}
  end

  # --- Catalog Prompt Hero Events -----------------------------------------

  def handle_event("set_hero_mode", %{"mode" => raw_mode}, socket) do
    mode = if raw_mode == "remix", do: :remix, else: :create

    base =
      if mode == :remix and socket.assigns.hero_base == "" do
        default_remix_base(socket.assigns.all_skills)
      else
        socket.assigns.hero_base
      end

    {:noreply, assign(socket, hero_mode: mode, hero_base: base, hero_error: nil)}
  end

  def handle_event("hero_form_change", params, socket) do
    {:noreply,
     assign(socket,
       hero_prompt: Map.get(params, "prompt", socket.assigns.hero_prompt),
       hero_base: Map.get(params, "base", socket.assigns.hero_base),
       hero_error: nil
     )}
  end

  def handle_event("pick_starter_prompt", %{"prompt" => prompt}, socket)
      when is_binary(prompt) do
    {:noreply, assign(socket, hero_prompt: prompt, hero_error: nil)}
  end

  def handle_event(
        "start_remix",
        %{"scope" => scope_key, "slug" => slug},
        socket
      )
      when is_binary(scope_key) and is_binary(slug) do
    {:noreply,
     assign(socket,
       hero_mode: :remix,
       hero_base: encode_base_ref(scope_key, slug),
       hero_error: nil
     )}
  end

  def handle_event("submit_prompt_hero", params, socket) when is_map(params) do
    prompt =
      params |> Map.get("prompt", socket.assigns.hero_prompt) |> to_string() |> String.trim()

    base = params |> Map.get("base", socket.assigns.hero_base) |> to_string() |> String.trim()
    ws = socket.assigns.workspace

    cond do
      prompt == "" ->
        msg =
          if socket.assigns.hero_mode == :remix,
            do: "Describe how your remixed skill should differ from the original.",
            else: "Describe the workflow or checklist you want PAL to build."

        {:noreply, assign(socket, hero_prompt: "", hero_error: msg)}

      socket.assigns.hero_mode == :remix ->
        run_hero_remix(socket, ws, base, prompt)

      true ->
        run_hero_create(socket, ws, prompt)
    end
  end

  # --- Catalog Filter & Manual Modal Events -------------------------------

  def handle_event("filter_scope", %{"scope" => scope}, socket)
      when scope in ~w(all workspace repos builtin) do
    {:noreply, socket |> assign(:scope_filter, scope) |> apply_catalog_filters()}
  end

  def handle_event("search_skills", %{"q" => q}, socket) when is_binary(q) do
    {:noreply, socket |> assign(:query, q) |> apply_catalog_filters()}
  end

  def handle_event("open_new_modal", _params, socket) do
    if socket.assigns.writable? do
      {:noreply,
       assign(socket,
         modal: :new_skill,
         modal_error: nil,
         new_form: default_new_form()
       )}
    else
      {:noreply, set_error(socket, "Workspace is currently read-only.")}
    end
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply, assign(socket, modal: nil, modal_error: nil)}
  end

  def handle_event("change_new_skill", %{"skill" => params}, socket) when is_map(params) do
    form = Map.merge(socket.assigns.new_form, params)
    {:noreply, assign(socket, new_form: form, modal_error: nil)}
  end

  def handle_event("create_skill", %{"skill" => params}, socket) when is_map(params) do
    ws = socket.assigns.workspace
    slug = params["slug"] |> to_string() |> String.trim()
    desc = params["description"] |> to_string() |> String.trim()
    hint = params["argument_hint"] |> to_string() |> String.trim()
    raw_scope = params["scope"] |> to_string() |> String.trim()

    secrets =
      params["secrets"]
      |> to_string()
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    with {:ok, scope} when scope != :builtin <- Skills.parse_scope(ws, raw_scope),
         true <- Skills.valid_slug?(slug),
         base_content =
           Skills.starter_template(slug, desc, argument_hint: if(hint == "", do: nil, else: hint)),
         {:ok, content} <-
           if(secrets == [],
             do: {:ok, base_content},
             else: Skills.upsert_declared_secrets(slug, base_content, secrets)
           ),
         {:ok, created} <- Skills.create(ws, scope, slug, content) do
      {:noreply,
       socket
       |> assign(modal: nil, modal_error: nil)
       |> reload_catalog()
       |> set_notice("Created skill /#{created.slug}.")
       |> push_patch(to: studio_path(ws.id, created.scope_key, created.slug))}
    else
      false ->
        {:noreply,
         assign(
           socket,
           new_form: Map.merge(socket.assigns.new_form, params),
           modal_error: "Slug must be lowercase kebab-case (e.g. release-notes)."
         )}

      {:error, :already_exists} ->
        {:noreply,
         assign(
           socket,
           new_form: Map.merge(socket.assigns.new_form, params),
           modal_error: "A skill named '#{slug}' already exists in that scope."
         )}

      {:error, {:validation, [first | _]}} ->
        {:noreply,
         assign(
           socket,
           new_form: Map.merge(socket.assigns.new_form, params),
           modal_error: first.message
         )}

      {:error, :read_only} ->
        {:noreply, assign(socket, modal_error: "Workspace is currently read-only.")}

      _ ->
        {:noreply, assign(socket, modal_error: "Could not create skill. Check slug and scope.")}
    end
  end

  def handle_event("fork_builtin", %{"slug" => builtin_slug}, socket)
      when is_binary(builtin_slug) do
    ws = socket.assigns.workspace
    target_slug = next_available_workspace_slug(ws, builtin_slug)

    case Skills.fork_builtin(ws, builtin_slug, target_slug) do
      {:ok, forked} ->
        {:noreply,
         socket
         |> reload_catalog()
         |> set_notice("Forked /#{builtin_slug} into workspace as /#{forked.slug}.")
         |> push_patch(to: studio_path(ws.id, forked.scope_key, forked.slug))}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not fork built-in skill.")}
    end
  end

  # --- Editorial Docs Workbench Events ------------------------------------

  def handle_event("toggle_drawer", _params, socket) do
    {:noreply, assign(socket, drawer_open?: not socket.assigns.drawer_open?)}
  end

  def handle_event("select_editor_tab", %{"tab" => raw_tab}, socket) do
    tab =
      case raw_tab do
        "preview" -> :preview
        "edit" -> :edit
        "diff" -> :diff
        "dry_run" -> :dry_run
        _ -> :preview
      end

    {:noreply, assign(socket, editor_tab: tab)}
  end

  def handle_event("select_assistant_tab", %{"tab" => raw_tab}, socket) do
    if raw_tab == "dry_run" do
      {:noreply, assign(socket, editor_tab: :dry_run)}
    else
      {:noreply, assign(socket, drawer_open?: true)}
    end
  end

  def handle_event("select_file", %{"rel" => rel}, socket) when is_binary(rel) do
    case socket.assigns.skill do
      nil ->
        {:noreply, socket}

      skill ->
        case Skills.read_file(socket.assigns.workspace, skill.scope, skill.slug, rel) do
          {:ok, file} ->
            default_tab = if file.rel == "SKILL.md", do: :preview, else: :edit

            {:noreply,
             socket
             |> assign(
               selected_file: file.rel,
               file_content: if(file.text?, do: file.content, else: ""),
               file_saved_content: if(file.text?, do: file.content, else: ""),
               file_sha256: file.sha256,
               file_text?: file.text?,
               editor_tab: default_tab,
               secret_error: nil,
               support_error: nil,
               ai_candidate: nil,
               ai_error: nil
             )
             |> recompute_live_validation()}

          _ ->
            {:noreply, set_error(socket, "Could not read #{rel}.")}
        end
    end
  end

  def handle_event(
        "draft_changed",
        %{"content" => content},
        %{assigns: %{skill: %{editable?: true}}} = socket
      )
      when is_binary(content) do
    {:noreply,
     socket
     |> assign(file_content: content, ai_candidate: nil, ai_error: nil)
     |> recompute_live_validation()}
  end

  def handle_event("draft_changed", _params, socket), do: {:noreply, socket}

  def handle_event("revert_draft", _params, socket) do
    {:noreply,
     socket
     |> assign(file_content: socket.assigns.file_saved_content, ai_candidate: nil, ai_error: nil)
     |> recompute_live_validation()}
  end

  def handle_event("save_file", _params, %{assigns: %{skill: %{} = skill} = a} = socket) do
    ws = a.workspace

    result =
      if a.selected_file == "SKILL.md" do
        Skills.save_skill(ws, skill.scope, skill.slug, a.file_content, a.file_sha256)
      else
        Skills.put_file(ws, skill.scope, skill.slug, a.selected_file, a.file_content,
          expected_sha256: a.file_sha256
        )
      end

    case result do
      {:ok, updated_skill} ->
        case Skills.read_file(ws, skill.scope, skill.slug, a.selected_file) do
          {:ok, fresh_file} ->
            {:noreply,
             socket
             |> assign(
               skill: updated_skill,
               file_content: fresh_file.content,
               file_saved_content: fresh_file.content,
               file_sha256: fresh_file.sha256,
               file_text?: fresh_file.text?
             )
             |> recompute_live_validation()
             |> reload_catalog()
             |> set_notice("Saved #{a.selected_file}.")}

          _ ->
            {:noreply,
             socket
             |> load_studio(skill.scope_key, skill.slug)
             |> reload_catalog()
             |> set_notice("Saved #{a.selected_file}.")}
        end

      {:error, :conflict} ->
        {:noreply,
         set_error(
           socket,
           "#{a.selected_file} changed on disk since you opened it. Reload before saving."
         )}

      {:error, {:validation, problems}} ->
        {:noreply,
         socket
         |> assign(:live_problems, problems)
         |> set_error("Fix frontmatter validation errors before saving.")}

      {:error, :read_only} ->
        {:noreply, set_error(socket, "Workspace is currently read-only.")}

      {:error, reason} ->
        {:noreply, set_error(socket, "Could not save #{a.selected_file} (#{reason}).")}
    end
  end

  def handle_event("reload_skill", _params, %{assigns: %{skill: %{} = skill}} = socket) do
    {:noreply,
     socket
     |> load_studio(skill.scope_key, skill.slug)
     |> set_notice("Reloaded /#{skill.slug} from disk.")}
  end

  # --- Declared Secrets Events --------------------------------------------

  def handle_event("secret_input_change", %{"secret_name" => name}, socket)
      when is_binary(name) do
    {:noreply, assign(socket, secret_input: name, secret_error: nil)}
  end

  def handle_event(
        "declare_secret",
        %{"secret_name" => raw_name},
        %{assigns: %{skill: %{} = skill, selected_file: "SKILL.md"} = a} = socket
      ) do
    name = String.trim(raw_name)
    current = (a.live_document && a.live_document.declared_secrets) || []

    cond do
      not skill.editable? ->
        {:noreply, assign(socket, :secret_error, "This skill is read-only.")}

      name == "" ->
        {:noreply,
         assign(socket, :secret_error, "Enter a secret variable name (e.g. STRIPE_KEY).")}

      name in current ->
        {:noreply, assign(socket, :secret_error, "#{name} is already declared.")}

      true ->
        case Skills.upsert_declared_secrets(skill.slug, a.file_content, current ++ [name]) do
          {:ok, updated_content} ->
            {:noreply,
             socket
             |> assign(
               file_content: updated_content,
               secret_input: "",
               secret_error: nil,
               ai_candidate: nil
             )
             |> recompute_live_validation()}

          {:error, {:validation, [first | _]}} ->
            {:noreply, assign(socket, :secret_error, first.message)}
        end
    end
  end

  def handle_event("declare_secret", _params, socket) do
    {:noreply, assign(socket, :secret_error, "Switch to SKILL.md to declare secrets.")}
  end

  def handle_event(
        "remove_declared_secret",
        %{"name" => name},
        %{assigns: %{skill: %{} = skill, selected_file: "SKILL.md"} = a} = socket
      )
      when is_binary(name) do
    current = (a.live_document && a.live_document.declared_secrets) || []
    remaining = List.delete(current, name)

    case Skills.upsert_declared_secrets(skill.slug, a.file_content, remaining) do
      {:ok, updated_content} ->
        {:noreply,
         socket
         |> assign(file_content: updated_content, secret_error: nil, ai_candidate: nil)
         |> recompute_live_validation()}

      {:error, {:validation, [first | _]}} ->
        {:noreply, assign(socket, :secret_error, first.message)}
    end
  end

  # --- Supporting File Bundle Events --------------------------------------

  def handle_event("support_form_change", params, socket) do
    {:noreply,
     assign(socket,
       support_dir: params["dir"] || socket.assigns.support_dir,
       support_name: params["name"] || socket.assigns.support_name,
       support_error: nil
     )}
  end

  def handle_event(
        "create_support_file",
        %{"dir" => dir, "name" => raw_name},
        %{assigns: %{skill: %{} = skill}} = socket
      ) do
    rel = "#{String.trim(dir)}/#{String.trim(raw_name)}"

    if not skill.editable? do
      {:noreply, assign(socket, :support_error, "This skill is read-only.")}
    else
      case Skills.put_file(socket.assigns.workspace, skill.scope, skill.slug, rel, "\n",
             expected_sha256: :absent
           ) do
        {:ok, updated_skill} ->
          case Skills.read_file(socket.assigns.workspace, skill.scope, skill.slug, rel) do
            {:ok, fresh} ->
              {:noreply,
               socket
               |> assign(
                 skill: updated_skill,
                 selected_file: fresh.rel,
                 ai_candidate: nil,
                 ai_error: nil,
                 file_content: fresh.content,
                 file_saved_content: fresh.content,
                 file_sha256: fresh.sha256,
                 file_text?: fresh.text?,
                 support_name: "",
                 support_error: nil,
                 editor_tab: :edit
               )
               |> recompute_live_validation()
               |> set_notice("Added #{fresh.rel}.")}

            _ ->
              {:noreply, load_studio(socket, skill.scope_key, skill.slug)}
          end

        {:error, :already_exists} ->
          {:noreply,
           assign(socket, :support_error, "#{rel} already exists. Choose another name.")}

        {:error, :invalid_path} ->
          {:noreply,
           assign(
             socket,
             :support_error,
             "Use a valid filename inside templates/, scripts/, or references/."
           )}

        {:error, reason} ->
          {:noreply, assign(socket, :support_error, "Could not add file (#{reason}).")}
      end
    end
  end

  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event(
        "upload_support_file",
        %{"dir" => dir},
        %{assigns: %{skill: %{} = skill}} = socket
      ) do
    results =
      consume_uploaded_entries(socket, :support_file, fn %{path: tmp_path}, entry ->
        rel = "#{String.trim(dir)}/#{entry.client_name}"

        case File.read(tmp_path) do
          {:ok, bytes} ->
            {:ok,
             Skills.put_file(socket.assigns.workspace, skill.scope, skill.slug, rel, bytes,
               expected_sha256: :absent
             )}

          err ->
            {:ok, err}
        end
      end)

    case results do
      [{:ok, updated_skill}] ->
        {:noreply,
         socket
         |> assign(skill: updated_skill, support_error: nil)
         |> reload_catalog()
         |> set_notice("Uploaded supporting file.")}

      [{:error, :already_exists}] ->
        {:noreply, assign(socket, :support_error, "File already exists. Choose another name.")}

      [{:error, reason}] ->
        {:noreply, assign(socket, :support_error, "Upload rejected (#{reason}).")}

      [] ->
        {:noreply, assign(socket, :support_error, "Choose a file to upload.")}
    end
  end

  def handle_event(
        "delete_support_file",
        %{"rel" => rel, "sha256" => sha},
        %{assigns: %{skill: %{} = skill}} = socket
      ) do
    ws = socket.assigns.workspace

    case Skills.delete_file(ws, skill.scope, skill.slug, rel, sha) do
      {:ok, updated_skill} ->
        socket =
          if socket.assigns.selected_file == rel do
            case Skills.read_file(ws, skill.scope, skill.slug, "SKILL.md") do
              {:ok, md} ->
                socket
                |> assign(
                  skill: updated_skill,
                  selected_file: "SKILL.md",
                  editor_tab: :preview,
                  ai_candidate: nil,
                  ai_error: nil,
                  file_content: md.content,
                  file_saved_content: md.content,
                  file_sha256: md.sha256,
                  file_text?: true
                )
                |> recompute_live_validation()

              _ ->
                load_studio(socket, skill.scope_key, skill.slug)
            end
          else
            assign(socket, :skill, updated_skill)
          end

        {:noreply, socket |> reload_catalog() |> set_notice("Deleted #{rel}.")}

      {:error, :conflict} ->
        {:noreply, set_error(socket, "#{rel} changed on disk. Reload and try again.")}

      {:error, _} ->
        {:noreply, set_error(socket, "Could not delete #{rel}.")}
    end
  end

  # --- Promote & Delete Skill Modals --------------------------------------

  def handle_event("open_promote_modal", _params, socket) do
    {:noreply, assign(socket, modal: :promote, modal_error: nil, promote_overwrite: false)}
  end

  def handle_event("change_promote", params, socket) do
    {:noreply,
     assign(socket,
       promote_repo: params["repo"] || socket.assigns.promote_repo,
       promote_overwrite: params["overwrite"] == "true",
       modal_error: nil
     )}
  end

  def handle_event("confirm_promote", params, %{assigns: %{skill: %{} = skill}} = socket) do
    repo = params["repo"] || socket.assigns.promote_repo
    overwrite? = params["overwrite"] == "true"

    case Skills.promote_to_repo(socket.assigns.workspace, skill.slug, repo, overwrite: overwrite?) do
      {:ok, promoted} ->
        {:noreply,
         socket
         |> assign(modal: nil, modal_error: nil)
         |> reload_catalog()
         |> set_notice("Promoted /#{skill.slug} to #{repo}/.agents/skills/#{skill.slug}/.")
         |> push_patch(
           to: studio_path(socket.assigns.workspace.id, promoted.scope_key, promoted.slug)
         )}

      {:error, :already_exists} ->
        {:noreply,
         assign(
           socket,
           :modal_error,
           "#{repo}/.agents/skills/#{skill.slug} already exists. Check overwrite to replace it."
         )}

      {:error, :invalid_skill} ->
        {:noreply, assign(socket, :modal_error, "Fix frontmatter errors before promoting.")}

      {:error, reason} ->
        {:noreply, assign(socket, :modal_error, "Could not promote skill (#{reason}).")}
    end
  end

  def handle_event("open_delete_modal", _params, socket) do
    {:noreply, assign(socket, modal: :delete_skill, modal_error: nil)}
  end

  def handle_event("confirm_delete_skill", _params, %{assigns: %{skill: %{} = skill}} = socket) do
    ws = socket.assigns.workspace

    case Skills.delete_skill(ws, skill.scope, skill.slug, skill.sha256) do
      :ok ->
        {:noreply,
         socket
         |> assign(modal: nil, skill: nil)
         |> reload_catalog()
         |> set_notice("Deleted skill /#{skill.slug}.")
         |> push_patch(to: ~p"/workspaces/#{ws.id}/skills")}

      {:error, :conflict} ->
        {:noreply,
         assign(socket, :modal_error, "SKILL.md changed on disk. Reload before deleting.")}

      {:error, _} ->
        {:noreply, assign(socket, :modal_error, "Could not delete skill.")}
    end
  end

  # --- AI Authoring, Built-in Fork & Remix, and Read-Only Dry-Run ---------

  def handle_event("ai_prompt_change", %{"prompt" => prompt}, socket) when is_binary(prompt) do
    {:noreply, assign(socket, ai_prompt: prompt, ai_error: nil)}
  end

  def handle_event(
        "run_ai_revise",
        %{"prompt" => prompt},
        %{assigns: %{skill: %{} = skill, selected_file: "SKILL.md"} = a} = socket
      )
      when is_binary(prompt) do
    ws = Workspaces.get_workspace(a.workspace.id) || a.workspace
    trimmed = String.trim(prompt)

    cond do
      trimmed == "" ->
        {:noreply, assign(socket, ai_error: "Describe how you want to refine this skill.")}

      skill.scope == :builtin and DocBridge.writable?(ws) ->
        remix_builtin_from_studio(socket, ws, skill, trimmed)

      not (skill.editable? and DocBridge.writable?(ws)) ->
        {:noreply, assign(socket, ai_error: "This skill is read-only.", ai_candidate: nil)}

      true ->
        case Skills.revise_draft(ws, skill.slug, a.file_content, trimmed) do
          {:ok, %{content: content, diff: diff, model: model}} ->
            {:noreply,
             assign(socket,
               ai_prompt: prompt,
               ai_error: nil,
               drawer_open?: true,
               ai_candidate: %{
                 slug: skill.slug,
                 scope_key: skill.scope_key,
                 content: content,
                 diff: diff,
                 model: model
               }
             )}

          {:error, :secret_assignment} ->
            {:noreply, reject_secret_assignment(socket)}

          {:error, {:invalid_candidate, [first | _], _raw}} ->
            {:noreply,
             assign(socket,
               ai_candidate: nil,
               ai_error:
                 "AI candidate failed frontmatter validation (#{first.code}: #{first.message}) and was not applied."
             )}

          {:error, reason} ->
            {:noreply,
             assign(socket,
               ai_candidate: nil,
               ai_error: "Could not generate skill revision (#{inspect(reason)})."
             )}
        end
    end
  end

  def handle_event("run_ai_revise", _params, socket) do
    {:noreply, assign(socket, ai_error: "Switch to SKILL.md to refine with AI.")}
  end

  def handle_event(
        "fix_with_ai",
        _params,
        %{assigns: %{skill: %{} = skill, selected_file: "SKILL.md"} = a} = socket
      ) do
    ws = Workspaces.get_workspace(a.workspace.id) || a.workspace

    if skill.editable? and DocBridge.writable?(ws) do
      case Skills.fix_validation_errors(ws, skill.slug, a.file_content) do
        {:ok, %{content: content, diff: diff, model: model}} ->
          {:noreply,
           assign(socket,
             drawer_open?: true,
             ai_error: nil,
             ai_candidate: %{
               slug: skill.slug,
               scope_key: skill.scope_key,
               content: content,
               diff: diff,
               model: model
             }
           )}

        {:error, :secret_assignment} ->
          {:noreply, reject_secret_assignment(socket)}

        {:error, {:invalid_candidate, [first | _], _raw}} ->
          {:noreply,
           assign(socket,
             ai_candidate: nil,
             ai_error:
               "AI repair candidate still failed validation (#{first.code}: #{first.message})."
           )}

        {:error, reason} ->
          {:noreply,
           assign(socket,
             ai_candidate: nil,
             ai_error: "Could not repair frontmatter (#{inspect(reason)})."
           )}
      end
    else
      {:noreply, assign(socket, ai_error: "This skill is read-only.")}
    end
  end

  def handle_event(
        "apply_ai_candidate",
        _params,
        %{
          assigns: %{
            skill: %{} = skill,
            selected_file: "SKILL.md",
            ai_candidate: %{slug: c_slug, scope_key: c_scope, content: content}
          }
        } = socket
      )
      when c_slug == skill.slug and c_scope == skill.scope_key do
    ws = Workspaces.get_workspace(socket.assigns.workspace.id) || socket.assigns.workspace

    if skill.editable? and DocBridge.writable?(ws) do
      {:noreply,
       socket
       |> assign(file_content: content, ai_candidate: nil, ai_error: nil)
       |> recompute_live_validation()
       |> set_notice("Applied AI candidate to draft. Review and click Save to persist.")}
    else
      {:noreply, assign(socket, ai_candidate: nil, ai_error: "This skill is read-only.")}
    end
  end

  def handle_event("apply_ai_candidate", _params, socket) do
    {:noreply, assign(socket, ai_candidate: nil)}
  end

  def handle_event("discard_ai_candidate", _params, socket) do
    {:noreply, assign(socket, ai_candidate: nil, ai_error: nil)}
  end

  def handle_event("dry_run_form_change", params, socket) do
    {:noreply,
     assign(socket,
       dry_run_prompt: params["prompt"] || socket.assigns.dry_run_prompt,
       dry_run_repo: params["repo"] || socket.assigns.dry_run_repo,
       dry_run_error: nil
     )}
  end

  def handle_event(
        "run_dry_run",
        params,
        %{assigns: %{skill: %{} = skill} = a} = socket
      ) do
    prompt = params["prompt"] || a.dry_run_prompt
    repo = params["repo"] || a.dry_run_repo
    ws = Workspaces.get_workspace(a.workspace.id) || a.workspace

    skill_content =
      if a.selected_file == "SKILL.md",
        do: a.file_content,
        else: skill.content

    case Skills.dry_run(ws, skill.slug, skill_content, prompt, repo: repo) do
      {:ok, result} ->
        {:noreply,
         assign(socket,
           dry_run_prompt: prompt,
           dry_run_repo: repo,
           dry_run_error: nil,
           dry_run_result: result
         )}

      {:error, :invalid_prompt} ->
        {:noreply,
         assign(socket, dry_run_error: "Enter a sample task prompt to test this skill.")}

      {:error, {:validation, [first | _]}} ->
        {:noreply,
         assign(socket,
           dry_run_result: nil,
           dry_run_error: "Fix SKILL.md validation first (#{first.code}: #{first.message})."
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           dry_run_result: nil,
           dry_run_error: "Dry-run could not complete (#{inspect(reason)})."
         )}
    end
  end

  # --- Prompt-First Create & Remix Helpers --------------------------------

  defp run_hero_create(socket, ws, prompt) do
    slug = derive_slug_from_prompt(ws, prompt)

    with {:ok, %{content: content}} <- Skills.draft_from_brief(ws, slug, prompt),
         {:ok, created} <- Skills.create(ws, :workspace, slug, content) do
      {:noreply,
       socket
       |> assign(hero_prompt: "", hero_error: nil)
       |> reload_catalog()
       |> set_notice("Created /#{created.slug} from your prompt — refine or test below.")
       |> push_patch(to: studio_path(ws.id, created.scope_key, created.slug))}
    else
      {:error, {:invalid_candidate, [first | _], _raw}} ->
        {:noreply,
         assign(socket,
           hero_prompt: prompt,
           hero_error:
             "AI draft failed frontmatter validation (#{first.code}: #{first.message}). Try rephrasing or use Blank manual skill."
         )}

      {:error, :read_only} ->
        {:noreply, assign(socket, hero_error: "Workspace is currently read-only.")}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           hero_prompt: prompt,
           hero_error:
             "Could not generate skill from prompt (#{format_ai_reason(reason)}). Check Models or use Blank manual skill."
         )}
    end
  end

  defp run_hero_remix(socket, ws, raw_base, prompt) do
    base_ref =
      if raw_base == "", do: default_remix_base(socket.assigns.all_skills), else: raw_base

    with {:ok, base_scope_key, base_slug} <- decode_base_ref(base_ref),
         {:ok, base_scope} <- Skills.parse_scope(ws, base_scope_key),
         {:ok, base_detail} <- Skills.detail(ws, base_scope, base_slug),
         target_slug = next_available_workspace_slug(ws, base_slug),
         base_for_target = adapt_content_for_slug(base_detail, target_slug),
         {:ok, %{content: revised_content}} <-
           Skills.revise_draft(ws, target_slug, base_for_target, prompt),
         {:ok, forked} <- Skills.fork_skill(ws, base_scope, base_slug, target_slug),
         {:ok, saved} <-
           Skills.save_skill(ws, :workspace, target_slug, revised_content, forked.sha256) do
      {:noreply,
       socket
       |> assign(hero_prompt: "", hero_error: nil)
       |> reload_catalog()
       |> set_notice("Remixed /#{base_slug} into workspace as /#{saved.slug}.")
       |> push_patch(to: studio_path(ws.id, saved.scope_key, saved.slug))}
    else
      {:error, :no_base_skill} ->
        {:noreply, assign(socket, hero_error: "Select a skill to remix first.")}

      {:error, {:invalid_candidate, [first | _], _raw}} ->
        {:noreply,
         assign(socket,
           hero_prompt: prompt,
           hero_error:
             "Remixed draft failed validation (#{first.code}: #{first.message}). Try rephrasing your prompt."
         )}

      {:error, :secret_assignment} ->
        {:noreply,
         assign(socket,
           hero_prompt: prompt,
           hero_error: "Remove secret values before remixing with AI."
         )}

      {:error, :read_only} ->
        {:noreply, assign(socket, hero_error: "Workspace is currently read-only.")}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           hero_prompt: prompt,
           hero_error: "Could not remix skill (#{format_ai_reason(reason)})."
         )}
    end
  end

  defp remix_builtin_from_studio(socket, ws, builtin_skill, prompt) do
    target_slug = next_available_workspace_slug(ws, builtin_skill.slug)
    base_for_target = adapt_content_for_slug(builtin_skill, target_slug)

    with {:ok, %{content: revised_content, diff: diff, model: model}} <-
           Skills.revise_draft(ws, target_slug, base_for_target, prompt),
         {:ok, forked} <- Skills.fork_skill(ws, :builtin, builtin_skill.slug, target_slug) do
      candidate = %{
        slug: forked.slug,
        scope_key: forked.scope_key,
        content: revised_content,
        diff: diff,
        model: model
      }

      {:noreply,
       socket
       |> assign(pending_ai_candidate: candidate, ai_prompt: "", ai_error: nil)
       |> reload_catalog()
       |> set_notice(
         "Forked /#{builtin_skill.slug} into workspace as /#{forked.slug} with a validated AI diff ready to apply."
       )
       |> push_patch(to: studio_path(ws.id, forked.scope_key, forked.slug))}
    else
      {:error, :secret_assignment} ->
        {:noreply, reject_secret_assignment(socket)}

      {:error, {:invalid_candidate, [first | _], _raw}} ->
        {:noreply,
         assign(socket,
           ai_candidate: nil,
           ai_error:
             "AI remix failed frontmatter validation (#{first.code}: #{first.message}) and was not forked."
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           ai_candidate: nil,
           ai_error: "Could not fork & remix built-in skill (#{format_ai_reason(reason)})."
         )}
    end
  end

  # --- Internal Helpers ---------------------------------------------------

  defp set_notice(socket, msg), do: assign(socket, notice: msg, error: nil)
  defp set_error(socket, msg), do: assign(socket, error: msg, notice: nil)

  defp reject_secret_assignment(socket) do
    assign(socket,
      ai_candidate: nil,
      ai_error: "Remove secret values before using AI. Keep only names in the secrets list."
    )
  end

  defp reload_catalog(socket) do
    all = Skills.list(socket.assigns.workspace)

    counts = %{
      all: length(all),
      workspace: Enum.count(all, &(&1.scope == :workspace)),
      repos: Enum.count(all, &match?({:repo, _}, &1.scope)),
      builtin: Enum.count(all, &(&1.scope == :builtin))
    }

    hero_base =
      if socket.assigns.hero_base == "" do
        default_remix_base(all)
      else
        socket.assigns.hero_base
      end

    socket
    |> assign(all_skills: all, counts: counts, hero_base: hero_base)
    |> apply_catalog_filters()
  end

  defp apply_catalog_filters(socket) do
    scope_atom =
      case socket.assigns.scope_filter do
        "workspace" -> :workspace
        "repos" -> :repos
        "builtin" -> :builtin
        _ -> :all
      end

    visible =
      Skills.list(socket.assigns.workspace,
        scope: scope_atom,
        search: socket.assigns.query
      )

    assign(socket, :visible_skills, visible)
  end

  defp load_studio(socket, raw_scope, slug) do
    ws = socket.assigns.workspace

    with {:ok, scope} <- Skills.parse_scope(ws, to_string(raw_scope)),
         {:ok, detail} <- Skills.detail(ws, scope, to_string(slug)) do
      carried_candidate =
        case socket.assigns.pending_ai_candidate do
          %{slug: c_slug, scope_key: c_scope} = cand
          when c_slug == detail.slug and c_scope == detail.scope_key ->
            cand

          _ ->
            nil
        end

      socket
      |> assign(
        skill: detail,
        selected_file: "SKILL.md",
        file_content: detail.content,
        file_saved_content: detail.content,
        file_sha256: detail.sha256,
        file_text?: true,
        editor_tab: :preview,
        drawer_open?: true,
        modal: nil,
        modal_error: nil,
        secret_input: "",
        secret_error: nil,
        support_error: nil,
        ai_prompt: "",
        ai_error: nil,
        ai_candidate: carried_candidate,
        pending_ai_candidate: nil,
        dry_run_error: nil,
        dry_run_result: nil,
        page_title: "/#{detail.slug} · Skills"
      )
      |> recompute_live_validation()
    else
      _ ->
        socket
        |> assign(:skill, nil)
        |> set_error("Skill not found.")
        |> push_patch(to: ~p"/workspaces/#{ws.id}/skills")
    end
  end

  defp recompute_live_validation(
         %{assigns: %{skill: %{} = skill, selected_file: "SKILL.md"}} = socket
       ) do
    case Skills.validate_document(skill.slug, socket.assigns.file_content) do
      {:ok, doc} ->
        readiness = Skills.secret_readiness(socket.assigns.workspace, doc.declared_secrets)

        assign(socket,
          live_problems: [],
          live_document: doc,
          live_secret_readiness: readiness
        )

      {:error, {:validation, problems}} ->
        assign(socket,
          live_problems: problems,
          live_document: nil,
          live_secret_readiness: skill.secret_readiness
        )
    end
  end

  defp recompute_live_validation(%{assigns: %{skill: %{} = skill}} = socket) do
    assign(socket,
      live_problems: [],
      live_document: skill.document,
      live_secret_readiness: skill.secret_readiness
    )
  end

  defp recompute_live_validation(socket), do: socket

  defp derive_slug_from_prompt(ws, prompt) do
    words =
      prompt
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, " ")
      |> String.split(" ", trim: true)

    meaningful =
      words
      |> Enum.reject(&MapSet.member?(@slug_stop_words, &1))
      |> Enum.take(4)

    base =
      case meaningful do
        [] -> words |> Enum.take(3) |> Enum.join("-")
        list -> Enum.join(list, "-")
      end
      |> String.slice(0, 48)
      |> String.trim("-")

    base = if Skills.valid_slug?(base), do: base, else: "custom-skill"
    next_available_workspace_slug(ws, base)
  end

  defp adapt_content_for_slug(detail, target_slug) do
    case Skills.validate_document(target_slug, detail.content) do
      {:ok, _} ->
        detail.content

      _ ->
        case detail.document do
          %{description: desc, body: body} = doc ->
            base =
              Skills.starter_template(target_slug, desc,
                argument_hint: doc.argument_hint,
                body: body
              )

            case doc.declared_secrets do
              [] ->
                base

              secrets ->
                case Skills.upsert_declared_secrets(target_slug, base, secrets) do
                  {:ok, with_secrets} -> with_secrets
                  _ -> base
                end
            end

          _ ->
            Skills.starter_template(target_slug, detail.description || "Remixed skill",
              body: detail.content
            )
        end
    end
  end

  defp encode_base_ref(scope_key, slug), do: "#{scope_key}|#{slug}"

  defp decode_base_ref(ref) when is_binary(ref) do
    case String.split(ref, "|", parts: 2) do
      [scope_key, slug] when scope_key != "" and slug != "" -> {:ok, scope_key, slug}
      _ -> {:error, :no_base_skill}
    end
  end

  defp default_remix_base(skills) do
    preferred =
      Enum.find(skills, &(&1.scope == :builtin)) ||
        List.first(skills)

    if preferred, do: encode_base_ref(preferred.scope_key, preferred.slug), else: ""
  end

  defp format_ai_reason(reason) when is_binary(reason), do: reason
  defp format_ai_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp format_ai_reason(reason), do: inspect(reason)

  defp next_available_workspace_slug(ws, base_slug) do
    existing =
      ws
      |> Skills.list(scope: :workspace)
      |> MapSet.new(& &1.slug)

    if not MapSet.member?(existing, base_slug) do
      base_slug
    else
      Enum.find_value(2..99, "#{base_slug}-custom", fn n ->
        candidate = "#{base_slug}-#{n}"
        if not MapSet.member?(existing, candidate), do: candidate
      end)
    end
  end

  defp unique_repo_names(ws) do
    (ws.repo_paths || [])
    |> Enum.group_by(&Path.basename/1)
    |> Enum.flat_map(fn
      {name, [_single]} -> [name]
      _ -> []
    end)
    |> Enum.sort()
  end

  defp default_new_form do
    %{
      "slug" => "",
      "scope" => "workspace",
      "description" => "",
      "argument_hint" => "",
      "secrets" => ""
    }
  end

  defp studio_path(ws_id, scope_key, slug) do
    ~p"/workspaces/#{ws_id}/skills/#{scope_key}/#{slug}"
  end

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
    studio? = assigns.live_action == :show and not is_nil(assigns.skill)
    dirty? = studio? and assigns.file_content != assigns.file_saved_content
    assigns = assign(assigns, studio?: studio?, dirty?: dirty?)

    ~H"""
    <div id="skills-page" class="flex h-screen w-screen overflow-hidden bg-white text-ink antialiased">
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
              navigate={~p"/workspaces/#{ws.id}/skills"}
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
              patch={~p"/workspaces/#{@workspace.id}/skills"}
              class="flex h-8 items-center justify-between rounded-control border border-pine-border bg-pine-bg px-2.5 font-semibold text-pine-fg"
            >
              <span>Skills</span>
              <span class="font-mono text-[10.5px]">{@counts.all}</span>
            </.link>
            <.link
              navigate={~p"/workspaces/#{@workspace.id}/frozen-data"}
              class="flex h-8 items-center rounded-control px-2.5 text-ink-2 hover:bg-surface hover:text-ink"
            >
              Frozen Data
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
            <%= if @studio? do %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/skills"}
                class="inline-flex h-7 shrink-0 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                ← Skills
              </.link>
              <h1 class="truncate font-mono text-[16.5px] font-semibold tracking-[-0.02em] text-ink">
                /{@skill.slug}
              </h1>
              <span class={[
                "shrink-0 whitespace-nowrap rounded-pill border px-2 py-0.5 font-mono text-[10.5px] font-semibold",
                @skill.scope == :workspace && "border-pine-border bg-pine-bg text-pine-fg",
                match?({:repo, _}, @skill.scope) && "border-border-strong bg-surface text-ink-2",
                @skill.scope == :builtin && "border-border bg-canvas text-muted"
              ]}>
                {@skill.scope_label}
              </span>
              <span
                :if={@dirty?}
                id="skill-dirty-badge"
                class="shrink-0 whitespace-nowrap rounded-pill border border-caution-border bg-caution-bg px-2 py-0.5 font-mono text-[10.5px] font-semibold text-caution-fg"
              >
                Unsaved draft
              </span>
            <% else %>
              <h1 class="truncate text-[17px] font-semibold tracking-[-0.02em] text-ink">
                Skills
              </h1>
              <span class="hidden shrink-0 whitespace-nowrap rounded-pill bg-canvas px-2.5 py-0.5 font-mono text-[10.5px] text-muted ring-1 ring-border sm:inline">
                {@counts.all} across workspace, repos &amp; built-ins
              </span>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <%= if @studio? do %>
              <button
                id="toggle-drawer-btn"
                type="button"
                phx-click="toggle_drawer"
                aria-pressed={to_string(@drawer_open?)}
                class={[
                  "inline-flex h-7 cursor-pointer items-center gap-1.5 rounded-control border px-2.5 text-[12px] font-semibold transition-colors",
                  (@drawer_open? or not is_nil(@ai_candidate)) &&
                    "border-pine-border bg-pine-bg text-pine-fg",
                  (not @drawer_open? and is_nil(@ai_candidate)) &&
                    "border-border-strong bg-white text-ink-2 hover:bg-canvas hover:text-ink"
                ]}
              >
                <span>
                  {if @ai_candidate,
                    do: "AI Diff (1) & Files",
                    else: "Diff & Files (#{@skill.files_count})"}
                </span>
              </button>
              <button
                id="reload-skill-btn"
                type="button"
                phx-click="reload_skill"
                data-confirm={@dirty? && "Discard unsaved changes and reload?"}
                class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                Reload
              </button>
              <button
                :if={@skill.scope == :builtin and @writable?}
                id="studio-fork-builtin-btn"
                type="button"
                phx-click="fork_builtin"
                phx-value-slug={@skill.slug}
                class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                Fork copy
              </button>
              <button
                :if={@skill.scope == :workspace and @writable? and @repo_options != []}
                id="open-promote-modal-btn"
                type="button"
                phx-click="open_promote_modal"
                class="inline-flex h-7 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                Promote to repo
              </button>
              <button
                :if={@skill.editable?}
                id="open-delete-skill-btn"
                type="button"
                phx-click="open_delete_modal"
                class="inline-flex h-7 cursor-pointer items-center rounded-control border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
              >
                Delete
              </button>
            <% else %>
              <button
                :if={@writable?}
                id="new-skill-btn"
                type="button"
                phx-click="open_new_modal"
                class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12px] font-semibold text-ink-2 hover:bg-canvas hover:text-ink"
              >
                Blank manual skill
              </button>
            <% end %>
          </div>
        </header>

        <!-- Inline Square-Rail Notices (Zero Floating Toasts) -->
        <div
          :if={@error}
          id="skills-inline-error"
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
          id="skills-inline-notice"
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
        <%= if @studio? do %>
          <div class="flex min-h-0 flex-1 overflow-hidden">
            <SkillComponents.studio_workbench
              workspace={@workspace}
              writable?={@writable?}
              skill={@skill}
              selected_file={@selected_file}
              file_content={@file_content}
              file_saved_content={@file_saved_content}
              file_text?={@file_text?}
              editor_tab={@editor_tab}
              drawer_open?={@drawer_open?}
              modal_open?={not is_nil(@modal)}
              live_problems={@live_problems}
              live_document={@live_document}
              live_secret_readiness={@live_secret_readiness}
              secret_input={@secret_input}
              secret_error={@secret_error}
              support_dir={@support_dir}
              support_name={@support_name}
              support_error={@support_error}
              uploads={@uploads}
              repo_options={@repo_options}
              ai_prompt={@ai_prompt}
              ai_error={@ai_error}
              ai_candidate={@ai_candidate}
              dry_run_prompt={@dry_run_prompt}
              dry_run_repo={@dry_run_repo}
              dry_run_error={@dry_run_error}
              dry_run_result={@dry_run_result}
            />
          </div>
        <% else %>
          <div class="min-h-0 flex-1 overflow-y-auto px-6 py-6">
            <div class="mx-auto max-w-[1060px]">
              <SkillComponents.catalog_view
                workspace={@workspace}
                writable?={@writable?}
                modal_open?={not is_nil(@modal)}
                all_skills={@all_skills}
                skills={@visible_skills}
                counts={@counts}
                scope_filter={@scope_filter}
                query={@query}
                hero_mode={@hero_mode}
                hero_base={@hero_base}
                hero_prompt={@hero_prompt}
                hero_error={@hero_error}
              />
            </div>
          </div>
        <% end %>

        <SkillComponents.new_skill_modal
          :if={@modal == :new_skill}
          form={@new_form}
          repo_options={@repo_options}
          error={@modal_error}
        />

        <SkillComponents.promote_modal
          :if={@modal == :promote and @skill != nil}
          skill={@skill}
          repo_options={@repo_options}
          selected_repo={@promote_repo}
          overwrite?={@promote_overwrite}
          error={@modal_error}
        />

        <SkillComponents.delete_modal
          :if={@modal == :delete_skill and @skill != nil}
          skill={@skill}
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
