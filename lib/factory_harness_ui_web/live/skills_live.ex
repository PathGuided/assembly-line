defmodule FactoryHarnessUiWeb.SkillsLive do
  @moduledoc """
  PAL-native Skill Builder Catalog & Studio LiveView.

  Routes:
  - `/workspaces/:workspace_id/skills` — Workspace, Repo, and Built-in skill catalog
  - `/workspaces/:workspace_id/skills/:scope/:slug` — Skill Studio workbench
    (live frontmatter validation, secret readiness, supporting-file bundles,
    rendered preview, line diff, fork built-ins, and promote-to-repo).
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{Skills, Workspaces}
  alias FactoryHarnessUi.Sync.DocBridge
  alias FactoryHarnessUiWeb.SkillsLive.Components, as: SkillComponents

  @impl true
  def mount(%{"workspace_id" => raw_id}, _session, socket) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(raw_id),
         %{} = workspace <- Workspaces.get_workspace(id) do
      limits = Skills.limits()

      socket =
        socket
        |> assign(
          workspace: workspace,
          writable?: DocBridge.writable?(workspace),
          page_title: "Skills · #{workspace.name}",
          repo_options: unique_repo_names(workspace),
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
          # Studio state
          skill: nil,
          selected_file: "SKILL.md",
          file_content: "",
          file_saved_content: "",
          file_sha256: nil,
          file_text?: true,
          editor_tab: :edit,
          live_problems: [],
          live_document: nil,
          live_secret_readiness: nil,
          secret_input: "",
          secret_error: nil,
          support_dir: "templates",
          support_name: "",
          support_error: nil,
          # AI Authoring & Dry-Run drawer state
          assistant_tab: :author,
          ai_prompt: "",
          ai_error: nil,
          ai_candidate: nil,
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

  @write_events ~w(create_skill fork_builtin save_file create_support_file upload_support_file
                   delete_support_file confirm_promote confirm_delete_skill)

  defp check_studio_action(event, params, %{assigns: a} = socket) do
    replaces_draft? =
      event in ~w(select_file create_support_file open_promote_modal confirm_promote) or
        (event == "delete_support_file" and params["rel"] == a.selected_file)

    cond do
      replaces_draft? and a.file_content != a.file_saved_content ->
        {:halt,
         put_flash(socket, :error, "Save or revert your changes to #{a.selected_file} first.")}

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
         put_flash(
           socket,
           :error,
           "Workspace access or repositories changed. Copy any edits before refreshing the page."
         )}
    end
  end

  # --- Catalog Events -----------------------------------------------------

  @impl true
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
      {:noreply, put_flash(socket, :error, "Workspace is currently read-only.")}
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
       |> put_flash(:info, "Created skill /#{created.slug}.")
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
         |> put_flash(:info, "Forked /#{builtin_slug} into workspace as /#{forked.slug}.")
         |> push_patch(to: studio_path(ws.id, forked.scope_key, forked.slug))}

      {:error, :read_only} ->
        {:noreply, put_flash(socket, :error, "Workspace is currently read-only.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not fork built-in skill.")}
    end
  end

  # --- Studio Editor & Validation Events ----------------------------------

  def handle_event("select_editor_tab", %{"tab" => raw_tab}, socket) do
    tab =
      case raw_tab do
        "preview" -> :preview
        "diff" -> :diff
        _ -> :edit
      end

    {:noreply, assign(socket, editor_tab: tab)}
  end

  def handle_event("select_file", %{"rel" => rel}, socket) when is_binary(rel) do
    case socket.assigns.skill do
      nil ->
        {:noreply, socket}

      skill ->
        case Skills.read_file(socket.assigns.workspace, skill.scope, skill.slug, rel) do
          {:ok, file} ->
            {:noreply,
             socket
             |> assign(
               selected_file: file.rel,
               file_content: if(file.text?, do: file.content, else: ""),
               file_saved_content: if(file.text?, do: file.content, else: ""),
               file_sha256: file.sha256,
               file_text?: file.text?,
               editor_tab: :edit,
               secret_error: nil,
               support_error: nil,
               ai_candidate: nil,
               ai_error: nil
             )
             |> recompute_live_validation()}

          _ ->
            {:noreply, put_flash(socket, :error, "Could not read #{rel}.")}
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
             |> put_flash(:info, "Saved #{a.selected_file}.")}

          _ ->
            {:noreply,
             socket
             |> load_studio(skill.scope_key, skill.slug)
             |> reload_catalog()
             |> put_flash(:info, "Saved #{a.selected_file}.")}
        end

      {:error, :conflict} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "#{a.selected_file} changed on disk since you opened it. Reload before saving."
         )}

      {:error, {:validation, problems}} ->
        {:noreply,
         socket
         |> assign(:live_problems, problems)
         |> put_flash(:error, "Fix frontmatter validation errors before saving.")}

      {:error, :read_only} ->
        {:noreply, put_flash(socket, :error, "Workspace is currently read-only.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not save #{a.selected_file} (#{reason}).")}
    end
  end

  def handle_event("reload_skill", _params, %{assigns: %{skill: %{} = skill}} = socket) do
    {:noreply,
     socket
     |> load_studio(skill.scope_key, skill.slug)
     |> put_flash(:info, "Reloaded /#{skill.slug} from disk.")}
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
               |> put_flash(:info, "Added #{fresh.rel}.")}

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
         |> put_flash(:info, "Uploaded supporting file.")}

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

        {:noreply, socket |> reload_catalog() |> put_flash(:info, "Deleted #{rel}.")}

      {:error, :conflict} ->
        {:noreply, put_flash(socket, :error, "#{rel} changed on disk. Reload and try again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not delete #{rel}.")}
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
         |> put_flash(:info, "Promoted /#{skill.slug} to #{repo}/.agents/skills/#{skill.slug}/.")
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
         |> put_flash(:info, "Deleted skill /#{skill.slug}.")
         |> push_patch(to: ~p"/workspaces/#{ws.id}/skills")}

      {:error, :conflict} ->
        {:noreply,
         assign(socket, :modal_error, "SKILL.md changed on disk. Reload before deleting.")}

      {:error, _} ->
        {:noreply, assign(socket, :modal_error, "Could not delete skill.")}
    end
  end

  # --- AI Authoring & Read-Only Dry-Run Drawer Events ---------------------

  def handle_event("select_assistant_tab", %{"tab" => raw_tab}, socket) do
    tab = if raw_tab == "dry_run", do: :dry_run, else: :author
    {:noreply, assign(socket, :assistant_tab, tab)}
  end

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

    cond do
      not (skill.editable? and DocBridge.writable?(ws)) ->
        {:noreply, assign(socket, ai_error: "This skill is read-only.", ai_candidate: nil)}

      String.trim(prompt) == "" ->
        {:noreply, assign(socket, ai_error: "Describe how you want to refine this skill.")}

      true ->
        case Skills.revise_draft(ws, skill.slug, a.file_content, prompt) do
          {:ok, %{content: content, diff: diff, model: model}} ->
            {:noreply,
             assign(socket,
               ai_prompt: prompt,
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
             assistant_tab: :author,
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
             assistant_tab: :author,
             ai_candidate: nil,
             ai_error:
               "AI repair candidate still failed validation (#{first.code}: #{first.message})."
           )}

        {:error, reason} ->
          {:noreply,
           assign(socket,
             assistant_tab: :author,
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
       |> put_flash(:info, "Applied AI candidate to draft. Review and click Save to persist.")}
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

  # --- Internal Helpers ---------------------------------------------------

  defp reject_secret_assignment(socket) do
    assign(socket,
      assistant_tab: :author,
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

    socket
    |> assign(all_skills: all, counts: counts)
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
      socket
      |> assign(
        skill: detail,
        selected_file: "SKILL.md",
        file_content: detail.content,
        file_saved_content: detail.content,
        file_sha256: detail.sha256,
        file_text?: true,
        editor_tab: :edit,
        modal: nil,
        modal_error: nil,
        secret_input: "",
        secret_error: nil,
        support_error: nil,
        ai_prompt: "",
        ai_error: nil,
        ai_candidate: nil,
        dry_run_error: nil,
        dry_run_result: nil,
        page_title: "/#{detail.slug} · Skills"
      )
      |> recompute_live_validation()
    else
      _ ->
        socket
        |> assign(:skill, nil)
        |> put_flash(:error, "Skill not found.")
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

  @impl true
  def render(assigns) do
    ~H"""
    <main id="skills-page" class="flex min-h-screen flex-col bg-canvas text-ink">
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
            <%= if @live_action == :show and @skill do %>
              <.link
                patch={~p"/workspaces/#{@workspace.id}/skills"}
                class="font-medium text-muted hover:text-ink"
              >
                Skills
              </.link>
              <span class="text-border-strong" aria-hidden="true">/</span>
              <span class="truncate font-mono text-[12.5px] font-semibold text-ink">
                /{@skill.slug}
              </span>
              <span class="rounded-badge border border-border bg-canvas px-1.5 py-0.5 font-mono text-[10.5px] font-semibold text-ink-2">
                {@skill.scope_label}
              </span>
            <% else %>
              <h1 class="font-display text-[17px] font-semibold tracking-[-0.015em] text-ink">
                Skills Studio
              </h1>
            <% end %>
          </div>

          <div class="flex shrink-0 items-center gap-2">
            <%= if @live_action == :show and @skill do %>
              <button
                id="reload-skill-btn"
                type="button"
                phx-click="reload_skill"
                data-confirm={
                  @file_content != @file_saved_content && "Discard unsaved changes and reload?"
                }
                class="inline-flex h-8 items-center rounded-control border border-border-strong bg-white px-2.5 text-[12.5px] font-semibold text-ink hover:bg-surface"
              >
                Reload
              </button>
              <button
                :if={@skill.scope == :builtin and @writable?}
                id="studio-fork-builtin-btn"
                type="button"
                phx-click="fork_builtin"
                phx-value-slug={@skill.slug}
                class="inline-flex h-8 items-center rounded-control bg-cta px-3 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                Fork to workspace
              </button>
              <button
                :if={@skill.scope == :workspace and @writable? and @repo_options != []}
                id="open-promote-modal-btn"
                type="button"
                phx-click="open_promote_modal"
                class="inline-flex h-8 items-center rounded-control border border-pine-border bg-pine-bg px-3 text-[12.5px] font-semibold text-pine-fg hover:bg-pine hover:text-white"
              >
                Promote to repo
              </button>
              <button
                :if={@skill.editable?}
                id="open-delete-skill-btn"
                type="button"
                phx-click="open_delete_modal"
                class="inline-flex h-8 items-center rounded-control border border-error-border bg-white px-2.5 text-[12.5px] font-semibold text-error-fg hover:bg-error-bg"
              >
                Delete
              </button>
            <% else %>
              <button
                :if={@writable?}
                id="new-skill-btn"
                type="button"
                phx-click="open_new_modal"
                class="inline-flex h-8 items-center rounded-control bg-cta px-3.5 text-[12.5px] font-semibold text-white hover:bg-cta-hover"
              >
                New skill
              </button>
            <% end %>
          </div>
        </div>
      </header>

      <div class="mx-auto flex w-full max-w-[1440px] flex-1 flex-col px-6 py-6">
        <%= if @live_action == :show and @skill do %>
          <SkillComponents.studio_workbench
            workspace={@workspace}
            skill={@skill}
            selected_file={@selected_file}
            file_content={@file_content}
            file_saved_content={@file_saved_content}
            file_text?={@file_text?}
            editor_tab={@editor_tab}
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
            assistant_tab={@assistant_tab}
            ai_prompt={@ai_prompt}
            ai_error={@ai_error}
            ai_candidate={@ai_candidate}
            dry_run_prompt={@dry_run_prompt}
            dry_run_repo={@dry_run_repo}
            dry_run_error={@dry_run_error}
            dry_run_result={@dry_run_result}
          />
        <% else %>
          <SkillComponents.catalog_view
            workspace={@workspace}
            writable?={@writable?}
            skills={@visible_skills}
            counts={@counts}
            scope_filter={@scope_filter}
            query={@query}
          />
        <% end %>
      </div>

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
    """
  end
end
