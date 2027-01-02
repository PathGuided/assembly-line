defmodule FactoryHarnessUiWeb.ThreadLive do
  @moduledoc """
  Main Slack-like Phoenix LiveView shell for Factory Harness UI.

  Routes:
  - `/`
  - `/workspaces/:workspace_id`
  - `/workspaces/:workspace_id/threads/:thread_id`
  """
  use FactoryHarnessUiWeb, :live_view

  alias FactoryHarnessUi.{
    ChatAttachments,
    CloudAuth,
    ContainerGenerator,
    Credentials,
    DesignArtifacts,
    Emojis,
    Epics,
    EvidenceArtifacts,
    LocalEnv,
    ModelCatalog,
    ModelFreshness,
    ModelPreferences,
    Models,
    PlannerSelection,
    ProfileImages,
    Reasoning,
    RunnerImages,
    Search,
    SpecFiles,
    ThreadKnowledge,
    Threads,
    Toolbox,
    UtilityModel,
    VisionAnalyzer,
    WorkspaceDocs,
    WorkspaceFiles,
    WorkspaceSecrets,
    Workspaces
  }

  alias FactoryHarnessUi.LocalSearch.{IndexManager, Settings}
  alias FactoryHarnessUi.Runtime.{ConversationRunner, DecisionRouter, PlannerTrace, SandboxPolicy}
  alias FactoryHarnessUi.Workspaces.Workspace
  alias FactoryHarnessUi.Sync.{Attachments, Connection, DocBridge, Events, Link, RunMirror}
  alias FactoryHarnessUi.Threads.{Compaction, Message, Proposal, Thread}

  alias FactoryHarnessUiWeb.WorkspaceShell

  alias FactoryHarnessUiWeb.ThreadLive.{
    Components,
    DesignStudio,
    EmojiComponents,
    EpicComponents,
    FileWork,
    Helpers,
    ModelComponents,
    RunThreadComponents,
    SearchComponents,
    SharedComponents,
    ThreadTypeComponents,
    WorkspaceReposComponents,
    WorkspaceSurfacesComponents
  }

  @impl true
  def mount(_params, session, socket) do
    profile_id =
      case session do
        %{"profile_id" => id} -> if ProfileImages.valid_id?(id), do: id, else: nil
        _ -> nil
      end

    socket =
      socket
      |> assign(:page_title, nil)
      |> assign(:github_user, %{authenticated: false, login: nil, source: nil})
      |> assign(:planning_clis, %{})
      |> assign(:credential_statuses, [])
      |> assign(:storage_description, "")
      |> assign(:editing_credential_provider, nil)
      |> assign(:credential_error, nil)
      |> assign(:workspaces, [])
      |> assign(:active_workspace, nil)
      |> assign(:cloud_account, CloudAuth.account())
      |> assign(:cloud_busy, false)
      |> assign(:shared_presence, %{})
      |> assign(:shared_status, :syncing)
      |> assign(:shared_queued, 0)
      |> assign(:shared_typing, %{})
      |> assign(:shared_reactions, %{})
      |> assign(:custom_emojis, [])
      |> assign(:custom_emoji_modal_open?, false)
      |> assign(:custom_emoji_shortcode, "")
      |> assign(:custom_emoji_error, nil)
      |> assign(:custom_emoji_notice, nil)
      |> allow_upload(:custom_emoji,
        accept: ~w(.png .jpg .jpeg .gif .webp),
        max_entries: 1,
        max_file_size: Emojis.max_bytes(),
        auto_upload: true
      )
      |> assign(:shared_attachments, [])
      |> assign(:shared_attachment_candidates, [])
      |> assign(:shared_last_typed_at, nil)
      |> assign(:shared_trace, [])
      |> assign(:shared_run_topic, nil)
      |> assign(:shared_run_key, nil)
      |> assign(:shared_run_control, nil)
      |> assign(:threads, [])
      |> assign(:archived_threads, [])
      |> assign(:show_archived_threads, false)
      |> assign(:show_finished_threads, false)
      |> assign(:unread_thread_ids, MapSet.new())
      |> assign(:unread_workspace_ids, MapSet.new())
      |> assign(:global_activity_items, [])
      |> assign(:global_needs_count, 0)
      |> assign(:activity_filter, "all")
      |> assign(:activity_workspace_id, nil)
      |> assign(:activity_selected_id, nil)
      |> assign(:activity_visible_items, [])
      |> assign(:activity_previews, %{})
      |> assign(:activity_quick_reply_sent, nil)
      |> assign(:unread_filter, false)
      |> assign(:thread_filter_menu_open?, false)
      |> assign(:profile_popover_open?, false)
      |> assign(:git_panel_open?, false)
      |> assign(:sidebar_git_changes, nil)
      |> assign(:editing_message_id, nil)
      |> assign(:editing_message_body, "")
      |> assign(:message_attachments, %{})
      |> assign(:staged_attachments, [])
      |> assign(:thread_compaction, nil)
      |> assign(:chat_thinking, nil)
      |> assign(:pending_model_fanout, %{})
      |> assign(:proactive_config, nil)
      |> assign(:proactive_drafts, [])
      |> assign(:proactive_runs, [])
      |> assign(:proactive_running?, false)
      |> assign(:workspace_secrets, [])
      |> assign(:repo_statuses, [])
      |> assign(:repo_feedback, nil)
      |> assign(:replacing_repo_path, nil)
      |> assign(:replace_repo_form, %{"new_path" => "", "retarget_threads" => "true"})
      |> assign(:replace_repo_error, nil)
      |> assign(:confirming_remove_path, nil)
      |> assign(:add_repo_input, "")
      |> assign(:add_repo_error, nil)
      |> assign(:thread_repo_status, nil)
      |> assign(:thread_repo_target, nil)
      |> assign(:thread_repo_error, nil)
      |> reset_workspace_documents()
      |> allow_upload(:chat_attachments,
        accept: :any,
        max_entries: 6,
        max_file_size: ChatAttachments.max_bytes(),
        auto_upload: true
      )
      |> assign(:active_thread, nil)
      |> assign(:messages, [])
      |> assign(:runs, [])
      |> assign(:latest_run, nil)
      |> assign(:verifications, [])
      |> assign(:verifications_by_id, %{})
      |> assign(:verifications_by_run_id, %{})
      |> assign(:latest_verification, nil)
      |> assign(:verification_active?, false)
      |> assign(:sidebar_verification_id, nil)
      |> assign(:verification_drawer_tab, :structured)
      |> assign(:verification_selected_gate_id, nil)
      |> assign(:verification_evidence_filter, "all")
      |> assign(:verification_visual_capture_id, nil)
      |> assign(:verification_coverage_file, nil)
      |> assign(:verification_plan_json, "")
      |> assign(:verification_plan_saved_json, "")
      |> assign(:verification_plan_error, nil)
      |> assign(:checkout_info, nil)
      |> assign(:spec_files, [])
      |> assign(:new_shared_note_revision, nil)
      |> assign(:spec_content, nil)
      |> assign(:spec_ready?, false)
      |> assign(:planner_active?, false)
      |> assign(:run_active?, false)
      |> assign(:view_mode, :thread)
      |> assign(:needs_filter, false)
      |> assign(:type_filter, "all")
      |> assign(:source_thread, nil)
      |> assign(:spawned_threads, [])
      |> DesignStudio.reset()
      |> assign(:design_package, nil)
      |> assign(:design_path_input, "")
      |> assign(:editing_design_path?, false)
      |> assign(:design_preview_screen_id, nil)
      |> assign(:design_preview_viewport, "1280")
      |> assign(:design_brief_open?, false)
      |> assign(:new_note_open?, false)
      |> assign(:new_note_name, "")
      |> assign(:new_note_error, nil)
      |> assign(:handoff_modal_open, false)
      |> assign(:handoff_target_type, "spec")
      |> assign(:handoff_form, %{})
      |> assign(:handoff_artifacts, [])
      |> assign(:handoff_error, nil)
      |> assign(:handoff_summary_dirty?, false)
      |> assign(:handoff_synthesis_status, :idle)
      |> assign(:handoff_utility_workspace, nil)
      |> assign(:handoff_synthesis_fallback_reason, nil)
      |> assign(:handoff_pending_summary, nil)
      |> assign(:handoff_synthesis_token, 0)
      |> assign(:epics, [])
      |> assign(:epic_rollups, [])
      |> assign(:epics_filter, "all")
      |> assign(:active_epic_view, nil)
      |> assign(:epic_tab, :status)
      |> assign(:selected_lineage_node_id, nil)
      |> assign(:editing_epic_goal?, false)
      |> assign(:epic_goal_input, "")
      |> assign(:attach_thread_menu_open?, false)
      |> assign(:unassigned_threads, [])
      |> assign(:new_epic_modal_open, false)
      |> assign(:new_epic_form, %{"title" => "", "slug" => "", "goal" => ""})
      |> assign(:new_epic_error, nil)
      |> assign(:epic_picker_open?, false)
      |> assign(:epic_picker_query, "")
      |> assign(:header_popover, nil)
      |> assign(:composer_roles_open?, false)
      |> assign(:lineage_chain, [])
      |> reset_spawn_epic_modal()
      |> assign(:inspector_handoff_id, nil)
      |> assign(:customizing_proposal, nil)
      |> assign(:pending_new_thread_epic_id, nil)
      |> assign(:drafting_pr_copy?, false)
      |> assign(:pr_draft_token, 0)
      |> assign(:show_workspace_modal, false)
      |> assign(:workspace_form, %{"name" => "", "repo_path" => ""})
      |> assign(:workspace_error, nil)
      |> assign(:new_thread_form, %{})
      |> assign(:new_thread_error, nil)
      |> assign(:composer_body, "")
      |> assign(:composer_mode, :plan)
      |> assign(:show_compact_models, false)
      |> assign(:sidebar_mode, nil)
      |> assign(:sidebar_file, nil)
      |> assign(:sidebar_run_id, nil)
      |> assign(:sidebar_message_id, nil)
      |> assign(:sidebar_planner_message_id, nil)
      |> assign(:planner_stream_entries, [])
      |> assign(:thread_reply_body, "")
      |> assign(:thread_reply_broadcast, false)
      |> assign(:open_reaction_picker_id, nil)
      |> assign(:pane_checkout_info, nil)
      |> assign(:url_run_id, nil)
      |> assign(:focus_run_on_open, false)
      |> assign(:focus_run_card_id, nil)
      |> assign(:auto_open_run_id, nil)
      |> assign(:auto_open_file, nil)
      |> assign(:pending_scroll_target, nil)
      |> assign(:browser_request, nil)
      |> assign(:search_scope, "all")
      |> assign(:search_preview, nil)
      |> assign(:repository_notice, nil)
      |> assign(:search_settings, false)
      |> assign(:search_query, "")
      |> assign(:search_results, [])
      |> assign(:search_selected_index, 0)
      |> assign(:search_action_menu_open, false)
      |> assign(:start_work_modal, nil)
      |> assign(:search_mode, :keyword)
      |> assign(:search_loading, false)
      |> assign(:search_loading_visible, false)
      |> assign(:search_loading_token, 0)
      |> assign(:search_error, nil)
      |> assign(:search_status, nil)
      |> assign(:search_token, 0)
      |> assign(:search_active_key, nil)
      |> assign(:search_timer, nil)
      |> assign(:search_submitted?, false)
      |> assign(:search_starting_status, nil)
      |> assign(:search_rerun_flags, %{indexing: false, model: false})
      |> assign(:search_pending_rerun, false)
      |> assign(:pr_form_location, :channel)
      |> assign(:builder_body, "")
      |> assign(:builder_mode, "follow_up")
      |> assign(:builder_error, nil)
      |> assign(:queued_follow_ups, [])
      |> assign(:now, DateTime.utc_now())
      |> assign(:editor_new?, false)
      |> assign(:editor_content, "")
      |> assign(:editor_saved_content, "")
      |> assign(:editor_revision, 0)
      |> assign(:editor_conflict, nil)
      |> assign(:pending_discard, nil)
      |> assign(:file_return_mode, nil)
      |> assign(:diff_data, nil)
      |> assign(:diff_run_id, nil)
      |> assign(:diff_error, nil)
      |> assign(:selected_diff_path, nil)
      |> assign(:pr_form_open, false)
      |> assign(:pr_form, %{"title" => "", "body" => ""})
      |> assign(:follow_up_form_open, false)
      |> assign(:follow_up_prompt, "")
      |> assign(:subscribed_workspace_id, nil)
      |> assign(:subscribed_thread_id, nil)
      |> assign(:synced_pr_workspace_ids, MapSet.new())
      |> assign(:live_working_ids, MapSet.new())
      |> assign(:planner_other_open?, false)
      |> assign(:planner_other_value, "")
      |> assign(:planner_other_error, nil)
      |> assign(:planner_other_location, nil)
      |> assign(:planner_other_previous, nil)
      |> assign(:preferred_models, ModelPreferences.list())
      |> assign(:models_search, "")
      |> assign(:models_filter, "all")
      |> assign(:accounts_selected_id, "key:openrouter")
      |> assign(:accounts_filter, "all")
      |> assign(:accounts_scan, :idle)
      |> reset_quick_start()
      |> assign(:models_tab, "roles")
      |> assign(:models_picker_role, nil)
      |> assign(:models_picker_search, "")
      |> assign(:models_saved_role, nil)
      |> assign(:models_system_roles_open?, false)
      |> assign(:open_role, nil)
      |> assign(:control_view, "preferred")
      |> assign(:control_search, "")
      |> assign(:clamp_notice, nil)
      |> assign(:model_catalog_subscribed, false)
      |> assign(:profile_id, profile_id)
      |> assign(:profile_image_versions, %{})
      |> assign(:profile_image_viewer_error, false)
      |> assign(:profile_image_subscribed, false)
      |> subscribe_profile_images()
      |> subscribe_model_catalog()
      |> subscribe_model_preferences()
      |> refresh_local_accounts()

    if connected?(socket) do
      Process.send_after(self(), :clock_tick, 1_000)
      CloudAuth.subscribe()
      Threads.subscribe_activity()

      try do
        Search.subscribe()
        IndexManager.subscribe()
        Settings.subscribe()
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end
    end

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    previous_workspace_id = socket.assigns.active_workspace && socket.assigns.active_workspace.id
    workspaces = Workspaces.list_workspaces()
    accounts_route? = socket.assigns.live_action == :accounts

    socket =
      cond do
        accounts_route? and params["connection"] == "cloud" ->
          assign(socket,
            accounts_selected_id: "cloud:account",
            accounts_filter: "all",
            editing_credential_provider: nil,
            credential_error: nil
          )

        accounts_route? and params["connection"] == "profile" ->
          assign(socket,
            accounts_selected_id: "profile:image",
            accounts_filter: "all",
            editing_credential_provider: nil,
            credential_error: nil
          )

        true ->
          socket
      end

    models_route? = socket.assigns.live_action == :models
    epics_route? = socket.assigns.live_action == :epics
    epic_route? = socket.assigns.live_action == :epic
    general_route? = socket.assigns.live_action == :general
    environment_route? = socket.assigns.live_action == :environment
    repositories_route? = socket.assigns.live_action == :repositories
    handoff_id = socket.assigns.inspector_handoff_id
    keep_files = socket.assigns[:keep_files_on_thread_delete] == true

    socket =
      socket
      |> reset_model_control()
      |> assign(:keep_files_on_thread_delete, false)
      |> assign(:inspector_handoff_id, nil)
      |> assign(:customizing_proposal, nil)
      |> assign(:pending_new_thread_epic_id, nil)

    case workspaces do
      [] ->
        socket =
          socket
          |> reset_spawn_epic_modal()
          |> unsubscribe_all()
          |> assign(
            :page_title,
            cond do
              accounts_route? -> "Accounts & credentials"
              models_route? -> "Models"
              true -> "Welcome"
            end
          )
          |> assign(
            :view_mode,
            cond do
              accounts_route? -> :accounts
              models_route? -> :models
              true -> :thread
            end
          )
          |> assign(:workspaces, [])
          |> reset_workspace_documents()
          |> reset_chat_draft()
          |> assign(:active_workspace, nil)
          |> assign(:threads, [])
          |> assign(:active_thread, nil)
          |> assign(:messages, [])
          |> assign(:runs, [])
          |> assign(:latest_run, nil)
          |> assign(:checkout_info, nil)
          |> assign(:spec_files, [])
          |> assign(:spec_content, nil)
          |> assign(:spec_ready?, false)
          |> assign(:planner_active?, false)
          |> assign(:run_active?, false)
          |> assign(:sidebar_mode, nil)
          |> assign(:pr_form_open, false)

        socket =
          if previous_workspace_id != nil do
            socket |> reset_search_for_workspace_change() |> reset_quick_start()
          else
            socket
          end

        socket = refresh_profile_images(socket)

        {:noreply, socket}

      workspaces ->
        workspace = select_workspace(workspaces, params["workspace_id"])

        socket =
          if previous_workspace_id != nil and previous_workspace_id != workspace.id do
            socket
            |> reset_search_for_workspace_change()
            |> reset_workspace_documents()
            |> reset_quick_start()
          else
            socket
          end

        if connected?(socket) and workspace.id != previous_workspace_id,
          do: IndexManager.prioritize(workspace.id)

        socket =
          socket
          |> assign(
            :quick_start_repo,
            socket.assigns.quick_start_repo || List.first(workspace.repo_paths)
          )
          |> sync_workspace_subscription(workspace.id)

        general_thread =
          if general_route? do
            case Threads.ensure_general_thread(workspace) do
              {:ok, t} -> t
              _ -> nil
            end
          else
            nil
          end

        threads = Threads.list_threads(workspace.id)
        archived_threads = Threads.list_threads(workspace.id, archived: :archived)
        epics = Epics.list_epics(workspace.id)
        epic_rollups = Epics.list_epics_with_rollups(workspace.id)
        previous_sidebar_mode = socket.assigns.sidebar_mode

        thread =
          cond do
            epics_route? or epic_route? or environment_route? or repositories_route? ->
              nil

            general_route? ->
              general_thread

            models_route? ->
              case params["thread_id"] do
                nil ->
                  case socket.assigns.active_thread do
                    %Thread{workspace_id: ws_id} = active when ws_id == workspace.id -> active
                    _ -> nil
                  end

                _id ->
                  select_thread(threads, archived_threads, params["thread_id"])
              end

            true ->
              select_thread(threads, archived_threads, params["thread_id"])
          end

        prev_thread_id = socket.assigns.active_thread && socket.assigns.active_thread.id
        next_thread_id = thread && thread.id
        thread_changed? = prev_thread_id != next_thread_id
        socket = if thread_changed?, do: reset_chat_draft(socket), else: socket

        {view_mode, active_epic_view, epic_tab, epic_not_found?} =
          cond do
            accounts_route? ->
              {:accounts, nil, :status, false}

            models_route? ->
              {:models, nil, :status, false}

            environment_route? ->
              {:environment, nil, :status, false}

            repositories_route? ->
              {:repositories, nil, :status, false}

            epics_route? ->
              {:epics, nil, :status, false}

            epic_route? ->
              case Epics.get_epic_by_slug(workspace.id, params["epic_slug"] || "") do
                nil ->
                  {:epics, nil, :status, true}

                epic ->
                  tab = parse_epic_tab(params["tab"], socket.assigns.epic_tab)
                  {:epic, Epics.build_epic_view(epic), tab, false}
              end

            keep_files and workspace.id == previous_workspace_id and is_nil(params["thread_id"]) ->
              {:files, nil, :status, false}

            socket.assigns.live_action == :workspace and params["view"] == "files" ->
              {:files, nil, :status, false}

            socket.assigns.live_action == :workspace and params["view"] == "changes" ->
              {:changes, nil, :status, false}

            socket.assigns.live_action == :workspace and params["view"] == "new-thread" ->
              {:new_thread, nil, :status, false}

            socket.assigns.live_action == :workspace and params["view"] == "search" ->
              {:search, nil, :status, false}

            true ->
              {:thread, nil, :status, false}
          end

        socket =
          if view_mode == :files and socket.assigns.live_action == :workspace and
               params["view"] == "files" do
            assign(socket, :browser_request, %{mode: :files, target: nil, token: make_ref()})
          else
            socket
          end

        socket =
          if view_mode == :search and socket.assigns.live_action == :workspace and
               params["view"] == "search" do
            IndexManager.prioritize(workspace.id)
            Search.reindex_workspace(workspace.id)

            socket
            |> assign(:search_status, Search.status())
            |> assign(:search_error, nil)
          else
            socket
          end

        socket =
          socket
          |> assign(:workspaces, workspaces)
          |> assign(:active_workspace, workspace)
          |> assign(:custom_emojis, Emojis.list_custom_emojis(workspace.id))
          |> assign(:threads, threads)
          |> assign(:archived_threads, archived_threads)
          |> load_workspace_documents(workspace, thread, view_mode)
          |> maybe_assign_env_tab(view_mode, params["tab"])
          |> maybe_assign_models_params(view_mode, params)
          |> maybe_assign_repositories_state(
            workspace,
            view_mode,
            socket.assigns.view_mode,
            previous_workspace_id,
            params
          )
          |> assign(:workspace_secrets, WorkspaceSecrets.list(workspace))
          |> assign(:epics, epics)
          |> assign(:epic_rollups, epic_rollups)
          |> assign(:active_epic_view, active_epic_view)
          |> assign(:epic_tab, epic_tab)
          |> assign(:editing_epic_goal?, false)
          |> assign(:attach_thread_menu_open?, false)
          |> assign(:epic_picker_open?, false)
          |> assign(:epic_picker_query, "")
          |> assign(:header_popover, nil)
          |> assign(:composer_roles_open?, false)
          |> assign(
            :unassigned_threads,
            if(view_mode == :epic, do: Epics.list_unassigned_threads(workspace.id), else: [])
          )
          |> assign(:live_working_ids, compute_live_working_ids(threads))
          |> assign(:view_mode, view_mode)
          |> assign(:thread_filter_menu_open?, false)
          |> assign(:profile_popover_open?, false)
          |> refresh_unread_and_global_counts(workspace.id)
          |> then(fn s ->
            if view_mode != :epic do
              assign(s, :selected_lineage_node_id, nil)
            else
              s
            end
          end)
          |> then(fn s ->
            if epic_not_found? do
              put_flash(s, :error, "Epic not found.")
            else
              s
            end
          end)
          |> maybe_sync_workspace_prs(workspace, threads)

        socket =
          case thread do
            nil ->
              socket
              |> unsubscribe_thread()
              |> assign(
                :page_title,
                cond do
                  accounts_route? -> "Accounts & credentials"
                  models_route? -> "Models"
                  view_mode == :repositories -> "Repositories"
                  view_mode == :files -> "Files"
                  view_mode == :epics -> "Epics"
                  view_mode == :epic and active_epic_view != nil -> active_epic_view.epic.title
                  true -> workspace.name
                end
              )
              |> assign(:active_thread, nil)
              |> assign(:thread_repo_status, nil)
              |> assign(:thread_repo_target, nil)
              |> assign(:thread_repo_error, nil)
              |> assign(:source_thread, nil)
              |> assign(:spawned_threads, [])
              |> assign(:lineage_chain, [])
              |> DesignStudio.reset()
              |> assign(:design_package, nil)
              |> assign(:design_path_input, "")
              |> assign(:editing_design_path?, false)
              |> reset_handoff_modal()
              |> reset_pr_draft()
              |> assign(:messages, [])
              |> assign(:runs, [])
              |> assign(:latest_run, nil)
              |> assign(:verifications, [])
              |> refresh_sidebar_git_changes()
              |> assign(:verifications_by_id, %{})
              |> assign(:verifications_by_run_id, %{})
              |> assign(:latest_verification, nil)
              |> assign(:verification_active?, false)
              |> assign(:sidebar_verification_id, nil)
              |> assign(:verification_drawer_tab, :structured)
              |> assign(:verification_plan_json, "")
              |> assign(:verification_plan_saved_json, "")
              |> assign(:verification_plan_error, nil)
              |> assign(:checkout_info, nil)
              |> assign(:spec_files, [])
              |> assign(:spec_content, nil)
              |> assign(:spec_ready?, false)
              |> assign(:planner_active?, false)
              |> assign(:run_active?, false)
              |> assign(:sidebar_mode, nil)
              |> assign(:sidebar_planner_message_id, nil)
              |> assign(:planner_stream_entries, [])
              |> assign(:pr_form_open, false)
              |> assign(:follow_up_form_open, false)
              |> assign(:follow_up_prompt, "")
              |> assign(:auto_open_file, nil)
              |> assign(:pending_scroll_target, nil)
              |> then(fn s ->
                if s.assigns.editor_content != "" or s.assigns.editor_saved_content != "" or
                     s.assigns.editor_new? or is_binary(s.assigns.sidebar_file) do
                  s
                  |> assign(:sidebar_file, nil)
                  |> assign(:editor_new?, false)
                  |> assign(:editor_content, "")
                  |> assign(:editor_saved_content, "")
                  |> assign(:editor_conflict, nil)
                  |> assign(:pending_discard, nil)
                  |> assign(:file_return_mode, nil)
                  |> assign(:editor_revision, s.assigns.editor_revision + 1)
                else
                  s
                end
              end)

            %Thread{} = t ->
              socket = sync_thread_subscription(socket, t.id)

              had_file_buffer? =
                is_binary(socket.assigns.sidebar_file) or
                  socket.assigns.sidebar_mode in [:file_view, :file_edit] or
                  socket.assigns.editor_new? or socket.assigns.editor_content != "" or
                  socket.assigns.editor_saved_content != "" or
                  socket.assigns.editor_conflict != nil

              socket =
                cond do
                  accounts_route? and previous_sidebar_mode == :run_thread ->
                    socket
                    |> assign(:pr_form_open, false)
                    |> assign(:pr_form_location, :channel)

                  accounts_route? or thread_changed? or models_route? ->
                    socket
                    |> assign(:sidebar_mode, nil)
                    |> assign(:sidebar_run_id, nil)
                    |> assign(:sidebar_planner_message_id, nil)
                    |> assign(:planner_stream_entries, [])
                    |> assign(:pane_checkout_info, nil)
                    |> assign(:pr_form_open, false)
                    |> assign(:pr_form_location, :channel)
                    |> assign(:follow_up_form_open, false)
                    |> assign(:follow_up_prompt, "")
                    |> assign(:show_compact_models, false)
                    |> then(fn s ->
                      if previous_sidebar_mode == :run_thread and
                           (accounts_route? or models_route?) do
                        # Opening Models or Accounts from a Run Thread resets the file buffer.
                        s
                        |> assign(:sidebar_file, nil)
                        |> assign(:editor_new?, false)
                        |> assign(:editor_content, "")
                        |> assign(:editor_saved_content, "")
                        |> assign(:editor_conflict, nil)
                        |> assign(:pending_discard, nil)
                        |> assign(:file_return_mode, nil)
                        |> assign(:diff_data, nil)
                        |> assign(:diff_run_id, nil)
                        |> assign(:diff_error, nil)
                        |> assign(:selected_diff_path, nil)
                        |> assign(
                          :editor_revision,
                          if(had_file_buffer?,
                            do: s.assigns.editor_revision + 1,
                            else: s.assigns.editor_revision
                          )
                        )
                      else
                        s
                        |> assign(:sidebar_file, nil)
                        |> assign(:editor_new?, false)
                        |> assign(:editor_content, "")
                        |> assign(:editor_saved_content, "")
                        |> assign(:editor_conflict, nil)
                        |> assign(:pending_discard, nil)
                        |> assign(:file_return_mode, nil)
                        |> assign(:diff_data, nil)
                        |> assign(:diff_run_id, nil)
                        |> assign(:diff_error, nil)
                        |> assign(:selected_diff_path, nil)
                        |> assign(:design_preview_screen_id, nil)
                        |> assign(:design_brief_open?, false)
                        |> assign(:sidebar_verification_id, nil)
                        |> assign(:verification_drawer_tab, :structured)
                        |> assign(:verification_plan_json, "")
                        |> assign(:verification_plan_saved_json, "")
                        |> assign(:verification_plan_error, nil)
                        |> assign(:editing_design_path?, false)
                        |> assign(:new_note_open?, false)
                        |> assign(:new_note_name, "")
                        |> assign(:new_note_error, nil)
                        |> reset_handoff_modal()
                        |> reset_pr_draft()
                        |> assign(
                          :editor_revision,
                          if(had_file_buffer?,
                            do: s.assigns.editor_revision + 1,
                            else: s.assigns.editor_revision
                          )
                        )
                        |> assign(
                          :composer_body,
                          if(accounts_route?, do: "", else: s.assigns.composer_body)
                        )
                      end
                    end)

                  true ->
                    socket
                end

              socket = if thread_changed?, do: DesignStudio.reset(socket), else: socket
              socket = load_thread_details(socket, t.id, reset_composer_mode?: thread_changed?)
              socket = sync_shared_focus(socket, workspace, t, previous_workspace_id)

              socket =
                case parse_int(params["revision"]) do
                  id when t.thread_type == "design" and id in 1..9_223_372_036_854_775_807 ->
                    assign(socket, design_stage: true, design_revision: id)

                  _ ->
                    socket
                end

              socket = apply_run_param(socket, params["run"], t, accounts_route?, models_route?)
              socket = maybe_open_auto_file(socket, t)
              socket = maybe_scroll_to_pending_target(socket, t)

              cond do
                accounts_route? ->
                  assign(socket, :page_title, "Accounts & credentials")

                models_route? ->
                  assign(socket, :page_title, "Models")

                true ->
                  socket
              end
          end

        socket =
          if thread_changed? or view_mode != :thread,
            do: reset_spawn_epic_modal(socket),
            else: socket

        socket =
          if view_mode == :accounts or is_nil(socket.assigns.active_thread) do
            refresh_profile_images(socket)
          else
            socket
          end

        cond do
          view_mode == :new_thread ->
            handle_event("start_new_thread", %{}, socket)

          view_mode == :changes ->
            {:noreply, show_workspace_view(socket, :changes, nil)}

          view_mode == :thread and is_integer(handoff_id) and handoff_id == next_thread_id ->
            handle_event("open_handoff_modal", %{"target" => "spec"}, socket)

          true ->
            {:noreply, socket}
        end
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:primary_cta, Helpers.primary_cta_slot(assigns))
      |> assign(:latest_result_id, Helpers.latest_result_id(assigns.latest_run, assigns.messages))
      |> assign(:channel_feed, Helpers.channel_feed(assigns.messages, assigns.runs))
      |> assign(:sidebar_run, Enum.find(assigns.runs, &(&1.id == assigns.sidebar_run_id)))
      |> assign(
        :channel_pr_form_open,
        assigns.pr_form_open and assigns.pr_form_location == :channel
      )
      |> assign(
        :banner_pr_form_open,
        assigns.pr_form_open and assigns.pr_form_location == :banner
      )
      |> assign(
        :verification_pr_form_open,
        assigns.pr_form_open and assigns.pr_form_location == :verification
      )
      |> assign(
        :sidebar_verification,
        Map.get(assigns.verifications_by_id, assigns.sidebar_verification_id)
      )
      |> assign(:utility_model_label, utility_model_label(assigns.active_workspace))

    ~H"""
    <%= if @workspaces == [] do %>
      <Components.flash_notices flash={@flash} />
      <%= if @view_mode == :accounts do %>
        <div class="flex h-screen w-screen flex-col overflow-hidden bg-white">
          <Components.accounts_view
            github_user={@github_user}
            planning_clis={@planning_clis}
            credential_statuses={@credential_statuses}
            storage_description={@storage_description}
            editing_credential_provider={@editing_credential_provider}
            credential_error={@credential_error}
            primary_cta={@primary_cta}
            cloud_account={@cloud_account}
            cloud_workspaces={@workspaces}
            cloud_busy={@cloud_busy}
            selected_id={@accounts_selected_id}
            filter={@accounts_filter}
            models_path={nil}
            scan={@accounts_scan}
            back_label="Back to setup"
            model_catalog={@model_catalog}
            profile_version={Map.get(@profile_image_versions, @profile_id)}
            profile_display_name={current_user_author(assigns)}
            profile_editable={not is_nil(@profile_id)}
            profile_viewer_error={@profile_image_viewer_error}
          />
        </div>
      <% else %>
        <Components.empty_workspace_onboarding
          github_user={@github_user}
          workspace_form={@workspace_form}
          workspace_error={@workspace_error}
          credential_statuses={@credential_statuses}
        />
      <% end %>
    <% else %>
      <% freshness_count =
        length(ModelFreshness.analyze(@preferred_models, @workspaces, @model_catalog)) %>
      <% shell_active_nav =
        case @view_mode do
          mode when mode in [:files, :architecture, :changes] -> :files
          :models -> :models
          :accounts -> :accounts
          :environment -> :environment
          :repositories -> :settings
          :activity -> :activity
          _ -> :threads
        end %>
      <% mobile_threads =
        @threads
        |> Enum.reject(&Helpers.general_thread?/1)
        |> Enum.reject(&Helpers.finished_thread?/1) %>
      <% mobile_finished_threads =
        @threads
        |> Enum.reject(&Helpers.general_thread?/1)
        |> Enum.filter(&Helpers.finished_thread?/1) %>
      <% close_mobile_drawer =
        JS.add_class("hidden", to: "#thread-live-shell-mobile-drawer")
        |> JS.set_attribute({"aria-expanded", "false"},
          to: "#thread-live-shell-mobile-menu-btn"
        ) %>
      <WorkspaceShell.workspace_shell
        id="thread-live-shell"
        hook="MessageScroller"
        file_dirty={to_string(assigns.editor_content != assigns.editor_saved_content)}
        workspaces={@workspaces}
        workspace={@active_workspace}
        active_nav={shell_active_nav}
        patch_navigation?={true}
        on_add_workspace="open_workspace_modal"
        on_open_search="open_search"
        on_open_files="open_workspace_view"
        on_open_activity="open_activity"
        settings_path={
          if @active_workspace,
            do: Helpers.models_path(@active_workspace, @active_thread),
            else: ~p"/models"
        }
        accounts_path={
          if @active_workspace,
            do: ~p"/accounts?workspace_id=#{@active_workspace.id}",
            else: ~p"/accounts"
        }
        freshness_count={freshness_count}
        global_needs_count={@global_needs_count}
        unread_workspace_ids={@unread_workspace_ids}
        search_active?={@view_mode == :search}
        provider_usage={@provider_usage}
      >
        <:rail_profile>
          <Components.rail_profile_menu
            github_user={@github_user}
            cloud_account={@cloud_account}
            active_workspace={@active_workspace}
            active_thread={@active_thread}
            profile_popover_open?={@profile_popover_open?}
            profile_version={Map.get(@profile_image_versions, @profile_id)}
          />
        </:rail_profile>

        <:sidebar>
          <%= cond do %>
            <% @view_mode in [:models, :accounts, :environment, :repositories] -> %>
              <Components.settings_sidebar
                workspace={@active_workspace}
                active_thread={@active_thread}
                github_user={@github_user}
                view_mode={@view_mode}
                preferred_models={@preferred_models}
                freshness_count={freshness_count}
              />
            <% @view_mode == :activity -> %>
              <Components.activity_sidebar
                workspace={@active_workspace}
                workspaces={@workspaces}
                active_thread={@active_thread}
                activity_items={@global_activity_items}
                unread_thread_ids={@unread_thread_ids}
                live_working_ids={@live_working_ids}
                filter={@activity_filter}
                workspace_filter_id={@activity_workspace_id}
              />
            <% true -> %>
              <Components.thread_sidebar
                workspace={@active_workspace}
                threads={@threads}
                archived_threads={@archived_threads}
                show_archived_threads={@show_archived_threads}
                show_finished_threads={@show_finished_threads}
                active_thread={@active_thread}
                live_working_ids={@live_working_ids}
                unread_thread_ids={@unread_thread_ids}
                view_mode={@view_mode}
                needs_filter={@needs_filter}
                unread_filter={@unread_filter}
                type_filter={@type_filter}
                thread_filter_menu_open?={@thread_filter_menu_open?}
                epics_count={length(@epics)}
                epic_rollups={@epic_rollups}
                active_epic_slug={@active_epic_view && @active_epic_view.epic.slug}
                git_panel_open?={@git_panel_open?}
                sidebar_git_changes={@sidebar_git_changes}
                sidebar_mode={@sidebar_mode}
                selected_diff_path={@selected_diff_path}
              />
          <% end %>

          <Components.separator
            id="left-sidebar-separator"
            label="Resize left sidebar"
            controls="left-sidebar"
            side="left"
          />
        </:sidebar>

        <:mobile_drawer_extra :if={@active_workspace}>
          <section class="space-y-4">
            <div>
              <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                Channels
              </div>
              <div class="space-y-1">
                <.link
                  patch={~p"/workspaces/#{@active_workspace.id}/general"}
                  phx-click={close_mobile_drawer}
                  class="flex min-h-[40px] items-center justify-between rounded-[8px] px-3 text-[14px] text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                >
                  <span><span class="mr-1.5 font-mono text-chrome-muted">#</span>general</span>
                  <span class="font-mono text-[11px] text-chrome-muted">Plan</span>
                </.link>
                <.link
                  patch={~p"/workspaces/#{@active_workspace.id}/epics"}
                  phx-click={close_mobile_drawer}
                  class="flex min-h-[40px] items-center justify-between rounded-[8px] px-3 text-[14px] text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                >
                  <span>Epics</span>
                  <span class="font-mono text-[11px] text-chrome-muted">{length(@epics)}</span>
                </.link>
                <.link
                  id="mobile-drawer-repositories-link"
                  patch={~p"/workspaces/#{@active_workspace.id}/repositories"}
                  phx-click={close_mobile_drawer}
                  class="flex min-h-[40px] items-center justify-between rounded-[8px] px-3 text-[14px] text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                >
                  <span>Repositories</span>
                  <span class="font-mono text-[11px] text-chrome-muted">
                    {length(@active_workspace.repo_paths)}
                  </span>
                </.link>
                <button
                  type="button"
                  phx-click={
                    JS.push("open_activity")
                    |> JS.add_class("hidden", to: "#thread-live-shell-mobile-drawer")
                    |> JS.set_attribute({"aria-expanded", "false"},
                      to: "#thread-live-shell-mobile-menu-btn"
                    )
                  }
                  class="flex min-h-[40px] w-full cursor-pointer items-center justify-between rounded-[8px] px-3 text-left text-[14px] text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                >
                  <span>Global Activity</span>
                  <span
                    :if={@global_needs_count > 0}
                    class="rounded-pill bg-waypoint px-1.5 py-0.5 font-mono text-[10.5px] font-bold text-white"
                  >
                    {@global_needs_count}
                  </span>
                </button>
              </div>
            </div>

            <div :if={mobile_threads != []}>
              <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                Active threads ({length(mobile_threads)})
              </div>
              <div class="space-y-1">
                <.link
                  :for={t <- mobile_threads}
                  patch={~p"/workspaces/#{@active_workspace.id}/threads/#{t.id}"}
                  phx-click={close_mobile_drawer}
                  class={[
                    "flex min-h-[40px] items-center truncate rounded-[8px] px-3 text-[14px] transition-colors",
                    @active_thread && @active_thread.id == t.id && @view_mode == :thread &&
                      "bg-chrome-active-bg font-semibold text-chrome-active-fg",
                    !(@active_thread && @active_thread.id == t.id && @view_mode == :thread) &&
                      "text-chrome-ink/90 hover:bg-white/[0.08] hover:text-white"
                  ]}
                >
                  <span class="mr-1.5 font-mono text-[12px] opacity-65">#</span>
                  <span class="truncate">{t.slug || t.title}</span>
                </.link>
              </div>
            </div>

            <div :if={mobile_finished_threads != []}>
              <div class="mb-1.5 px-2 text-[11px] font-semibold uppercase tracking-wide text-chrome-muted">
                Finished ({length(mobile_finished_threads)})
              </div>
              <div class="space-y-1">
                <.link
                  :for={t <- mobile_finished_threads}
                  patch={~p"/workspaces/#{@active_workspace.id}/threads/#{t.id}"}
                  phx-click={close_mobile_drawer}
                  title={"#{t.slug || t.title} · #{Helpers.status_label(t.status)}"}
                  aria-label={"#{t.slug || t.title} (#{Helpers.status_label(t.status)})"}
                  class={[
                    "flex min-h-[40px] items-center truncate rounded-[8px] px-3 text-[13.5px] transition-colors",
                    @active_thread && @active_thread.id == t.id && @view_mode == :thread &&
                      "bg-chrome-active-bg font-semibold text-chrome-active-fg",
                    !(@active_thread && @active_thread.id == t.id && @view_mode == :thread) &&
                      "text-chrome-muted hover:bg-white/[0.08] hover:text-white"
                  ]}
                >
                  <span class="mr-1.5 font-mono text-[12px] opacity-70" aria-hidden="true">
                    {if t.status == "merged", do: "✓", else: "#"}
                  </span>
                  <span class="truncate">{t.slug || t.title}</span>
                </.link>
              </div>
            </div>
          </section>
        </:mobile_drawer_extra>

        <main class="@container flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white">
          <Components.flash_notices flash={@flash} />
          <%= cond do %>
            <% @view_mode == :activity -> %>
              <Components.activity_view
                activity_items={@global_activity_items}
                unread_thread_ids={@unread_thread_ids}
                live_working_ids={@live_working_ids}
                active_workspace={@active_workspace}
                filter={@activity_filter}
                workspace_filter_id={@activity_workspace_id}
                visible={@activity_visible_items}
                selected_id={@activity_selected_id}
                previews={@activity_previews}
                quick_reply_sent={@activity_quick_reply_sent}
                now={@now}
              />
            <% @view_mode == :accounts -> %>
              <Components.accounts_view
                github_user={@github_user}
                planning_clis={@planning_clis}
                credential_statuses={@credential_statuses}
                storage_description={@storage_description}
                editing_credential_provider={@editing_credential_provider}
                credential_error={@credential_error}
                primary_cta={@primary_cta}
                cloud_account={@cloud_account}
                cloud_workspaces={@workspaces}
                cloud_busy={@cloud_busy}
                selected_id={@accounts_selected_id}
                filter={@accounts_filter}
                models_path={Helpers.models_path(@active_workspace, @active_thread)}
                scan={@accounts_scan}
                back_label="Back"
                model_catalog={@model_catalog}
                profile_version={Map.get(@profile_image_versions, @profile_id)}
                profile_display_name={current_user_author(assigns)}
                profile_editable={not is_nil(@profile_id)}
                profile_viewer_error={@profile_image_viewer_error}
              />
            <% @view_mode == :new_thread -> %>
              <Components.new_thread_form
                workspace={@active_workspace}
                new_thread_form={@new_thread_form}
                new_thread_error={@new_thread_error}
                has_existing_threads={@threads != []}
                primary_cta={@primary_cta}
                model_catalog={@model_catalog}
                planner_other_open?={@planner_other_open?}
                planner_other_value={@planner_other_value}
                planner_other_error={@planner_other_error}
                planner_other_location={@planner_other_location}
              />
            <% @view_mode == :repositories -> %>
              <WorkspaceReposComponents.workspace_repositories_view
                workspace={@active_workspace}
                repo_statuses={@repo_statuses}
                repo_feedback={@repo_feedback}
                replacing_repo_path={@replacing_repo_path}
                replace_repo_form={@replace_repo_form}
                replace_repo_error={@replace_repo_error}
                confirming_remove_path={@confirming_remove_path}
                add_repo_input={@add_repo_input}
                add_repo_error={@add_repo_error}
              />
            <% @view_mode == :environment -> %>
              <WorkspaceSurfacesComponents.workspace_environment_view
                workspace={@active_workspace}
                env_tab={@workspace_env_tab}
                env_refine_open={@workspace_env_refine_open}
                env_preview_format={@workspace_env_preview_format}
                env_status_label={@workspace_env_status_label}
                sandbox_status_label={@workspace_sandbox_status_label}
                containerfile_content={@workspace_container_draft || @workspace_containerfile}
                container_revision={@workspace_container_revision}
                sandbox_draft={@workspace_sandbox_draft}
                env_refine_error={@workspace_env_refine_error}
                container_prompt={@workspace_container_prompt}
                container_proposal={@workspace_container_proposal}
                container_undo_available={not is_nil(@workspace_container_undo)}
                container_build_status={@workspace_container_build_status}
                container_build_log={@workspace_container_build_log}
                cloud_runner_orgs={runner_images_orgs(@cloud_account)}
                cloud_user_id={get_in(@cloud_account, ["user", "id"])}
                workspace_secrets={@workspace_secrets}
              />
            <% @view_mode == :models -> %>
              <ModelComponents.models_page
                workspace={@active_workspace}
                workspaces={@workspaces}
                model_catalog={@model_catalog}
                preferred_models={@preferred_models}
                credential_statuses={@credential_statuses}
                search={@models_search}
                models_filter={@models_filter}
                models_tab={@models_tab}
                models_picker_role={@models_picker_role}
                models_picker_search={@models_picker_search}
                models_saved_role={@models_saved_role}
                system_roles_open?={@models_system_roles_open?}
                primary_cta={@primary_cta}
                planner_other_open?={@planner_other_open?}
                planner_other_value={@planner_other_value}
                planner_other_error={@planner_other_error}
                planner_other_location={@planner_other_location}
              />
            <% @view_mode == :epics -> %>
              <EpicComponents.epics_index_view
                workspace={@active_workspace}
                epic_rollups={@epic_rollups}
                filter={@epics_filter}
                primary_cta={@primary_cta}
              />
            <% @view_mode == :epic and @active_epic_view != nil -> %>
              <EpicComponents.epic_detail_view
                workspace={@active_workspace}
                epic_view={@active_epic_view}
                tab={@epic_tab}
                selected_node_id={@selected_lineage_node_id}
                editing_goal?={@editing_epic_goal?}
                goal_input={@epic_goal_input}
                attach_menu_open?={@attach_thread_menu_open?}
                unassigned_threads={@unassigned_threads}
                primary_cta={@primary_cta}
              />
            <% @view_mode in [:files, :architecture, :changes] -> %>
              <.live_component
                module={FactoryHarnessUiWeb.ThreadLive.WorkspaceBrowser}
                id={"workspace-files-#{@active_workspace.id}"}
                workspace={@active_workspace}
                request={@browser_request}
              />
            <% @view_mode == :search -> %>
              <SearchComponents.search_view
                settings={@search_settings}
                scope={@search_scope}
                preview={@search_preview}
                repository_notice={@repository_notice}
                workspace={@active_workspace}
                query={@search_query}
                results={@search_results}
                selected_index={@search_selected_index}
                action_menu_open={@search_action_menu_open}
                mode={@search_mode}
                loading={@search_loading}
                loading_visible={@search_loading_visible}
                error={@search_error}
                status={@search_status}
                now={@now}
              />
            <% @active_thread == nil -> %>
              <Components.empty_threads_state
                workspace={@active_workspace}
                primary_cta={@primary_cta}
                model_catalog={@model_catalog}
                quick_start_type={@quick_start_type}
                quick_start_prompt={@quick_start_prompt}
                quick_start_repo={@quick_start_repo}
                quick_start_error={@quick_start_error}
              />
            <% true -> %>
              <% shared_linked? =
                @active_workspace.sync_mode == "linked" and not is_nil(@cloud_account) %>
              <% shared_people =
                if shared_linked?,
                  do: viewing_teammates(@shared_presence, @active_thread, @cloud_account),
                  else: [] %>
              <%= cond do %>
                <% Helpers.research_thread?(@active_thread) -> %>
                  <ThreadTypeComponents.research_header
                    thread={@active_thread}
                    source_thread={@source_thread}
                    spawned_threads={@spawned_threads}
                    spec_files={@spec_files}
                    sidebar_mode={@sidebar_mode}
                    sidebar_file={@sidebar_file}
                    planner_active?={@planner_active?}
                    primary_cta={@primary_cta}
                    epics={@epics}
                    epic_picker_open?={@epic_picker_open?}
                    epic_picker_query={@epic_picker_query}
                    lineage_chain={@lineage_chain}
                    header_popover={@header_popover}
                    shared_linked?={shared_linked?}
                    shared_people={shared_people}
                    shared_status={@shared_status}
                    shared_queued={@shared_queued}
                    shared_policy={@active_workspace.org_policy || %{}}
                    proactive_pending_count={length(@proactive_drafts)}
                    proactive_enabled?={(@proactive_config && @proactive_config.enabled) || false}
                  />
                <% Helpers.design_thread?(@active_thread) -> %>
                  <ThreadTypeComponents.design_header
                    thread={@active_thread}
                    source_thread={@source_thread}
                    spawned_threads={@spawned_threads}
                    spec_files={@spec_files}
                    design_package={@design_package}
                    systems={@design_systems}
                    system={@design_system}
                    expanded={@design_stage}
                    audit={@design_audit}
                    readiness_open?={@design_readiness}
                    undo={@design_undo}
                    design_path_input={@design_path_input}
                    editing_design_path?={@editing_design_path?}
                    sidebar_mode={@sidebar_mode}
                    sidebar_file={@sidebar_file}
                    planner_active?={@planner_active?}
                    primary_cta={@primary_cta}
                    epics={@epics}
                    epic_picker_open?={@epic_picker_open?}
                    epic_picker_query={@epic_picker_query}
                    lineage_chain={@lineage_chain}
                    header_popover={@header_popover}
                    shared_linked?={shared_linked?}
                    shared_people={shared_people}
                    shared_status={@shared_status}
                    shared_queued={@shared_queued}
                    shared_policy={@active_workspace.org_policy || %{}}
                    proactive_pending_count={length(@proactive_drafts)}
                    proactive_enabled?={(@proactive_config && @proactive_config.enabled) || false}
                  />
                <% true -> %>
                  <Components.thread_header
                    system={@design_system}
                    thread={@active_thread}
                    source_thread={@source_thread}
                    spawned_threads={@spawned_threads}
                    latest_run={@latest_run}
                    latest_verification={@latest_verification}
                    checkout_info={@checkout_info}
                    spec_files={@spec_files}
                    spec_ready?={@spec_ready?}
                    planner_active?={@planner_active?}
                    run_active?={@run_active?}
                    sidebar_mode={@sidebar_mode}
                    sidebar_file={@sidebar_file}
                    sidebar_run_id={@sidebar_run_id}
                    diff_data={@diff_data}
                    model_catalog={@model_catalog}
                    epics={@epics}
                    epic_picker_open?={@epic_picker_open?}
                    epic_picker_query={@epic_picker_query}
                    lineage_chain={@lineage_chain}
                    header_popover={@header_popover}
                    shared_linked?={shared_linked?}
                    shared_people={shared_people}
                    shared_status={@shared_status}
                    shared_queued={@shared_queued}
                    shared_policy={@active_workspace.org_policy || %{}}
                    proactive_pending_count={length(@proactive_drafts)}
                    proactive_enabled?={(@proactive_config && @proactive_config.enabled) || false}
                  />
              <% end %>

              <Components.thread_repo_retarget_banner
                :if={@thread_repo_status != nil}
                thread={@active_thread}
                workspace={@active_workspace}
                status={@thread_repo_status}
                selected_repo={@thread_repo_target}
                run_active?={@run_active?}
                error={@thread_repo_error}
              />

              <div class={[
                @design_stage && "studio-split",
                !@design_stage && if(@design_readiness, do: "studio-with-drawer", else: "contents")
              ]}>
                <.live_component
                  :if={@design_stage && @design_package}
                  module={FactoryHarnessUiWeb.DesignStage}
                  id={"stage-#{@active_thread.id}"}
                  thread={@active_thread}
                  workspace={@active_workspace}
                  package={@design_package}
                  theme={@design_theme}
                  system={@design_system}
                  audit={@design_audit}
                  journey_impact={@design_journey_impact}
                  revision_id={@design_revision}
                  refresh={@design_refresh}
                />
                <div class={if @design_stage, do: "studio-right-rail", else: "contents"}>
                  <div
                    :if={@design_stage}
                    class="studio-rail-tabs"
                    role="tablist"
                    aria-label="Studio panel"
                  >
                    <div class="studio-rail-tab-group">
                      <button
                        type="button"
                        class="studio-rail-tab"
                        phx-click="studio_right_tab"
                        phx-value-tab="chat"
                        aria-pressed={to_string(!@design_readiness)}
                      >
                        Chat
                      </button>
                      <button
                        :if={@design_audit}
                        type="button"
                        class="studio-rail-tab"
                        phx-click="studio_right_tab"
                        phx-value-tab="readiness"
                        aria-pressed={to_string(@design_readiness)}
                      >
                        <span>Readiness</span>
                        <span
                          :if={@design_audit.drift_count > 0}
                          class="inline-flex items-center gap-1 font-mono text-[10.5px] text-caution-fg"
                        >
                          <span class="h-1.5 w-1.5 rounded-full bg-caution-fg" aria-hidden="true"></span>
                          {@design_audit.drift_count}
                        </span>
                      </button>
                    </div>
                    <span
                      :if={@design_system}
                      class="self-center truncate font-mono text-[10.5px] text-muted"
                      title={@design_system.name}
                    >
                      {@design_system.name}
                    </span>
                  </div>

                  <div
                    :if={@design_error}
                    role="alert"
                    class="flex items-center justify-between gap-2 border-l-[3px] border-l-error bg-error-bg/75 px-3.5 py-2 text-[12px] font-medium text-error-fg"
                  >
                    <span>{@design_error}</span>
                    <button
                      type="button"
                      phx-click="studio_dismiss_error"
                      class="shrink-0 cursor-pointer text-[11px] font-semibold underline"
                    >
                      Dismiss
                    </button>
                  </div>

                  <div
                    id="thread-chat-pane"
                    hidden={@design_stage && @design_readiness}
                    class={if @design_stage, do: "studio-chat", else: "contents"}
                  >
                    <SharedComponents.attachments
                      :if={
                        (@active_workspace.sync_mode == "linked" and @cloud_account) &&
                          (@shared_attachments != [] or @shared_attachment_candidates != [])
                      }
                      files={@shared_attachments}
                      candidates={@shared_attachment_candidates}
                      writable={@active_workspace.cloud_role in ["admin", "editor"]}
                    />
                    <Components.live_status_banner
                      thread={@active_thread}
                      latest_run={@latest_run}
                      model_catalog={@model_catalog}
                      run_active?={@run_active?}
                      planner_active?={@planner_active?}
                    />

                    <Components.blocked_run_banner
                      thread={@active_thread}
                      latest_run={@latest_run}
                      messages={@messages}
                      diff_data={@diff_data}
                      diff_run_id={@diff_run_id}
                      sidebar_mode={@sidebar_mode}
                      sidebar_run_id={@sidebar_run_id}
                      run_active?={@run_active?}
                      planner_active?={@planner_active?}
                      primary_cta={@primary_cta}
                      pr_form_open={@banner_pr_form_open}
                      pr_form={@pr_form}
                      drafting_pr_copy?={@drafting_pr_copy?}
                      utility_model_label={@utility_model_label}
                    />

                    <div class="flex min-h-0 flex-1 flex-col-reverse overflow-y-auto">
                      <ol aria-label="Messages" class="py-3">
                        <li
                          :if={Helpers.general_thread?(@active_thread) and @channel_feed == []}
                          id="general-empty-orientation"
                          class="px-4 py-4 sm:px-7"
                        >
                          <div class="max-w-[640px] border-l-[3px] border-l-pine bg-canvas/55 py-3.5 pl-4 pr-3.5">
                            <p class="font-mono text-[11px] font-semibold uppercase tracking-wide text-pine-fg">
                              Workspace planning · #general
                            </p>
                            <p class="mt-1 text-[14.5px] leading-[1.56] text-ink">
                              Plan priorities for {@active_workspace.name}, refine
                              <code class="rounded bg-white px-1 py-0.5 font-mono text-[12.5px] text-ink-2">
                                todo.md
                              </code>
                              alongside this channel, or promote checklist items directly into Spec threads.
                            </p>
                          </div>
                        </li>
                        <li
                          :if={
                            Helpers.spec_thread?(@active_thread) and @spec_ready? and
                              not Enum.any?(@messages, &(&1.kind == "spec_card"))
                          }
                          class="py-2 pl-[68px] pr-6"
                        >
                          <Components.spec_document_card
                            thread={@active_thread}
                            spec_content={@spec_content}
                            spec_files={@spec_files}
                            spec_ready?={@spec_ready?}
                            planner_active?={@planner_active?}
                            sidebar_mode={@sidebar_mode}
                            sidebar_file={@sidebar_file}
                            primary_cta={@primary_cta}
                          />
                        </li>

                        <li
                          :if={@thread_compaction != nil}
                          id="thread-compaction-banner"
                          class="px-4 py-2 sm:px-7"
                        >
                          <details class="group">
                            <summary class="flex cursor-pointer list-none items-center gap-3.5 [&::-webkit-details-marker]:hidden">
                              <span class="h-px flex-1 bg-hairline" aria-hidden="true"></span>
                              <span class="inline-flex h-7 items-center gap-2 rounded-pill border border-hairline bg-white px-3.5 text-[12px] text-muted shadow-[0_1px_4px_rgba(19,32,48,0.06)] transition-colors hover:border-hairline-med hover:text-ink">
                                <span>
                                  {@thread_compaction.compacted_message_count} earlier messages compacted
                                </span>
                                <span aria-hidden="true">·</span>
                                <span class="font-semibold text-pine-fg">
                                  {if @thread_compaction.stale,
                                    do: "Refresh pending",
                                    else: "View summary"}
                                </span>
                              </span>
                              <span class="h-px flex-1 bg-hairline" aria-hidden="true"></span>
                            </summary>
                            <div class="mt-2.5 max-w-[720px] border-l-[3px] border-l-pine bg-canvas/70 px-4 py-3 text-[13px] text-ink-2">
                              <div
                                :if={!@thread_compaction.stale}
                                class="whitespace-pre-wrap leading-[1.55]"
                              >
                                {@thread_compaction.summary_markdown}
                              </div>
                              <div class="mt-2.5 flex items-center justify-end">
                                <button
                                  type="button"
                                  phx-click="compact_thread_now"
                                  class="cursor-pointer font-semibold text-pine-fg hover:underline"
                                >
                                  Refresh summary
                                </button>
                              </div>
                            </div>
                          </details>
                        </li>

                        <li
                          :if={
                            @thread_compaction == nil and
                              Enum.count(@messages, &(&1.kind == "chat" and is_nil(&1.deleted_at))) >
                                12
                          }
                          id="thread-compact-trigger-banner"
                          class="flex items-center gap-3.5 px-4 py-2 sm:px-7"
                        >
                          <span class="h-px flex-1 bg-hairline" aria-hidden="true"></span>
                          <div class="inline-flex h-7 items-center gap-2 rounded-pill border border-hairline bg-white px-3.5 text-[12px] text-muted shadow-[0_1px_4px_rgba(19,32,48,0.06)]">
                            <span>{length(@messages)} earlier messages</span>
                            <span aria-hidden="true">·</span>
                            <button
                              type="button"
                              phx-click="compact_thread_now"
                              class="cursor-pointer bg-transparent p-0 text-[12px] font-semibold text-pine-fg hover:underline"
                            >
                              Compact context
                            </button>
                          </div>
                          <span class="h-px flex-1 bg-hairline" aria-hidden="true"></span>
                        </li>

                        <% message_threads = Helpers.message_threads_by_parent(@messages) %>
                        <%= for item <- @channel_feed do %>
                          <%= case item do %>
                            <% {:message, msg} -> %>
                              <Components.message_item
                                message={msg}
                                latest_result_id={@latest_result_id}
                                thread={@active_thread}
                                latest_run={@latest_run}
                                checkout_info={@checkout_info}
                                spec_content={@spec_content}
                                spec_files={@spec_files}
                                spec_ready?={@spec_ready?}
                                run_active?={@run_active?}
                                planner_active?={@planner_active?}
                                sidebar_mode={@sidebar_mode}
                                sidebar_file={@sidebar_file}
                                sidebar_message_id={@sidebar_message_id}
                                sidebar_planner_message_id={@sidebar_planner_message_id}
                                primary_cta={@primary_cta}
                                pr_form_open={@channel_pr_form_open}
                                verification_pr_form_open={@verification_pr_form_open}
                                pr_form={@pr_form}
                                drafting_pr_copy?={@drafting_pr_copy?}
                                utility_model_label={@utility_model_label}
                                verifications_by_id={@verifications_by_id}
                                verifications_by_run_id={@verifications_by_run_id}
                                shared_reactions={Map.get(@shared_reactions, msg.sync_id, [])}
                                linked?={@active_workspace.sync_mode == "linked"}
                                shared_user_id={
                                  if @active_workspace.sync_mode == "linked" and @cloud_account,
                                    do: @cloud_account["user"]["id"]
                                }
                                shared_can_write={
                                  if @active_workspace.sync_mode == "linked",
                                    do:
                                      not is_nil(@cloud_account) and
                                        @active_workspace.cloud_role in ["admin", "editor"],
                                    else: true
                                }
                                reaction_picker_open?={@open_reaction_picker_id == msg.id}
                                custom_emojis={@custom_emojis}
                                thread_replies={Map.get(message_threads, msg.id, [])}
                                own_comment={
                                  Threads.own_comment?(
                                    msg,
                                    @active_workspace,
                                    get_in(@cloud_account, ["user", "id"])
                                  )
                                }
                                editing_message_id={@editing_message_id}
                                editing_message_body={@editing_message_body}
                                attachments={Map.get(@message_attachments, msg.id, [])}
                                latest_verification_id={
                                  @latest_verification && @latest_verification.id
                                }
                                verification_active?={@verification_active?}
                                verification_selected_gate_id={
                                  if @sidebar_mode == :verification_plan and
                                       @verification_drawer_tab == :evidence,
                                     do: @verification_selected_gate_id,
                                     else: nil
                                }
                                verification_evidence_filter={@verification_evidence_filter}
                                now={@now}
                                profile_versions={@profile_image_versions}
                                viewer_profile_id={@profile_id}
                              />
                            <% {:run, run} -> %>
                              <RunThreadComponents.run_card
                                thread={@active_thread}
                                run={run}
                                messages={@messages}
                                latest_run={@latest_run}
                                run_active?={@run_active?}
                                now={@now}
                                primary_cta={@primary_cta}
                                sidebar_mode={@sidebar_mode}
                                sidebar_run_id={@sidebar_run_id}
                                focus?={@focus_run_card_id == run.id}
                              />
                          <% end %>
                        <% end %>

                        <li
                          :if={
                            @chat_thinking != nil and @chat_thinking.thread_id == @active_thread.id
                          }
                          id="thread-chat-thinking-indicator"
                          role="status"
                          class="flex items-center gap-2 px-6 py-2 text-[13px] text-muted"
                        >
                          <span class="h-2 w-2 rounded-full bg-pine animate-pulse" aria-hidden="true"></span>
                          <span>{@chat_thinking.label}</span>
                        </li>

                        <li
                          :if={
                            Helpers.spec_thread?(@active_thread) and not @spec_ready? and
                              not @planner_active?
                          }
                          class="py-2 pl-[68px] pr-6"
                        >
                          <Components.spec_needed_card
                            thread={@active_thread}
                            primary_cta={@primary_cta}
                          />
                        </li>
                      </ol>
                    </div>

                    <p
                      :if={
                        @active_workspace.sync_mode == "linked" and
                          typing_teammates(@shared_typing) != []
                      }
                      class="px-6 py-1 text-xs text-muted"
                      role="status"
                    >
                      {Enum.join(typing_teammates(@shared_typing), ", ")} typing…
                    </p>
                    <div
                      :if={
                        @active_workspace.sync_mode == "linked" and
                          @active_workspace.cloud_role in ["admin", "editor"] and
                          Helpers.spec_thread?(@active_thread)
                      }
                      class="flex px-6 py-1"
                    >
                      <button
                        type="button"
                        phx-click="toggle_shared_run_control"
                        aria-pressed={to_string(@shared_run_control == @active_thread.id)}
                        class="text-xs font-medium text-muted hover:text-ink"
                      >
                        {if @shared_run_control == @active_thread.id,
                          do: "Team control on for next local run",
                          else: "Allow team control on next local run"}
                      </button>
                      <button
                        :if={@spec_ready? and fly_enabled?(@cloud_account, @active_workspace)}
                        type="button"
                        phx-click="start_shared_fly_run"
                        class="ml-4 text-xs font-medium text-pine hover:underline"
                      >
                        Run on Fly
                      </button>
                    </div>
                    <%= if Helpers.spec_thread?(@active_thread) or Helpers.general_thread?(@active_thread) do %>
                      <Components.composer
                        thread={@active_thread}
                        composer_body={@composer_body}
                        composer_mode={@composer_mode}
                        run_active?={@run_active?}
                        spec_ready?={@spec_ready?}
                        planner_active?={@planner_active?}
                        sidebar_open?={not is_nil(@sidebar_mode)}
                        show_compact_models={@show_compact_models}
                        composer_roles_open?={@composer_roles_open?}
                        primary_cta={@primary_cta}
                        model_catalog={@model_catalog}
                        planner_other_open?={@planner_other_open?}
                        planner_other_value={@planner_other_value}
                        planner_other_error={@planner_other_error}
                        planner_other_location={@planner_other_location}
                        workspace={@active_workspace}
                        preferred_models={@preferred_models}
                        credential_statuses={@credential_statuses}
                        open_role={@open_role}
                        control_view={@control_view}
                        control_search={@control_search}
                        clamp_notice={@clamp_notice}
                        latest_run={@latest_run}
                        composer_catalog_json={
                          composer_catalog_json(
                            @active_workspace,
                            @active_thread,
                            @preferred_models,
                            @model_catalog,
                            @shared_presence,
                            @cloud_account,
                            @threads,
                            @archived_threads,
                            @custom_emojis
                          )
                        }
                        chat_uploads={@uploads.chat_attachments}
                        staged_attachments={@staged_attachments}
                      />
                    <% else %>
                      <%= if @design_package do %>
                        <FactoryHarnessUiWeb.DesignTools.suggestions
                          thread={@active_thread}
                          package={@design_package}
                          breakpoint={@design_width}
                          drift_count={@design_audit.drift_count}
                        />
                      <% end %>
                      <ThreadTypeComponents.exploration_composer
                        thread={@active_thread}
                        composer_body={@composer_body}
                        planner_active?={@planner_active?}
                        sidebar_open?={not is_nil(@sidebar_mode)}
                        composer_roles_open?={@composer_roles_open?}
                        model_catalog={@model_catalog}
                        preferred_models={@preferred_models}
                        credential_statuses={@credential_statuses}
                        open_role={@open_role}
                        control_view={@control_view}
                        control_search={@control_search}
                        clamp_notice={@clamp_notice}
                        planner_other_open?={@planner_other_open?}
                        planner_other_value={@planner_other_value}
                        planner_other_error={@planner_other_error}
                        planner_other_location={@planner_other_location}
                        workspace={@active_workspace}
                        composer_catalog_json={
                          composer_catalog_json(
                            @active_workspace,
                            @active_thread,
                            @preferred_models,
                            @model_catalog,
                            @shared_presence,
                            @cloud_account,
                            @threads,
                            @archived_threads,
                            @custom_emojis
                          )
                        }
                        chat_uploads={@uploads.chat_attachments}
                        staged_attachments={@staged_attachments}
                        design_chips={@design_chips}
                      />
                    <% end %>
                  </div>
                  <DesignStudio.readiness
                    :if={@design_stage && @design_readiness && @design_audit}
                    audit={@design_audit}
                    theme={@design_theme}
                    undo={@design_undo}
                    journey_impact={@design_journey_impact}
                    workspace_id={@active_workspace && @active_workspace.id}
                    in_rail?={true}
                  />
                </div>
                <DesignStudio.readiness
                  :if={!@design_stage && @design_readiness && @design_audit}
                  audit={@design_audit}
                  theme={@design_theme}
                  undo={@design_undo}
                  journey_impact={@design_journey_impact}
                  workspace_id={@active_workspace && @active_workspace.id}
                  in_rail?={false}
                />
              </div>
          <% end %>
        </main>

        <WorkspaceSurfacesComponents.general_todo_panel
          :if={
            @active_thread != nil and @view_mode == :thread and
              Helpers.general_thread?(@active_thread) and is_nil(@sidebar_mode)
          }
          workspace={@active_workspace}
          workspace_doc_active={@workspace_doc_active}
          todo_content={@workspace_todo_content}
          todo_tab={@workspace_todo_tab}
          todo_ai_open={@workspace_todo_ai_open}
          todo_ai_error={@workspace_todo_ai_error}
          todo_completed_open={@workspace_todo_completed_open}
          todo_status_label={@workspace_todo_status_label}
          todo_ai_prompt={@workspace_todo_ai_prompt}
          todo_ai_proposal={@workspace_todo_ai_proposal}
          todo_undo_available={not is_nil(@workspace_todo_undo)}
          initiatives_content={@workspace_initiatives_content}
          initiatives_tab={@workspace_initiatives_tab}
          initiatives_ai_open={@workspace_initiatives_ai_open}
          initiatives_ai_error={@workspace_initiatives_ai_error}
          initiatives_status_label={@workspace_initiatives_status_label}
          initiatives_ai_prompt={@workspace_initiatives_ai_prompt}
          initiatives_ai_proposal={@workspace_initiatives_ai_proposal}
          initiatives_undo_available={not is_nil(@workspace_initiatives_undo)}
          threads_by_slug={
            (@threads ++ @archived_threads)
            |> Enum.reject(&Helpers.general_thread?/1)
            |> Map.new(&{&1.slug, &1})
          }
        />

        <Components.separator
          :if={@active_thread != nil and @view_mode == :thread and not is_nil(@sidebar_mode)}
          id="right-sidebar-separator"
          label="Resize right sidebar"
          controls="right-sidebar"
          side="right"
        />

        <Components.right_sidebar
          :if={@active_thread != nil and @view_mode == :thread and not is_nil(@sidebar_mode)}
          workspace={@active_workspace}
          shared_trace={@shared_trace}
          thread={@active_thread}
          proactive_config={@proactive_config}
          proactive_drafts={@proactive_drafts}
          proactive_runs={@proactive_runs}
          proactive_running?={@proactive_running?}
          sidebar_mode={@sidebar_mode}
          sidebar_file={@sidebar_file}
          editor_new?={@editor_new?}
          editor_content={@editor_content}
          editor_saved_content={@editor_saved_content}
          editor_revision={@editor_revision}
          editor_conflict={@editor_conflict}
          diff_data={@diff_data}
          diff_error={@diff_error}
          selected_diff_path={@selected_diff_path}
          spec_ready?={@spec_ready?}
          planner_active?={@planner_active?}
          primary_cta={@primary_cta}
          run={@sidebar_run}
          sidebar_run_id={@sidebar_run_id}
          messages={@messages}
          latest_run={@latest_run}
          run_active?={@run_active?}
          now={@now}
          checkout_info={@checkout_info}
          pane_checkout_info={@pane_checkout_info}
          focus_on_open={@focus_run_on_open}
          pr_form_open={@pr_form_open and @pr_form_location == :pane}
          pr_form_location={@pr_form_location}
          pr_form={@pr_form}
          follow_up_form_open={@follow_up_form_open}
          follow_up_prompt={@follow_up_prompt}
          drafting_pr_copy?={@drafting_pr_copy?}
          utility_model_label={@utility_model_label}
          builder_body={@builder_body}
          builder_mode={@builder_mode}
          builder_error={@builder_error}
          queued_follow_ups={@queued_follow_ups}
          spec_files={@spec_files}
          publish_new_note?={@new_shared_note_revision == @editor_revision}
          new_note_open?={@new_note_open?}
          new_note_name={@new_note_name}
          new_note_error={@new_note_error}
          design_package={@design_package}
          design_preview_screen_id={@design_preview_screen_id}
          design_preview_viewport={@design_preview_viewport}
          design_brief_open?={@design_brief_open?}
          sidebar_verification={@sidebar_verification}
          verification_drawer_tab={@verification_drawer_tab}
          verification_selected_gate_id={@verification_selected_gate_id}
          verification_visual_capture_id={@verification_visual_capture_id}
          verification_coverage_file={@verification_coverage_file}
          verification_plan_json={@verification_plan_json}
          verification_plan_saved_json={@verification_plan_saved_json}
          verification_plan_error={@verification_plan_error}
          verification_active?={@verification_active?}
          sidebar_message_id={@sidebar_message_id}
          sidebar_planner_message_id={@sidebar_planner_message_id}
          planner_stream_entries={@planner_stream_entries}
          thread_reply_body={@thread_reply_body}
          thread_reply_broadcast={@thread_reply_broadcast}
          custom_emojis={@custom_emojis}
          profile_versions={@profile_image_versions}
          viewer_profile_id={@profile_id}
        />

        <EmojiComponents.custom_emoji_modal
          open?={@custom_emoji_modal_open?}
          workspace={@active_workspace}
          custom_emojis={@custom_emojis}
          shortcode={@custom_emoji_shortcode}
          error={@custom_emoji_error}
          notice={@custom_emoji_notice}
          upload={@uploads.custom_emoji}
        />

        <Components.create_workspace_modal
          :if={@show_workspace_modal}
          workspace_form={@workspace_form}
          workspace_error={@workspace_error}
          primary_cta={@primary_cta}
        />

        <ThreadTypeComponents.handoff_modal
          :if={@handoff_modal_open and @active_thread != nil and @active_workspace != nil}
          audit={@design_audit}
          undo={@design_undo}
          workspace={@active_workspace}
          source_thread={@active_thread}
          target_type={@handoff_target_type}
          handoff_form={@handoff_form}
          handoff_artifacts={@handoff_artifacts}
          handoff_error={@handoff_error}
          primary_cta={@primary_cta}
          synthesis_status={@handoff_synthesis_status}
          synthesis_model={utility_model_label(@handoff_utility_workspace)}
          synthesis_fallback_reason={@handoff_synthesis_fallback_reason}
          pending_summary={@handoff_pending_summary}
        />

        <EpicComponents.new_epic_modal
          :if={@new_epic_modal_open}
          form={@new_epic_form}
          error={@new_epic_error}
          primary_cta={@primary_cta}
        />

        <EpicComponents.spawn_epic_modal
          :if={@spawn_epic_modal_open and @active_thread != nil and @active_workspace != nil}
          audit={@design_audit}
          undo={@design_undo}
          workspace={@active_workspace}
          source_thread={@active_thread}
          epics={@epics}
          form={@spawn_epic_form}
          error={@spawn_epic_error}
          primary_cta={@primary_cta}
        />

        <Components.discard_confirmation
          :if={@pending_discard}
          filename={@sidebar_file}
        />

        <SearchComponents.start_work_from_file_modal
          :if={@start_work_modal != nil and @active_workspace != nil}
          modal={@start_work_modal}
          workspace={@active_workspace}
        />
      </WorkspaceShell.workspace_shell>
    <% end %>
    """
  end

  # --- Accounts & Local Credentials Events ---

  @impl true
  def handle_event("open_accounts", _params, socket) do
    {:noreply,
     socket
     |> reset_model_control()
     |> subscribe_profile_images()
     |> refresh_profile_images()
     |> refresh_local_accounts()
     |> assign(:profile_popover_open?, false)
     |> assign(:view_mode, :accounts)
     |> assign(:editing_credential_provider, nil)
     |> assign(:credential_error, nil)
     |> assign(:page_title, "Accounts & credentials")}
  end

  def handle_event("open_profile_image", _params, socket) do
    {:noreply,
     socket
     |> reset_model_control()
     |> subscribe_profile_images()
     |> refresh_profile_images()
     |> refresh_local_accounts()
     |> assign(:profile_popover_open?, false)
     |> assign(:accounts_selected_id, "profile:image")
     |> assign(:accounts_filter, "all")
     |> assign(:view_mode, :accounts)
     |> assign(:editing_credential_provider, nil)
     |> assign(:credential_error, nil)
     |> assign(:page_title, "Accounts & credentials")}
  end

  def handle_event("open_workspace_view", %{"view" => view}, socket)
      when view in ["files", "architecture", "changes"] do
    {:noreply, show_workspace_view(socket, String.to_existing_atom(view), nil)}
  end

  # --- Search Events ---

  def handle_event("search_scope", %{"scope" => scope}, socket)
      when scope in [
             "all",
             "threads",
             "specs",
             "files",
             "code",
             "architecture",
             "documents",
             "journeys"
           ] do
    socket = socket |> discard_search_work(clear_results: true) |> assign(:search_scope, scope)
    handle_event("search_submit", %{"query" => socket.assigns.search_query}, socket)
  end

  def handle_event("close_search_preview", _, socket) do
    socket = assign(socket, :search_preview, nil)

    if socket.assigns.search_pending_rerun do
      {:noreply, start_search_auto_rerun(assign(socket, :search_pending_rerun, false))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle_search_settings", _, socket),
    do: {:noreply, update(socket, :search_settings, &(!&1))}

  def handle_event("open_search_settings", _params, socket) do
    case handle_event("open_search", %{}, socket) do
      {:noreply, updated} -> {:noreply, assign(updated, :search_settings, true)}
      other -> other
    end
  end

  def handle_event("open_search", _params, socket) do
    case socket.assigns.active_workspace do
      nil ->
        {:noreply, socket}

      workspace ->
        socket =
          socket
          |> cancel_search_timer()
          |> assign(:view_mode, :search)
          |> assign(:page_title, "Search")
          |> assign(:search_error, nil)

        IndexManager.prioritize(workspace.id)
        Search.reindex_workspace(workspace.id)
        socket = assign(socket, :search_status, Search.status())
        query = socket.assigns.search_query || ""
        trimmed = String.trim(query)

        cond do
          trimmed == "" ->
            {:noreply,
             socket
             |> discard_search_work(clear_results: true)
             |> assign(:search_query, query)}

          String.length(trimmed) > 500 ->
            {:noreply,
             socket
             |> discard_search_work(clear_results: true)
             |> assign(:search_query, query)}

          true ->
            {:noreply, start_search_submission(socket, query)}
        end
    end
  end

  def handle_event("close_search", _params, socket) do
    socket =
      socket
      |> cancel_search_timer()
      |> cancel_search_async()
      |> assign(:search_token, socket.assigns.search_token + 1)
      |> assign(:search_active_key, nil)
      |> assign(:search_loading, false)
      |> assign(:search_loading_visible, false)
      |> assign(:search_loading_token, socket.assigns.search_loading_token + 1)
      |> assign(:search_pending_rerun, false)
      |> assign(:search_submitted?, false)
      |> assign(:search_starting_status, nil)
      |> assign(:search_rerun_flags, %{indexing: false, model: false})

    title =
      cond do
        socket.assigns.active_thread -> "##{socket.assigns.active_thread.slug}"
        socket.assigns.active_workspace -> socket.assigns.active_workspace.name
        true -> nil
      end

    {:noreply,
     socket
     |> return_to_thread()
     |> assign(:page_title, title)}
  end

  def handle_event(event, params, socket)
      when event in ["search_query_change", "search_change", "search_input", "search_query"] do
    query = search_query_from_params(params)

    query =
      case query do
        value when is_binary(value) -> value
        _ -> socket.assigns.search_query
      end

    {:noreply, handle_search_query_change(socket, query)}
  end

  def handle_event(event, params, socket) when event in ["search_submit", "search_enter"] do
    query =
      case search_query_from_params(params) do
        value when is_binary(value) -> value
        _ -> socket.assigns.search_query
      end

    socket = cancel_search_timer(socket)
    trimmed = String.trim(query)

    cond do
      trimmed == "" ->
        {:noreply,
         socket
         |> discard_search_work(clear_results: true)
         |> assign(:search_query, query)}

      String.length(trimmed) > 500 ->
        {:noreply,
         socket
         |> discard_search_work(clear_results: true)
         |> assign(:search_query, query)}

      true ->
        {:noreply, start_search_submission(socket, query)}
    end
  end

  def handle_event("retry_search", _params, socket) do
    query = socket.assigns.search_query || ""
    trimmed = String.trim(query)

    if trimmed != "" and String.length(trimmed) <= 500 do
      {:noreply, start_search_submission(socket, query)}
    else
      {:noreply, assign(socket, :search_error, nil)}
    end
  end

  def handle_event("clear_search", _params, socket) do
    {:noreply,
     socket
     |> cancel_search_timer()
     |> discard_search_work(clear_results: true)
     |> assign(:search_query, "")}
  end

  def handle_event("download_model", _params, socket) do
    Search.download_model()
    {:noreply, assign(socket, :search_status, Search.status())}
  end

  def handle_event("select_search_result", %{"index" => index_param}, socket) do
    case parse_int(index_param) do
      index when is_integer(index) and index >= 0 ->
        {:noreply, assign(socket, search_selected_index: index, search_action_menu_open: false)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_search_action_menu", _params, socket) do
    {:noreply,
     assign(socket, :search_action_menu_open, not socket.assigns.search_action_menu_open)}
  end

  def handle_event("open_start_work_from_file", %{"type" => type} = params, socket)
      when type in ~w(spec research design) do
    ws = socket.assigns.active_workspace

    modal =
      case {ws, socket.assigns.view_mode, params} do
        {%Workspace{}, :search, %{"index" => raw}} ->
          index = parse_int(raw)

          if index == socket.assigns.search_selected_index do
            FileWork.from_result(ws, Enum.at(socket.assigns.search_results, index), type)
          end

        {%Workspace{}, mode, %{"checkout_id" => id, "path" => path, "lines" => lines}}
        when mode in [:files, :architecture, :changes] and is_binary(path) and is_binary(lines) ->
          FileWork.open(ws, id, path, lines, type, params["hash"])

        _ ->
          nil
      end

    socket = assign(socket, start_work_modal: modal, search_action_menu_open: false)

    if modal do
      {:noreply, socket}
    else
      {:noreply,
       put_flash(
         socket,
         :error,
         "Open the current workspace copy of this file before starting work."
       )}
    end
  end

  def handle_event("change_file_work", %{"work" => params}, socket),
    do: {:noreply, update(socket, :start_work_modal, &FileWork.change(&1, params))}

  def handle_event("set_start_work_type", %{"type" => type}, socket)
      when type in ~w(spec research design),
      do: {:noreply, update(socket, :start_work_modal, &FileWork.switch_type(&1, type))}

  def handle_event("close_start_work_modal", _params, socket),
    do: {:noreply, assign(socket, :start_work_modal, nil)}

  def handle_event("create_work_from_file", %{"work" => params}, socket) do
    modal = FileWork.change(socket.assigns.start_work_modal, params)

    ws =
      socket.assigns.active_workspace &&
        Workspaces.get_workspace(socket.assigns.active_workspace.id)

    cond do
      is_nil(modal) or is_nil(ws) or modal.workspace_id != ws.id ->
        {:noreply, assign(socket, :start_work_modal, nil)}

      String.trim(modal.title) == "" ->
        {:noreply, assign(socket, :start_work_modal, %{modal | error: "Title is required."})}

      not FileWork.current?(ws, modal) ->
        {:noreply,
         assign(socket, :start_work_modal, %{
           modal
           | error: "This source is no longer available. Reopen the file to start work."
         })}

      true ->
        params = %{"thread_type" => modal.type, "repo_path" => modal.repo_path}
        attrs = new_thread_attrs(ws, String.trim(modal.title), params, ws.default_planner)

        creating =
          assign(socket,
            start_work_modal: nil,
            customizing_proposal: nil,
            pending_new_thread_epic_id: nil
          )

        {:noreply, result} =
          create_thread_from_attrs(creating, ws, attrs, String.trim(modal.prompt), :full, params)

        case result.assigns.new_thread_error do
          nil -> {:noreply, result}
          error -> {:noreply, assign(socket, :start_work_modal, %{modal | error: error})}
        end
    end
  end

  def handle_event(event, %{"index" => index_param}, socket)
      when event in ["open_search_result", "edit_search_result"] do
    index = parse_int(index_param)

    result =
      if is_integer(index) and index >= 0, do: Enum.at(socket.assigns.search_results, index)

    cond do
      is_nil(result) ->
        {:noreply, socket}

      result.source in [:journey, :qa, :skill] and is_binary(result[:url]) ->
        {:noreply, push_navigate(socket, to: result.url)}

      result.source in [:repository, :filename, :guide] ->
        case FactoryHarnessUi.FileSearch.destination(socket.assigns.active_workspace, result) do
          {:files, target} when event == "edit_search_result" ->
            {:noreply, show_workspace_view(socket, :files, Map.put(target, :edit, true))}

          {:spec, target} ->
            open_thread_result(socket, target)

          {mode, target} ->
            {:noreply, show_workspace_view(socket, mode, target)}

          :excerpt ->
            {:noreply, assign(socket, :search_preview, result)}

          :expired ->
            handle_event("open_search", %{}, socket)
        end

      true ->
        open_thread_result(socket, result)
    end
  end

  def handle_event("close_accounts", _params, socket) do
    title =
      cond do
        socket.assigns.active_thread -> "##{socket.assigns.active_thread.slug}"
        socket.assigns.active_workspace -> socket.assigns.active_workspace.name
        true -> "Welcome"
      end

    {:noreply,
     socket
     |> subscribe_profile_images()
     |> refresh_profile_images()
     |> return_to_thread()
     |> assign(:open_role, nil)
     |> assign(:control_search, "")
     |> assign(:editing_credential_provider, nil)
     |> assign(:credential_error, nil)
     |> assign(:page_title, title)}
  end

  def handle_event("save_profile_image", params, socket) do
    reply_profile_image_mutation(socket, params, :save)
  end

  def handle_event("remove_profile_image", params, socket) do
    reply_profile_image_mutation(socket, params, :remove)
  end

  def handle_event("rescan_accounts", _params, socket) do
    # Start the model refresh in the background; the page never waits on it.
    _ = ModelCatalog.refresh_async()

    {:noreply,
     socket
     |> refresh_local_accounts()
     |> clear_flash(:info)
     |> assign(:accounts_scan, [:github_user, :credential_statuses])}
  end

  def handle_event("select_account_connection", %{"id" => id}, socket) when is_binary(id) do
    keep_editing? =
      socket.assigns.editing_credential_provider != nil and
        id == "key:#{socket.assigns.editing_credential_provider}"

    socket =
      socket
      |> assign(:accounts_selected_id, id)

    socket =
      if keep_editing? do
        socket
      else
        socket
        |> assign(:editing_credential_provider, nil)
        |> assign(:credential_error, nil)
      end

    {:noreply, socket}
  end

  def handle_event("set_accounts_filter", %{"filter" => filter}, socket)
      when filter in ~w(all connected needs_setup) do
    editing = socket.assigns.editing_credential_provider

    keep_editing? =
      Enum.any?(socket.assigns.credential_statuses, fn status ->
        status.provider == editing and
          (filter == "all" or status.connected == (filter == "connected"))
      end)

    socket = assign(socket, :accounts_filter, filter)

    if keep_editing? do
      {:noreply, socket}
    else
      {:noreply, assign(socket, editing_credential_provider: nil, credential_error: nil)}
    end
  end

  def handle_event("edit_credential", %{"provider" => provider_str}, socket) do
    case parse_provider(provider_str) do
      {:ok, provider} ->
        {:noreply,
         socket
         |> assign(:accounts_selected_id, "key:#{provider}")
         |> assign(:editing_credential_provider, provider)
         |> assign(:credential_error, nil)}

      :error ->
        {:noreply, put_flash(socket, :error, "Unknown provider")}
    end
  end

  def handle_event("cancel_edit_credential", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing_credential_provider, nil)
     |> assign(:credential_error, nil)}
  end

  def handle_event(
        "save_credential",
        %{"credential" => %{"provider" => provider_str, "secret" => secret}},
        socket
      ) do
    case parse_provider(provider_str) do
      {:ok, provider} ->
        opts = credentials_opts()
        info = Credentials.provider_info(provider)

        case Credentials.put_key(provider, secret, opts) do
          {:ok, _source} ->
            desc = Credentials.storage_description(opts)

            {:noreply,
             socket
             |> refresh_local_accounts()
             |> assign(:editing_credential_provider, nil)
             |> assign(:credential_error, nil)
             |> put_flash(:info, "Saved #{info.name} key to #{desc}")}

          {:error, :empty_secret} ->
            {:noreply, assign(socket, :credential_error, "API key cannot be empty.")}

          {:error, :invalid_secret} ->
            {:noreply, assign(socket, :credential_error, "API key contains invalid characters.")}

          {:error, reason} ->
            {:noreply,
             assign(socket, :credential_error, "Could not save key: #{inspect(reason)}")}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Unknown provider")}
    end
  end

  def handle_event("delete_credential", %{"provider" => provider_str}, socket) do
    case parse_provider(provider_str) do
      {:ok, provider} ->
        opts = credentials_opts()
        info = Credentials.provider_info(provider)

        case Credentials.delete_key(provider, opts) do
          :ok ->
            after_status = Credentials.status(provider, opts)

            notice =
              if after_status.connected do
                "Removed saved #{info.name} key — now using #{after_status.source_label} (#{after_status.masked})"
              else
                "Removed saved #{info.name} key"
              end

            {:noreply,
             socket
             |> refresh_local_accounts()
             |> assign(:editing_credential_provider, nil)
             |> assign(:credential_error, nil)
             |> put_flash(:info, notice)}

          {:error, reason} ->
            {:noreply,
             put_flash(socket, :error, "Could not remove #{info.name} key: #{inspect(reason)}")}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Unknown provider")}
    end
  end

  def handle_event("sign_out_pathguided", _, socket) do
    {:noreply,
     socket
     |> assign(:cloud_busy, :sign_out)
     |> start_async(:pathguided_sign_out, &CloudAuth.sign_out/0)}
  end

  def handle_event("refresh_pathguided", _, socket) do
    {:noreply,
     socket
     |> assign(:cloud_busy, :refresh)
     |> start_async(:pathguided_refresh, &CloudAuth.reload/0)}
  end

  def handle_event("link_cloud_workspace", %{"local_id" => local, "cloud_id" => cloud}, socket) do
    case Link.create(local, cloud) do
      {:ok, workspace} ->
        {:noreply,
         socket
         |> put_flash(:info, "Workspace linked")
         |> push_patch(to: ~p"/workspaces/#{workspace.id}")}

      {:error, {:unbound_repositories, names}} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Add local checkouts for #{Enum.join(names, ", ")} and try again."
         )}

      {:error, :unbound_local_threads} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Some threads use checkouts outside the shared repository list."
         )}

      {:error, :viewer_requires_empty_workspace} ->
        {:noreply,
         put_flash(socket, :error, "Choose an empty local workspace to link with view access.")}

      {:error, _} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Could not link this workspace. Check your account and workspace access."
         )}
    end
  end

  def handle_event("share_thread_attachment", %{"filename" => filename}, socket) do
    %{active_workspace: workspace, active_thread: thread} = socket.assigns

    if workspace && thread && workspace.sync_mode == "linked" &&
         filename in socket.assigns.shared_attachment_candidates do
      {:noreply,
       start_async(socket, {:shared_attachment, thread.id}, fn ->
         Attachments.share(workspace, thread, filename)
       end)}
    else
      {:noreply, put_flash(socket, :error, "Choose a file from this thread’s artifact folder")}
    end
  end

  def handle_event("toggle_shared_reaction", %{"message" => id, "emoji" => emoji}, socket) do
    handle_event("toggle_reaction", %{"message" => id, "emoji" => emoji}, socket)
  end

  def handle_event("toggle_reaction_picker", %{"message" => id}, socket) do
    parsed_id = parse_int(id)
    next_id = if socket.assigns.open_reaction_picker_id == parsed_id, do: nil, else: parsed_id
    {:noreply, assign(socket, :open_reaction_picker_id, next_id)}
  end

  def handle_event("close_reaction_picker", _params, socket) do
    {:noreply, assign(socket, :open_reaction_picker_id, nil)}
  end

  def handle_event("open_custom_emoji_modal", _params, socket) do
    {:noreply,
     socket
     |> assign(:open_reaction_picker_id, nil)
     |> assign(:custom_emoji_modal_open?, true)
     |> assign(:custom_emoji_shortcode, "")
     |> assign(:custom_emoji_error, nil)
     |> assign(:custom_emoji_notice, nil)}
  end

  def handle_event("close_custom_emoji_modal", _params, socket) do
    socket =
      socket.assigns.uploads.custom_emoji.entries
      |> Enum.reduce(socket, fn entry, acc ->
        cancel_upload(acc, :custom_emoji, entry.ref)
      end)

    {:noreply,
     socket
     |> assign(:custom_emoji_modal_open?, false)
     |> assign(:custom_emoji_shortcode, "")
     |> assign(:custom_emoji_error, nil)
     |> assign(:custom_emoji_notice, nil)}
  end

  def handle_event("validate_custom_emoji", params, socket) do
    shortcode =
      get_in(params, ["custom_emoji", "shortcode"]) || socket.assigns.custom_emoji_shortcode

    {:noreply,
     socket
     |> assign(:custom_emoji_shortcode, shortcode)
     |> assign(:custom_emoji_error, nil)
     |> assign(:custom_emoji_notice, nil)}
  end

  def handle_event("cancel_custom_emoji_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :custom_emoji, ref)}
  end

  def handle_event("save_custom_emoji", params, socket) do
    workspace = socket.assigns.active_workspace
    raw_shortcode = get_in(params, ["custom_emoji", "shortcode"]) || ""
    shortcode = Emojis.normalize_shortcode(raw_shortcode)
    entries = socket.assigns.uploads.custom_emoji.entries

    cond do
      is_nil(workspace) ->
        {:noreply, assign(socket, :custom_emoji_error, "Select a workspace first.")}

      not Emojis.valid_shortcode?(shortcode) ->
        {:noreply,
         socket
         |> assign(:custom_emoji_shortcode, raw_shortcode)
         |> assign(
           :custom_emoji_error,
           "Shortcode must start with a letter or number and use only lowercase letters, numbers, _ or - (max 32 chars)."
         )}

      entries == [] ->
        {:noreply,
         socket
         |> assign(:custom_emoji_shortcode, raw_shortcode)
         |> assign(:custom_emoji_error, "Choose a PNG, JPEG, GIF, or WebP image (max 512 KB).")}

      Enum.any?(entries, &(not &1.done?)) ->
        {:noreply, assign(socket, :custom_emoji_error, "Wait for the image upload to finish.")}

      true ->
        created_by = get_in(socket.assigns.cloud_account || %{}, ["user", "name"]) || "You"

        results =
          consume_uploaded_entries(socket, :custom_emoji, fn %{path: path}, entry ->
            result =
              Emojis.create_custom_emoji(workspace, %{
                shortcode: shortcode,
                filename: entry.client_name,
                content_type: entry.client_type,
                path: path,
                created_by: created_by
              })

            {:ok, result}
          end)

        case results do
          [{:ok, emoji}] ->
            custom_emojis = Emojis.list_custom_emojis(workspace.id)

            {:noreply,
             socket
             |> assign(:custom_emojis, custom_emojis)
             |> push_event("custom_emojis:updated", %{
               custom_emojis: Emojis.serialize_custom_emojis(custom_emojis)
             })
             |> assign(:custom_emoji_shortcode, "")
             |> assign(:custom_emoji_error, nil)
             |> assign(:custom_emoji_notice, "Added :#{emoji.shortcode}: to #{workspace.name}.")}

          [{:error, reason}] ->
            {:noreply,
             socket
             |> assign(:custom_emoji_shortcode, raw_shortcode)
             |> assign(:custom_emoji_notice, nil)
             |> assign(:custom_emoji_error, custom_emoji_error_message(reason))}

          _ ->
            {:noreply,
             assign(socket, :custom_emoji_error, "Could not save custom emoji. Please try again.")}
        end
    end
  end

  def handle_event("delete_custom_emoji", %{"id" => raw_id}, socket) do
    workspace = socket.assigns.active_workspace

    case workspace && Emojis.delete_custom_emoji(workspace.id, raw_id) do
      {:ok, deleted} ->
        custom_emojis = Emojis.list_custom_emojis(workspace.id)

        {:noreply,
         socket
         |> assign(:custom_emojis, custom_emojis)
         |> push_event("custom_emojis:updated", %{
           custom_emojis: Emojis.serialize_custom_emojis(custom_emojis)
         })
         |> assign(:custom_emoji_error, nil)
         |> assign(:custom_emoji_notice, "Deleted :#{deleted.shortcode}:.")}

      _ ->
        {:noreply, assign(socket, :custom_emoji_error, "Could not delete custom emoji.")}
    end
  end

  def handle_event("toggle_reaction", %{"message" => id, "emoji" => emoji}, socket) do
    %{active_thread: thread, active_workspace: workspace, custom_emojis: custom_emojis} =
      socket.assigns

    with %Thread{id: thread_id} <- thread,
         %Message{} = message <- Enum.find(socket.assigns.messages, &(to_string(&1.id) == id)),
         true <- valid_reaction_for_toggle?(message, emoji, custom_emojis, socket.assigns) do
      if workspace.sync_mode == "linked" do
        case Events.toggle_reaction(message, emoji) do
          {:ok, ^thread_id} ->
            Events.reaction_updated(thread_id)

            {:noreply,
             socket
             |> assign(:shared_reactions, Events.reactions(thread_id))
             |> assign(:open_reaction_picker_id, nil)}

          _ ->
            {:noreply, put_flash(socket, :error, "Could not update reaction")}
        end
      else
        meta = message.metadata || %{}
        local = Map.get(meta, "local_reactions") || %{}
        entries = Map.get(local, emoji, [])

        updated_entries =
          if Enum.any?(entries, &(&1["id"] == "local")) do
            Enum.reject(entries, &(&1["id"] == "local"))
          else
            entries ++ [%{"id" => "local", "name" => "You"}]
          end

        updated_local =
          if updated_entries == [] do
            Map.delete(local, emoji)
          else
            Map.put(local, emoji, updated_entries)
          end

        updated_meta = Map.put(meta, "local_reactions", updated_local)

        case Threads.update_message(message, %{metadata: updated_meta}) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> assign(:open_reaction_picker_id, nil)
             |> load_thread_details(thread_id)}

          _ ->
            {:noreply, put_flash(socket, :error, "Could not update reaction")}
        end
      end
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not update reaction")}
    end
  end

  def handle_event("open_message_thread", %{"id" => id}, socket) do
    parent_id = parse_int(id)

    cond do
      is_nil(parent_id) ->
        {:noreply, socket}

      socket.assigns.sidebar_mode == :message_thread and
          socket.assigns.sidebar_message_id == parent_id ->
        {:noreply,
         socket
         |> assign(:sidebar_mode, nil)
         |> assign(:sidebar_message_id, nil)
         |> assign(:thread_reply_body, "")
         |> assign(:thread_reply_broadcast, false)}

      true ->
        {:noreply,
         socket
         |> clear_run_param()
         |> close_run_thread_if_open()
         |> assign(:sidebar_mode, :message_thread)
         |> assign(:sidebar_message_id, parent_id)
         |> assign(:sidebar_planner_message_id, nil)
         |> assign(:planner_stream_entries, [])
         |> assign(:thread_reply_body, "")
         |> assign(:thread_reply_broadcast, false)}
    end
  end

  def handle_event("open_planner_thread", %{"id" => id}, socket) do
    msg_id = parse_int(id)
    thread = socket.assigns.active_thread

    cond do
      is_nil(msg_id) or is_nil(thread) ->
        {:noreply, socket}

      socket.assigns.sidebar_mode == :planner_thread and
          socket.assigns.sidebar_planner_message_id == msg_id ->
        {:noreply,
         socket
         |> assign(:sidebar_mode, nil)
         |> assign(:sidebar_planner_message_id, nil)
         |> assign(:planner_stream_entries, [])}

      true ->
        msg = Enum.find(socket.assigns.messages, &(&1.id == msg_id))
        trace_id = msg && is_map(msg.metadata) && msg.metadata["trace_id"]
        entries = if is_binary(trace_id), do: PlannerTrace.load_entries(trace_id), else: []

        {:noreply,
         socket
         |> clear_run_param()
         |> close_run_thread_if_open()
         |> assign(:sidebar_mode, :planner_thread)
         |> assign(:sidebar_message_id, nil)
         |> assign(:sidebar_planner_message_id, msg_id)
         |> assign(:planner_stream_entries, entries)}
    end
  end

  def handle_event("close_planner_thread", _params, socket) do
    {:noreply,
     socket
     |> assign(:sidebar_mode, nil)
     |> assign(:sidebar_planner_message_id, nil)
     |> assign(:planner_stream_entries, [])}
  end

  def handle_event("thread_reply_change", %{"reply" => params}, socket) do
    {:noreply,
     socket
     |> assign(:thread_reply_body, params["body"] || "")
     |> assign(:thread_reply_broadcast, params["broadcast"] == "true")}
  end

  def handle_event("send_thread_reply", %{"reply" => params}, socket) do
    body = String.trim(params["body"] || "")
    parent_id = parse_int(params["parent_id"]) || socket.assigns.sidebar_message_id
    broadcast? = params["broadcast"] == "true"

    with %Thread{} = thread <- socket.assigns.active_thread,
         true <- workspace_writable?(thread),
         true <- body != "" and is_integer(parent_id),
         :message_thread <- socket.assigns.sidebar_mode,
         ^parent_id <- socket.assigns.sidebar_message_id,
         %Message{deleted_at: nil} <-
           FactoryHarnessUi.Repo.get_by(Message, id: parent_id, thread_id: thread.id) do
      author = get_in(socket.assigns.cloud_account || %{}, ["user", "name"]) || "You"

      meta = %{
        "reply_to_message_id" => parent_id,
        "also_send_to_channel" => broadcast?
      }

      case Threads.create_message(thread, %{
             role: "user",
             author: author,
             author_profile_id: socket.assigns.profile_id,
             kind: "chat",
             body: body,
             metadata: meta
           }) do
        {:ok, reply} ->
          socket =
            socket
            |> assign(:thread_reply_body, "")
            |> assign(:thread_reply_broadcast, false)
            |> load_thread_details(thread.id)

          socket = maybe_dispatch_side_thread_mentions(socket, thread, reply, parent_id, author)
          {:noreply, socket}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Could not post thread reply")}
      end
    else
      false -> {:noreply, socket}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_proactive_tray", _params, socket) do
    next = if socket.assigns.sidebar_mode == :proactive_tray, do: nil, else: :proactive_tray

    socket =
      socket
      |> assign(:sidebar_mode, next)
      |> maybe_reload_proactive()

    {:noreply, socket}
  end

  def handle_event("toggle_proactive_enabled", _params, socket) do
    case socket.assigns.active_thread do
      %Thread{} = thread ->
        if workspace_writable?(thread) do
          current = FactoryHarnessUi.Proactive.get_or_default_config(thread.id)
          next = not current.enabled
          {:ok, cfg} = FactoryHarnessUi.Proactive.set_enabled(thread, next)

          {:noreply,
           socket
           |> assign(:proactive_config, cfg)
           |> put_flash(
             :info,
             if(next,
               do: "Proactive Scout enabled for ##{thread.slug}.",
               else: "Proactive Scout paused."
             )
           )}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save_proactive_brief", params, socket) do
    case socket.assigns.active_thread do
      %Thread{} = thread ->
        if workspace_writable?(thread) do
          cadence =
            case Integer.parse(to_string(params["cadence_hours"] || "24")) do
              {n, ""} when n in 1..168 -> n
              _ -> 24
            end

          {:ok, cfg} =
            FactoryHarnessUi.Proactive.upsert_config(thread, %{
              standing_brief: String.trim(params["standing_brief"] || ""),
              cadence_hours: cadence
            })

          {:noreply,
           socket
           |> assign(:proactive_config, cfg)
           |> put_flash(:info, "Saved scout standing brief.")}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("run_proactive_scout_now", _params, socket) do
    case socket.assigns.active_thread do
      %Thread{} = thread ->
        if workspace_writable?(thread) do
          extra_opts = Application.get_env(:factory_harness_ui, :proactive_runner_opts, [])

          run_opts =
            credentials_opts()
            |> Keyword.merge(extra_opts)
            |> Keyword.put(:trigger, "manual")
            |> Keyword.put(:force, true)

          {:noreply,
           socket
           |> assign(:proactive_running?, true)
           |> start_async({:proactive_scout_run, thread.id}, fn ->
             FactoryHarnessUi.Proactive.run_for_thread(thread, run_opts)
           end)}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "accept_proactive_offer",
        %{"draft_id" => raw_id, "offer_index" => raw_idx},
        socket
      ) do
    with {draft_id, ""} <- Integer.parse(to_string(raw_id)),
         %FactoryHarnessUi.Proactive.Draft{} = draft <-
           FactoryHarnessUi.Proactive.get_draft(draft_id),
         %Thread{} = thread <- socket.assigns.active_thread,
         true <- draft.thread_id == thread.id and workspace_writable?(thread),
         actor_opts = proactive_actor_opts(socket),
         {:ok, result} <- FactoryHarnessUi.Proactive.accept_offer(draft, raw_idx, actor_opts) do
      case result do
        %{kind: "update_knowledge", filename: filename} ->
          {:noreply,
           socket
           |> load_thread_details(thread.id)
           |> open_knowledge_file(filename)
           |> put_flash(:info, "Applied scout update to #{filename}.")}

        %{kind: "discuss_in_thread", parent_message: parent_msg, seed_prompt: seed_prompt} ->
          {:noreply,
           socket
           |> load_thread_details(thread.id)
           |> assign(
             sidebar_mode: :message_thread,
             sidebar_message_id: parent_msg.id,
             thread_reply_body: seed_prompt
           )
           |> put_flash(:info, "Opened side thread with scout insight.")}

        %{kind: "start_new_channel", new_thread: new_thread} ->
          {:noreply,
           socket
           |> put_flash(
             :info,
             "Created linked #{new_thread.thread_type} channel ##{new_thread.slug}."
           )
           |> push_patch(to: ~p"/workspaces/#{thread.workspace_id}/threads/#{new_thread.id}")}
      end
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not apply scout offer.")}
    end
  end

  def handle_event("snooze_proactive_draft", %{"draft_id" => raw_id} = params, socket) do
    days =
      case Integer.parse(to_string(params["days"] || "7")) do
        {n, ""} when n in 1..90 -> n
        _ -> 7
      end

    with {draft_id, ""} <- Integer.parse(to_string(raw_id)),
         %FactoryHarnessUi.Proactive.Draft{} = draft <-
           FactoryHarnessUi.Proactive.get_draft(draft_id),
         %Thread{} = thread <- socket.assigns.active_thread,
         true <- draft.thread_id == thread.id and workspace_writable?(thread),
         until_dt = DateTime.add(DateTime.utc_now(), days * 86_400, :second),
         {:ok, _} <-
           FactoryHarnessUi.Proactive.snooze_draft(
             draft,
             until_dt,
             nil,
             proactive_actor_opts(socket)
           ) do
      {:noreply,
       socket
       |> maybe_reload_proactive()
       |> put_flash(:info, "Snoozed for #{days} days.")}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("dismiss_proactive_draft", %{"draft_id" => raw_id, "reason" => reason}, socket) do
    with {draft_id, ""} <- Integer.parse(to_string(raw_id)),
         %FactoryHarnessUi.Proactive.Draft{} = draft <-
           FactoryHarnessUi.Proactive.get_draft(draft_id),
         %Thread{} = thread <- socket.assigns.active_thread,
         true <- draft.thread_id == thread.id and workspace_writable?(thread),
         {:ok, _} <-
           FactoryHarnessUi.Proactive.dismiss_draft(draft, reason, proactive_actor_opts(socket)) do
      {:noreply,
       socket
       |> maybe_reload_proactive()
       |> put_flash(:info, "Dismissed (#{String.replace(reason, "_", " ")}).")}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("reset_model_sessions", params, socket) do
    case socket.assigns.active_thread do
      %Thread{} = thread ->
        scope_opts =
          case parse_int(params["parent_id"]) do
            pid when is_integer(pid) -> [scope_parent_id: pid]
            _ -> []
          end

        {count, _} =
          FactoryHarnessUi.Threads.ModelThreadSession.reset_thread(thread.id, scope_opts)

        notice =
          if count > 0,
            do:
              "Cleared #{count} warm model session#{if count == 1, do: "", else: "s"}. Next turn will start fresh.",
            else: "Model sessions are already fresh."

        {:noreply,
         socket
         |> put_flash(:info, notice)
         |> load_thread_details(thread.id)}

      _ ->
        {:noreply, socket}
    end
  end

  # --- Workspace Events ---

  def handle_event("open_workspace_modal", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_workspace_modal, true)
     |> assign(:workspace_error, nil)
     |> assign(:workspace_form, %{"name" => "", "repo_path" => ""})}
  end

  def handle_event("close_workspace_modal", _params, socket) do
    {:noreply, assign(socket, :show_workspace_modal, false)}
  end

  def handle_event("create_workspace", %{"workspace" => params}, socket) do
    name = String.trim(params["name"] || "")
    raw_paths = params["repo_path"] || ""

    repo_paths =
      raw_paths
      |> String.split([",", "\n"], trim: true)
      |> Enum.map(&(&1 |> String.trim() |> Path.expand()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    case Workspaces.create_workspace(%{name: name, repo_paths: repo_paths}) do
      {:ok, workspace} ->
        {:noreply,
         socket
         |> assign(:show_workspace_modal, false)
         |> assign(:workspace_error, nil)
         |> assign(:workspace_form, %{"name" => "", "repo_path" => ""})
         |> put_flash(:info, "Workspace \"#{workspace.name}\" created")
         |> push_patch(to: ~p"/workspaces/#{workspace.id}")}

      {:error, changeset} ->
        error_msg = format_changeset_errors(changeset)

        {:noreply,
         socket
         |> assign(:workspace_form, %{"name" => name, "repo_path" => raw_paths})
         |> assign(:workspace_error, error_msg)}
    end
  end

  # --- Workspace Repositories Management & Thread Retargeting ---

  def handle_event("dismiss_repo_feedback", _params, socket) do
    {:noreply, assign(socket, :repo_feedback, nil)}
  end

  def handle_event("refresh_repo_statuses", _params, socket) do
    case socket.assigns.active_workspace do
      %Workspace{} = ws ->
        fresh_ws = Workspaces.get_workspace!(ws.id)

        {:noreply,
         socket
         |> assign(:active_workspace, fresh_ws)
         |> assign(:repo_statuses, Workspaces.list_repo_statuses(fresh_ws))
         |> assign(:repo_feedback, %{tone: :success, message: "Repository statuses refreshed."})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("change_add_repo", %{"repo" => %{"path" => path}}, socket) do
    {:noreply,
     socket
     |> assign(:add_repo_input, path)
     |> assign(:add_repo_error, nil)}
  end

  def handle_event("add_workspace_repo", %{"repo" => %{"path" => raw_path}}, socket) do
    case socket.assigns.active_workspace do
      %Workspace{} = ws ->
        fresh_ws = Workspaces.get_workspace!(ws.id)

        case Workspaces.add_repo_path(fresh_ws, raw_path) do
          {:ok, updated_ws} ->
            added_path = List.last(updated_ws.repo_paths)

            {:noreply,
             socket
             |> assign(:active_workspace, updated_ws)
             |> assign(:workspaces, Workspaces.list_workspaces())
             |> assign(:repo_statuses, Workspaces.list_repo_statuses(updated_ws))
             |> assign(:add_repo_input, "")
             |> assign(:add_repo_error, nil)
             |> assign(:repo_feedback, %{
               tone: :success,
               message: "Added #{Helpers.repo_basename(added_path)} to #{updated_ws.name}."
             })}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:add_repo_input, raw_path)
             |> assign(:add_repo_error, format_repo_error(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("open_replace_repo", %{"path" => path}, socket) do
    {:noreply,
     socket
     |> assign(:replacing_repo_path, path)
     |> assign(:replace_repo_form, %{"new_path" => "", "retarget_threads" => "true"})
     |> assign(:replace_repo_error, nil)
     |> assign(:confirming_remove_path, nil)}
  end

  def handle_event("cancel_replace_repo", _params, socket) do
    {:noreply,
     socket
     |> assign(:replacing_repo_path, nil)
     |> assign(:replace_repo_form, %{"new_path" => "", "retarget_threads" => "true"})
     |> assign(:replace_repo_error, nil)}
  end

  def handle_event("change_replace_repo", %{"replace" => params}, socket) do
    form = %{
      "new_path" => Map.get(params, "new_path", ""),
      "retarget_threads" => Map.get(params, "retarget_threads", "true")
    }

    {:noreply,
     socket
     |> assign(:replace_repo_form, form)
     |> assign(:replace_repo_error, nil)}
  end

  def handle_event("submit_replace_repo", %{"replace" => params}, socket) do
    case socket.assigns.active_workspace do
      %Workspace{} = ws ->
        fresh_ws = Workspaces.get_workspace!(ws.id)
        old_path = params["old_path"] || socket.assigns.replacing_repo_path || ""
        new_path = params["new_path"] || ""
        retarget_threads? = params["retarget_threads"] != "false"

        case Workspaces.replace_repo_path(fresh_ws, old_path, new_path,
               retarget_threads: retarget_threads?
             ) do
          {:ok, updated_ws, retargeted_count} ->
            new_base = Helpers.repo_basename(String.trim(new_path))
            old_base = Helpers.repo_basename(old_path)

            retarget_note =
              cond do
                retargeted_count == 1 -> " Retargeted 1 open thread."
                retargeted_count > 1 -> " Retargeted #{retargeted_count} open threads."
                true -> ""
              end

            {:noreply,
             socket
             |> assign(:active_workspace, updated_ws)
             |> assign(:workspaces, Workspaces.list_workspaces())
             |> assign(:threads, Threads.list_threads(updated_ws.id))
             |> assign(:repo_statuses, Workspaces.list_repo_statuses(updated_ws))
             |> assign(:replacing_repo_path, nil)
             |> assign(:replace_repo_form, %{"new_path" => "", "retarget_threads" => "true"})
             |> assign(:replace_repo_error, nil)
             |> assign(:repo_feedback, %{
               tone: :success,
               message: "Replaced #{old_base} with #{new_base}.#{retarget_note}"
             })}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:replace_repo_form, %{
               "new_path" => new_path,
               "retarget_threads" => if(retarget_threads?, do: "true", else: "false")
             })
             |> assign(:replace_repo_error, format_repo_error(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("request_remove_repo", %{"path" => path}, socket) do
    case socket.assigns.active_workspace do
      %Workspace{} = ws ->
        fresh_ws = Workspaces.get_workspace!(ws.id)
        statuses = Workspaces.list_repo_statuses(fresh_ws)
        entry = Enum.find(statuses, &(&1.path == path))

        cond do
          is_nil(entry) ->
            {:noreply,
             socket
             |> assign(:repo_statuses, statuses)
             |> assign(:repo_feedback, %{
               tone: :error,
               message: format_repo_error(:not_found)
             })}

          length(statuses) <= 1 ->
            {:noreply,
             socket
             |> assign(:repo_statuses, statuses)
             |> assign(:repo_feedback, %{
               tone: :error,
               message: format_repo_error(:last_repository)
             })}

          entry.active_thread_count > 0 ->
            {:noreply,
             socket
             |> assign(:repo_statuses, statuses)
             |> assign(:confirming_remove_path, path)
             |> assign(:replacing_repo_path, nil)
             |> assign(:replace_repo_error, nil)}

          true ->
            {:noreply, do_remove_workspace_repo(socket, fresh_ws, path)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel_remove_repo", _params, socket) do
    {:noreply, assign(socket, :confirming_remove_path, nil)}
  end

  def handle_event("confirm_remove_repo", %{"path" => path}, socket) do
    case socket.assigns.active_workspace do
      %Workspace{} = ws ->
        fresh_ws = Workspaces.get_workspace!(ws.id)
        {:noreply, do_remove_workspace_repo(socket, fresh_ws, path)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("change_thread_repo_target", %{"repo_path" => path}, socket) do
    {:noreply,
     socket
     |> assign(:thread_repo_target, path)
     |> assign(:thread_repo_error, nil)}
  end

  def handle_event("retarget_thread_repo", %{"repo_path" => new_repo_path}, socket) do
    case socket.assigns.active_thread do
      %Thread{} = thread ->
        case Threads.retarget_repo(thread, new_repo_path) do
          {:ok, updated_thread} ->
            {:noreply,
             socket
             |> assign(:thread_repo_error, nil)
             |> load_thread_details(updated_thread.id)
             |> refresh_sidebar_git_changes()
             |> put_flash(
               :info,
               "Thread retargeted to #{Helpers.repo_basename(updated_thread.repo_path)}."
             )}

          {:error, reason} ->
            {:noreply, assign(socket, :thread_repo_error, format_repo_error(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # --- Sidebar & Thread Navigation Events ---

  def handle_event("toggle_needs_filter", _params, socket) do
    {:noreply,
     socket
     |> assign(:needs_filter, !socket.assigns.needs_filter)
     |> assign(:unread_filter, false)
     |> assign(:thread_filter_menu_open?, false)}
  end

  def handle_event("set_thread_type_filter", %{"type" => type}, socket) do
    filter = if type in ["all", "spec", "research", "design"], do: type, else: "all"

    {:noreply,
     socket
     |> assign(:type_filter, filter)
     |> assign(:thread_filter_menu_open?, false)}
  end

  def handle_event("toggle_thread_filter_menu", _params, socket) do
    {:noreply,
     socket
     |> assign(:thread_filter_menu_open?, not socket.assigns.thread_filter_menu_open?)
     |> assign(:profile_popover_open?, false)}
  end

  def handle_event("set_sidebar_filter", %{"filter" => filter}, socket) do
    socket =
      case filter do
        "all" ->
          socket
          |> assign(:type_filter, "all")
          |> assign(:needs_filter, false)
          |> assign(:unread_filter, false)

        "unread" ->
          socket
          |> assign(:type_filter, "all")
          |> assign(:needs_filter, false)
          |> assign(:unread_filter, true)

        "needs" ->
          socket
          |> assign(:type_filter, "all")
          |> assign(:needs_filter, true)
          |> assign(:unread_filter, false)

        type when type in ["spec", "research", "design"] ->
          socket
          |> assign(:type_filter, type)
          |> assign(:needs_filter, false)
          |> assign(:unread_filter, false)

        _ ->
          socket
      end

    {:noreply, assign(socket, :thread_filter_menu_open?, false)}
  end

  def handle_event("clear_sidebar_filter", _params, socket) do
    {:noreply,
     socket
     |> assign(:type_filter, "all")
     |> assign(:needs_filter, false)
     |> assign(:unread_filter, false)
     |> assign(:thread_filter_menu_open?, false)}
  end

  def handle_event("toggle_profile_popover", _params, socket) do
    {:noreply,
     socket
     |> assign(:profile_popover_open?, not socket.assigns.profile_popover_open?)
     |> assign(:thread_filter_menu_open?, false)}
  end

  def handle_event("close_sidebar_popovers", _params, socket) do
    {:noreply,
     socket
     |> assign(:thread_filter_menu_open?, false)
     |> assign(:profile_popover_open?, false)}
  end

  def handle_event("open_activity", _params, socket) do
    socket =
      socket
      |> assign(:thread_filter_menu_open?, false)
      |> assign(:profile_popover_open?, false)
      |> assign(:activity_quick_reply_sent, nil)
      |> refresh_global_activity()
      |> assign(:view_mode, :activity)
      |> assign(:page_title, "Global Activity")

    {:noreply, socket}
  end

  def handle_event("set_activity_filter", %{"filter" => filter}, socket)
      when filter in ~w(all needs running unread) do
    {:noreply,
     socket
     |> assign(:activity_filter, filter)
     |> assign(:activity_quick_reply_sent, nil)
     |> select_visible_activity()}
  end

  def handle_event("set_activity_workspace", %{"workspace_id" => "all"}, socket) do
    {:noreply,
     socket
     |> assign(:activity_workspace_id, nil)
     |> assign(:activity_quick_reply_sent, nil)
     |> select_visible_activity()}
  end

  def handle_event("set_activity_workspace", %{"workspace_id" => id_str}, socket) do
    {:noreply,
     socket
     |> assign(:activity_workspace_id, parse_int(id_str))
     |> assign(:activity_quick_reply_sent, nil)
     |> select_visible_activity()}
  end

  def handle_event("reset_activity_filters", _params, socket) do
    {:noreply,
     socket
     |> assign(:activity_filter, "all")
     |> assign(:activity_workspace_id, nil)
     |> assign(:activity_quick_reply_sent, nil)
     |> select_visible_activity()}
  end

  def handle_event("select_activity_item", %{"id" => id_str}, socket) do
    {:noreply,
     socket
     |> assign(:activity_selected_id, parse_int(id_str))
     |> assign(:activity_quick_reply_sent, nil)
     |> select_visible_activity()}
  end

  def handle_event("mark_activity_read", %{"id" => id_str}, socket) do
    case selected_activity_thread(socket, parse_int(id_str)) do
      %Thread{id: id} -> {:noreply, mark_activity_read(socket, [id])}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("mark_all_activity_read", _params, socket) do
    if socket.assigns.view_mode == :activity do
      active_ids = MapSet.new(Threads.list_all_active_threads(), & &1.id)

      ids =
        for t <- socket.assigns.global_activity_items,
            t.id in active_ids,
            t.id in socket.assigns.unread_thread_ids,
            do: t.id

      {:noreply, mark_activity_read(socket, ids)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("clear_thread_alert", params, socket) do
    id = parse_int(params["id"])
    target = socket.assigns.active_thread

    if match?(%Thread{id: ^id}, target) do
      {:noreply, clear_displayed_alert(socket, target, params["revision"])}
    else
      {:noreply, socket}
    end
  end

  def handle_event("clear_activity_alert", params, socket) do
    thread = selected_activity_thread(socket, parse_int(params["id"]))
    {:noreply, clear_displayed_alert(socket, thread, params["revision"])}
  end

  def handle_event("clear_all_activity_alerts", params, socket) do
    if socket.assigns.view_mode == :activity and is_binary(params["alerts"]) do
      shown = params["alerts"] |> String.split(",") |> MapSet.new()
      ws_filter = socket.assigns.activity_workspace_id

      targets =
        for thread <- Threads.list_all_active_threads(),
            is_nil(ws_filter) or thread.workspace_id == ws_filter,
            Helpers.needs_attention?(thread),
            MapSet.member?(shown, "#{thread.id}:#{thread.alert_revision}"),
            do: thread

      {:ok, ids} = Threads.clear_current_alerts(targets, exclude: self())
      {:noreply, apply_cleared_alerts(socket, ids)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("dismiss_builder_error", _params, socket) do
    {:noreply, assign(socket, :builder_error, nil)}
  end

  def handle_event("dismiss_thread_repo_error", _params, socket) do
    {:noreply, assign(socket, :thread_repo_error, nil)}
  end

  def handle_event(
        "send_activity_quick_reply",
        %{"reply" => %{"thread_id" => tid_str, "body" => raw_body}},
        socket
      ) do
    with body when body != "" <- String.trim(raw_body || ""),
         %Thread{} = thread <- selected_activity_thread(socket, parse_int(tid_str)),
         true <- workspace_writable?(thread) do
      author = current_user_author(socket, thread.workspace)

      attrs = %{
        role: "user",
        author: author,
        author_profile_id: socket.assigns.profile_id,
        kind: "chat",
        body: body
      }

      # This view refreshes directly. Its own queued broadcasts would mark the reply unread.
      case Threads.create_message(thread, attrs, exclude: self()) do
        {:ok, message} ->
          socket =
            socket
            |> assign(:activity_quick_reply_sent, message.id)
            |> mark_activity_read([thread.id])

          {:noreply, socket}

        _ ->
          {:noreply, put_flash(socket, :error, "Could not send reply")}
      end
    else
      false -> {:noreply, read_only_notice(socket)}
      nil -> {:noreply, put_flash(socket, :error, "Select the thread again before replying.")}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_finished_threads", _params, socket) do
    {:noreply, assign(socket, :show_finished_threads, not socket.assigns.show_finished_threads)}
  end

  def handle_event("toggle_git_changes_panel", _params, socket) do
    next_open? = not socket.assigns.git_panel_open?

    socket =
      socket
      |> assign(:git_panel_open?, next_open?)
      |> then(fn s -> if next_open?, do: refresh_sidebar_git_changes(s), else: s end)

    {:noreply, socket}
  end

  def handle_event("open_sidebar_git_file", %{"path" => path} = params, socket) do
    case socket.assigns.sidebar_git_changes do
      %{source: :run, run_id: run_id} ->
        socket =
          if socket.assigns.view_mode == :thread do
            socket
          else
            socket
            |> cancel_search_timer()
            |> invalidate_search_submission()
            |> return_to_thread()
          end

        handle_event("open_diff", %{"run_id" => to_string(run_id), "path" => path}, socket)

      %{source: :workspace, checkout: checkout, files: files} ->
        file =
          Enum.find(files, fn file ->
            file.path == path and
              (is_nil(params["group"]) or to_string(file.change.group) == params["group"])
          end)

        cond do
          is_nil(file) ->
            {:noreply, refresh_sidebar_git_changes(socket)}

          socket.assigns.view_mode == :thread and not is_nil(socket.assigns.active_thread) ->
            {:noreply, open_workspace_diff(socket, checkout, file)}

          true ->
            target = %{checkout_id: checkout.id, change: file.change}
            {:noreply, show_workspace_view(socket, :changes, target)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # --- Research Notes, Design Artifacts & Linked Handoff Events ---

  def handle_event(
        event,
        _params,
        %{assigns: %{editor_content: current, editor_saved_content: saved}} = socket
      )
      when current != saved and
             event in [
               "create_research_note",
               "studio_expand",
               "toggle_design_artifacts",
               "open_design_artifacts",
               "open_design_brief",
               "preview_design_screen",
               "update_design_package_path",
               "open_handoff_modal",
               "submit_handoff"
             ] do
    message = "Save or discard your note edits before continuing."

    case event do
      "submit_handoff" -> {:noreply, assign(socket, :handoff_error, message)}
      _ -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("toggle_research_notes", _params, socket) do
    cond do
      socket.assigns.sidebar_mode in [:file_view, :file_edit, :research_notes] ->
        if file_has_changes?(socket.assigns) do
          {:noreply, assign(socket, :pending_discard, %{event: "close_sidebar", params: %{}})}
        else
          {:noreply, close_file_sidebar(socket)}
        end

      true ->
        case socket.assigns.spec_files do
          [first | _] ->
            {:noreply, open_sidebar_file_socket(socket, first.name, :file_view)}

          [] ->
            {:noreply,
             socket
             |> assign(:sidebar_mode, :research_notes)
             |> assign(:sidebar_file, nil)
             |> clear_run_param()}
        end
    end
  end

  def handle_event("toggle_new_note_form", _params, socket) do
    {:noreply,
     socket
     |> assign(:new_note_open?, !socket.assigns.new_note_open?)
     |> assign(:new_note_name, "")
     |> assign(:new_note_error, nil)}
  end

  def handle_event("create_research_note", params, socket) do
    thread = socket.assigns.active_thread
    raw_name = get_in(params, ["note", "filename"]) || params["filename"] || ""
    trimmed = String.trim(raw_name)

    cond do
      is_nil(thread) ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      trimmed == "" ->
        {:noreply, assign(socket, :new_note_error, "Enter a note filename (e.g. findings.md).")}

      true ->
        case SpecFiles.create_note(thread, trimmed, "# #{Path.rootname(trimmed)}\n\n") do
          {:ok, path} ->
            filename = Path.basename(path)
            Search.reindex_thread(thread.id)

            socket =
              socket
              |> assign(:new_note_open?, false)
              |> assign(:new_note_name, "")
              |> assign(:new_note_error, nil)
              |> refresh_spec_files(thread)
              |> open_sidebar_file_socket(
                filename,
                if(socket.assigns.active_workspace.sync_mode == "linked",
                  do: :file_view,
                  else: :file_edit
                )
              )
              |> then(&assign(&1, :new_shared_note_revision, &1.assigns.editor_revision))
              |> put_flash(:info, "Created #{filename}")

            {:noreply, socket}

          {:error, :eexist} ->
            filename =
              if String.ends_with?(String.downcase(trimmed), ".md"),
                do: trimmed,
                else: "#{trimmed}.md"

            {:noreply,
             socket
             |> assign(:new_note_open?, false)
             |> assign(:new_note_error, nil)
             |> open_sidebar_file_socket(filename, :file_view)}

          {:error, :invalid_filename} ->
            {:noreply,
             assign(
               socket,
               :new_note_error,
               "Use a plain filename without slashes (e.g. notes.md)."
             )}

          {:error, reason} ->
            {:noreply,
             assign(socket, :new_note_error, "Could not create note: #{inspect(reason)}")}
        end
    end
  end

  def handle_event("pin_to_findings", %{"message_id" => id_param}, socket) do
    thread = socket.assigns.active_thread
    msg_id = parse_int(id_param)
    msg = Enum.find(socket.assigns.messages, &(&1.id == msg_id))

    cond do
      is_nil(thread) or is_nil(msg) ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      true ->
        chunk = String.trim(msg.body || "")

        case SpecFiles.append_to_file(thread, "findings.md", chunk) do
          {:ok, _path} ->
            Search.reindex_thread(thread.id)

            socket =
              socket
              |> refresh_spec_files(thread)
              |> put_flash(:info, "Pinned excerpt to findings.md")

            {:noreply, socket}

          {:error, reason} ->
            {:noreply,
             put_flash(socket, :error, "Could not pin to findings.md: #{inspect(reason)}")}
        end
    end
  end

  def handle_event("pin_ref_to_findings", %{"ref" => ref}, socket) do
    thread = socket.assigns.active_thread
    trimmed = String.trim(ref || "")

    cond do
      is_nil(thread) or trimmed == "" ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      true ->
        case SpecFiles.append_to_file(thread, "findings.md", "- `#{trimmed}`") do
          {:ok, _path} ->
            Search.reindex_thread(thread.id)

            {:noreply,
             socket
             |> refresh_spec_files(thread)
             |> put_flash(:info, "Pinned #{trimmed} to findings.md")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Could not pin reference: #{inspect(reason)}")}
        end
    end
  end

  def handle_event("studio_" <> action, params, socket),
    do:
      {:noreply,
       socket |> assign(:header_popover, nil) |> then(&DesignStudio.event(action, params, &1))}

  def handle_event("design_suggest", params, socket),
    do: {:noreply, DesignStudio.event("suggest", params, socket)}

  def handle_event("toggle_design_artifacts", _params, socket) do
    if socket.assigns.sidebar_mode in [:design_artifacts, :design_preview] do
      {:noreply,
       socket
       |> assign(:sidebar_mode, nil)
       |> assign(:design_preview_screen_id, nil)}
    else
      {:noreply,
       socket
       |> assign(:sidebar_mode, :design_artifacts)
       |> assign(:design_preview_screen_id, nil)
       |> clear_run_param()}
    end
  end

  def handle_event("open_design_artifacts", _params, socket) do
    {:noreply,
     socket
     |> assign(:sidebar_mode, :design_artifacts)
     |> assign(:design_preview_screen_id, nil)
     |> clear_run_param()}
  end

  def handle_event("open_design_brief", _params, socket) do
    {:noreply,
     socket
     |> assign(:sidebar_mode, :design_artifacts)
     |> assign(:design_preview_screen_id, nil)
     |> assign(:design_brief_open?, true)
     |> clear_run_param()}
  end

  def handle_event("toggle_design_brief", _params, socket) do
    {:noreply, assign(socket, :design_brief_open?, !socket.assigns.design_brief_open?)}
  end

  def handle_event("preview_design_screen", %{"screen_id" => screen_id}, socket) do
    {:noreply,
     socket
     |> assign(:sidebar_mode, :design_preview)
     |> assign(:design_preview_screen_id, screen_id)
     |> clear_run_param()}
  end

  def handle_event("back_to_design_artifacts", _params, socket) do
    {:noreply,
     socket
     |> assign(:sidebar_mode, :design_artifacts)
     |> assign(:design_preview_screen_id, nil)}
  end

  def handle_event("set_design_preview_viewport", %{"viewport" => viewport}, socket) do
    vp = if viewport == "1440", do: "1440", else: "1280"
    {:noreply, assign(socket, :design_preview_viewport, vp)}
  end

  def handle_event("toggle_design_path_editor", _params, socket) do
    thread = socket.assigns.active_thread

    {:noreply,
     socket
     |> assign(:header_popover, nil)
     |> assign(:editing_design_path?, !socket.assigns.editing_design_path?)
     |> assign(:design_path_input, (thread && thread.design_package_path) || "")}
  end

  def handle_event("update_design_package_path", %{"design_package_path" => raw_path}, socket) do
    thread = socket.assigns.active_thread

    if is_nil(thread) do
      {:noreply, socket}
    else
      case Threads.update_design_package_path(thread, raw_path) do
        {:ok, updated} ->
          pkg = DesignArtifacts.inspect_package(updated.design_package_path)

          socket =
            socket
            |> assign(:active_thread, updated)
            |> DesignStudio.reset()
            |> DesignStudio.load(updated, pkg)
            |> assign(:design_path_input, updated.design_package_path || "")
            |> assign(:editing_design_path?, false)
            |> then(fn s ->
              if pkg.valid? do
                s
                |> assign(:sidebar_mode, :design_artifacts)
                |> put_flash(:info, "Linked design package (#{length(pkg.screens)} screens)")
              else
                put_flash(s, :info, "Updated design package path")
              end
            end)

          {:noreply, socket}

        {:error, changeset} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Could not update design package path: #{format_changeset_errors(changeset)}"
           )}
      end
    end
  end

  def handle_event("open_handoff_modal", params, socket) do
    thread = socket.assigns.active_thread

    if is_nil(thread) do
      {:noreply, socket}
    else
      target_type = if params["target"] == "design", do: "design", else: "spec"
      summary = Threads.handoff_conversation(thread)
      artifacts = Threads.list_handoff_artifacts(thread)

      default_selected =
        artifacts
        |> Enum.filter(&(&1.default_selected == true))
        |> Enum.map(& &1.id)

      suffix = if target_type == "design", do: "design", else: "spec"
      default_title = "#{thread.title} #{suffix}"

      form = %{
        "title" => default_title,
        "repo_path" => thread.repo_path,
        "summary" => summary,
        "selected_artifacts" => default_selected
      }

      socket =
        socket
        |> assign(:header_popover, nil)
        |> reset_model_control()
        |> reset_handoff_modal()
        |> assign(:handoff_modal_open, true)
        |> assign(:handoff_target_type, target_type)
        |> assign(:handoff_form, form)
        |> assign(:handoff_artifacts, artifacts)
        |> assign(:handoff_utility_workspace, socket.assigns.active_workspace)

      {:noreply, socket}
    end
  end

  def handle_event("close_handoff_modal", _params, socket) do
    {:noreply, reset_handoff_modal(socket)}
  end

  def handle_event("regenerate_handoff_summary", _params, socket) do
    thread = socket.assigns.active_thread
    ws = socket.assigns.handoff_utility_workspace

    if is_nil(thread) or not socket.assigns.handoff_modal_open do
      {:noreply, socket}
    else
      selected =
        case socket.assigns.handoff_form["selected_artifacts"] do
          list when is_list(list) -> list
          _ -> []
        end

      {:noreply,
       socket
       |> assign(:handoff_pending_summary, nil)
       |> start_handoff_synthesis(thread, ws, socket.assigns.handoff_target_type, selected)}
    end
  end

  def handle_event("apply_handoff_synthesis", _params, socket) do
    case socket.assigns.handoff_pending_summary do
      pending when is_binary(pending) and pending != "" ->
        form = Map.put(socket.assigns.handoff_form, "summary", pending)

        {:noreply,
         socket
         |> assign(:handoff_form, form)
         |> assign(:handoff_summary_dirty?, false)
         |> assign(:handoff_pending_summary, nil)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("handoff_form_change", %{"handoff" => params} = event, socket) do
    selected =
      case params["selected_artifacts"] do
        list when is_list(list) -> list
        _ -> []
      end

    prev_summary = socket.assigns.handoff_form["summary"] || ""
    # Consecutive checkbox changes can both carry the old textarea value.
    next_summary =
      case event["_target"] do
        ["handoff", "summary"] -> params["summary"] || ""
        nil -> params["summary"] || prev_summary
        _ -> prev_summary
      end

    dirty? = socket.assigns.handoff_summary_dirty? or next_summary != prev_summary

    selection_changed? =
      MapSet.new(selected) != MapSet.new(socket.assigns.handoff_form["selected_artifacts"] || [])

    {socket, summary} =
      if selection_changed? do
        # Discard any generated summary based on the old selection, including late replies.
        summary =
          if dirty?,
            do: next_summary,
            else: Threads.handoff_conversation(socket.assigns.active_thread)

        {reset_handoff_synthesis(socket), summary}
      else
        {socket, next_summary}
      end

    form =
      socket.assigns.handoff_form
      |> Map.merge(%{
        "title" => params["title"] || "",
        "repo_path" => params["repo_path"] || socket.assigns.handoff_form["repo_path"],
        "summary" => summary,
        "selected_artifacts" => selected
      })

    {:noreply,
     socket
     |> assign(:handoff_form, form)
     |> assign(:handoff_summary_dirty?, dirty?)}
  end

  def handle_event("submit_handoff", %{"handoff" => params}, socket) do
    source = socket.assigns.active_thread
    ws = socket.assigns.active_workspace

    if is_nil(source) or is_nil(ws) do
      {:noreply, socket}
    else
      target_type =
        if (params["target_type"] || socket.assigns.handoff_target_type) == "design",
          do: "design",
          else: "spec"

      selected =
        case Map.get(params, "selected_artifacts") do
          list when is_list(list) -> list
          _ -> []
        end

      attrs = %{
        title: String.trim(params["title"] || ""),
        repo_path: params["repo_path"] || source.repo_path,
        summary: params["summary"] || "",
        selected_artifacts: selected
      }

      result =
        if target_type == "design" do
          Threads.spawn_design_from_thread(source, attrs)
        else
          Threads.spawn_spec_from_thread(source, attrs)
        end

      case result do
        {:ok, new_thread} ->
          label = if target_type == "design", do: "Design", else: "Spec"

          {:noreply,
           socket
           |> reset_handoff_modal()
           |> refresh_workspace_threads()
           |> put_flash(:info, "Created linked #{label} thread ##{new_thread.slug}")
           |> push_patch(to: ~p"/workspaces/#{ws.id}/threads/#{new_thread.id}")}

        {:error, changeset} ->
          {:noreply, assign(socket, :handoff_error, format_changeset_errors(changeset))}
      end
    end
  end

  def handle_event("quick_start_change", %{"quick" => params}, socket) do
    ws = socket.assigns.active_workspace

    if ws && params["workspace_id"] == to_string(ws.id) do
      {:noreply,
       assign(socket,
         quick_start_prompt: params["prompt"] || "",
         quick_start_repo: params["repo_path"] || "",
         quick_start_error: nil
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("set_quick_start_type", %{"type" => type}, socket)
      when type in ~w(spec research design) do
    {:noreply, assign(socket, quick_start_type: type, quick_start_error: nil)}
  end

  def handle_event("quick_start_thread", %{"quick" => params}, socket) do
    active = socket.assigns.active_workspace
    prompt = String.trim(params["prompt"] || "")
    type = socket.assigns.quick_start_type
    repo = params["repo_path"] || ""
    ws = active && Workspaces.get_workspace(active.id)

    cond do
      is_nil(ws) or params["workspace_id"] != to_string(ws.id) ->
        {:noreply,
         put_flash(socket, :error, "The workspace changed. Reopen it before starting a thread.")}

      repo not in ws.repo_paths or not File.dir?(repo) ->
        {:noreply,
         assign(socket,
           active_workspace: ws,
           quick_start_prompt: prompt,
           quick_start_repo: repo,
           quick_start_error: "Choose an available repository in this workspace and try again."
         )}

      prompt == "" ->
        {:noreply,
         assign(socket,
           quick_start_prompt: "",
           quick_start_repo: repo,
           quick_start_error: "Describe what you want to work on to start a thread."
         )}

      true ->
        title = derive_quick_start_title(prompt, type)
        thread_params = %{"thread_type" => type, "repo_path" => repo}
        attrs = new_thread_attrs(ws, title, thread_params, ws.default_planner)

        creating =
          assign(socket,
            customizing_proposal: nil,
            pending_new_thread_epic_id: nil,
            new_thread_error: nil
          )

        {:noreply, result} =
          create_thread_from_attrs(creating, ws, attrs, prompt, :full, thread_params)

        case result.assigns.new_thread_error do
          nil ->
            {:noreply, reset_quick_start(result)}

          error ->
            {:noreply,
             assign(socket,
               quick_start_prompt: prompt,
               quick_start_repo: repo,
               quick_start_error: error
             )}
        end
    end
  end

  def handle_event("start_new_thread", _params, socket) do
    ws = Workspaces.get_workspace!(socket.assigns.active_workspace.id)

    form = %{
      "thread_type" => "spec",
      "title" => "",
      "prompt" => "",
      "design_package_path" => "",
      "repo_path" => List.first(ws.repo_paths) || "",
      "planner" => ws.default_planner,
      "builder" => ws.default_builder,
      "reviewer" => ws.default_reviewer
    }

    {:noreply,
     socket
     |> reset_model_control()
     |> assign(:active_workspace, ws)
     |> assign(:view_mode, :new_thread)
     |> assign(:customizing_proposal, nil)
     |> assign(:pending_new_thread_epic_id, nil)
     |> assign(:new_thread_form, form)
     |> assign(:new_thread_error, nil)
     |> assign(:page_title, "New spec thread")
     |> close_planner_other()}
  end

  def handle_event("cancel_new_thread", _params, socket) do
    title =
      if socket.assigns.active_thread,
        do: "##{socket.assigns.active_thread.slug}",
        else: socket.assigns.active_workspace.name

    {:noreply,
     socket
     |> return_to_thread()
     |> assign(:customizing_proposal, nil)
     |> assign(:pending_new_thread_epic_id, nil)
     |> assign(:page_title, title)}
  end

  # Keeps every entered new-thread value in assigns on any field change,
  # so a background catalog refresh re-rendering the menu cannot reset
  # an unsaved form. The "Other workhorse model…" sentinel is never
  # stored as the planner value.
  def handle_event("new_thread_change", params, socket) do
    thread_params = params["thread"] || %{}
    form = Map.merge(socket.assigns.new_thread_form || %{}, thread_params)

    socket =
      case params["workhorse_model"] || thread_params["workhorse_model"] do
        typed when is_binary(typed) -> assign(socket, :planner_other_value, typed)
        _ -> socket
      end

    if thread_params["planner"] == PlannerSelection.other_workhorse_sentinel() do
      previous =
        if socket.assigns.planner_other_open? and
             socket.assigns.planner_other_location == "new-thread" and
             socket.assigns.planner_other_previous do
          socket.assigns.planner_other_previous
        else
          socket.assigns.new_thread_form["planner"]
        end

      {:noreply,
       socket
       |> assign(:new_thread_form, Map.put(form, "planner", previous))
       |> open_planner_other("new-thread", previous)}
    else
      socket =
        if socket.assigns.planner_other_location == "new-thread" do
          close_planner_other(socket)
        else
          socket
        end

      {:noreply, assign(socket, :new_thread_form, form)}
    end
  end

  def handle_event("create_thread", %{"thread" => params} = all_params, socket) do
    ws = Workspaces.get_workspace!(socket.assigns.active_workspace.id)
    title = String.trim(params["title"] || "")
    prompt = String.trim(params["prompt"] || "")

    mode =
      case all_params["planning_mode"] || params["planning_mode"] do
        "fast" -> :fast
        _ -> :full
      end

    planner_param = params["planner"]

    if planner_param == PlannerSelection.other_workhorse_sentinel() do
      typed =
        all_params["workhorse_model"] || params["workhorse_model"] ||
          socket.assigns.planner_other_value

      case PlannerSelection.planner_workhorse_value(typed) do
        {:ok, stored} ->
          attrs = new_thread_attrs(ws, title, params, stored)
          create_thread_from_attrs(socket, ws, attrs, prompt, mode, params)

        {:error, message} ->
          previous =
            socket.assigns.planner_other_previous ||
              socket.assigns.new_thread_form["planner"] || ws.default_planner

          form =
            params
            |> Map.put("planner", previous)
            |> Map.put("workhorse_model", typed || "")

          {:noreply,
           socket
           |> assign(:new_thread_form, form)
           |> assign(:planner_other_open?, true)
           |> assign(:planner_other_location, "new-thread")
           |> assign(:planner_other_previous, previous)
           |> assign(:planner_other_value, typed || "")
           |> assign(:planner_other_error, message)
           |> assign(:new_thread_error, message)}
      end
    else
      attrs = new_thread_attrs(ws, title, params, planner_param)
      create_thread_from_attrs(socket, ws, attrs, prompt, mode, params)
    end
  end

  def handle_event("launch_spec_plan", %{"mode" => mode_str}, socket) do
    thread = socket.assigns.active_thread
    mode = if mode_str == "fast", do: :fast, else: :full

    with true <- workspace_writable?(thread),
         {:ok, goal} <- spec_plan_goal(socket, thread) do
      socket = clear_composer(socket)

      case runtime_mod().run_planner(thread, goal, mode: mode) do
        {:ok, _pid} ->
          label = if mode == :fast, do: "Fast spec", else: "Write spec"

          {:noreply,
           socket
           |> load_thread_details(thread.id)
           |> put_flash(:info, "Started #{label}")}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, planner_start_error(reason))}
      end
    else
      false -> {:noreply, read_only_notice(socket)}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Could not send your message.")}
    end
  end

  # --- Pinned File Preview & Direct Markdown Editor Events ---

  def handle_event("create_starter_spec", _params, socket) do
    cond do
      not workspace_writable?(socket.assigns.active_thread) ->
        {:noreply, read_only_notice(socket)}

      planner_active?(socket.assigns.active_thread) ->
        {:noreply, put_flash(socket, :error, "Stop planning before creating a spec manually.")}

      file_has_changes?(socket.assigns) and socket.assigns.sidebar_file != "spec.md" ->
        {:noreply, assign(socket, :pending_discard, %{event: "create_starter_spec", params: %{}})}

      true ->
        {:noreply, do_create_starter_spec(socket)}
    end
  end

  def handle_event("ensure_thread_knowledge_file", %{"filename" => filename}, socket) do
    thread = socket.assigns.active_thread

    cond do
      is_nil(thread) or not ThreadKnowledge.standard_file?(filename) ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      file_has_changes?(socket.assigns) and socket.assigns.sidebar_file != filename ->
        {:noreply,
         assign(socket, :pending_discard, %{
           event: "ensure_thread_knowledge_file",
           params: %{"filename" => filename}
         })}

      true ->
        {:noreply, open_knowledge_file(socket, filename)}
    end
  end

  def handle_event("refresh_thread_summary", _params, socket) do
    thread = socket.assigns.active_thread

    cond do
      is_nil(thread) ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      socket.assigns.sidebar_file != "summary.md" or editor_dirty?(socket.assigns) ->
        {:noreply,
         put_flash(socket, :error, "Save or discard your edits before refreshing summary.md.")}

      true ->
        opts =
          credentials_opts()
          |> Keyword.put(:workspace, socket.assigns.active_workspace)
          |> Keyword.put(:apply, true)

        case ThreadKnowledge.refresh_summary(thread, opts) do
          {:ok, %{source: source}} ->
            msg =
              if source == :llm,
                do: "Refreshed summary.md from thread state.",
                else: "Refreshed summary.md (offline deterministic summary)."

            {:noreply,
             socket
             |> load_thread_details(thread.id)
             |> open_sidebar_file_socket("summary.md", :file_view)
             |> put_flash(:info, msg)}

          {:error, :stale} ->
            {:noreply,
             put_flash(socket, :error, "Summary changed during refresh. Reopen it and try again.")}

          {:error, :read_only} ->
            {:noreply, read_only_notice(socket)}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not refresh summary.md.")}
        end
    end
  end

  def handle_event("open_file", %{"filename" => filename}, socket) do
    if file_has_changes?(socket.assigns) and socket.assigns.sidebar_file != filename do
      {:noreply,
       assign(socket, :pending_discard, %{
         event: "open_file",
         params: %{"filename" => filename}
       })}
    else
      {:noreply, open_sidebar_file_socket(socket, filename, :file_view)}
    end
  end

  def handle_event("edit_file", %{"filename" => filename}, socket) do
    if file_has_changes?(socket.assigns) and socket.assigns.sidebar_file != filename do
      {:noreply,
       assign(socket, :pending_discard, %{
         event: "edit_file",
         params: %{"filename" => filename}
       })}
    else
      {:noreply, open_sidebar_file_socket(socket, filename, :file_edit)}
    end
  end

  def handle_event("switch_to_edit", _params, socket) do
    if workspace_writable?(socket.assigns.active_thread) do
      {:noreply,
       socket
       |> assign(:sidebar_mode, :file_edit)
       |> assign(:file_return_mode, :file_edit)}
    else
      {:noreply, read_only_notice(socket)}
    end
  end

  def handle_event("switch_to_preview", _params, socket) do
    {:noreply,
     socket
     |> assign(:sidebar_mode, :file_view)
     |> assign(:file_return_mode, :file_view)}
  end

  def handle_event("close_sidebar", _params, socket) do
    cond do
      socket.assigns.sidebar_mode == :message_thread ->
        {:noreply,
         socket
         |> assign(:sidebar_mode, nil)
         |> assign(:sidebar_message_id, nil)
         |> assign(:thread_reply_body, "")
         |> assign(:thread_reply_broadcast, false)}

      socket.assigns.sidebar_mode == :planner_thread ->
        {:noreply,
         socket
         |> assign(:sidebar_mode, nil)
         |> assign(:sidebar_planner_message_id, nil)
         |> assign(:planner_stream_entries, [])}

      socket.assigns.sidebar_mode == :run_thread ->
        {:noreply,
         socket
         |> assign(:follow_up_form_open, false)
         |> assign(:follow_up_prompt, "")
         |> clear_run_param()}

      socket.assigns.sidebar_mode == :diff and editor_dirty?(socket.assigns) and
          is_binary(socket.assigns.sidebar_file) ->
        {:noreply,
         socket
         |> assign(:sidebar_mode, Map.get(socket.assigns, :file_return_mode) || :file_view)
         |> clear_run_param()}

      socket.assigns.sidebar_mode in [:file_view, :file_edit] and
          file_has_changes?(socket.assigns) ->
        {:noreply, assign(socket, :pending_discard, %{event: "close_sidebar", params: %{}})}

      true ->
        {:noreply, close_file_sidebar(socket)}
    end
  end

  def handle_event("editor_change", params, socket) do
    cond do
      socket.assigns.active_thread == nil or
        socket.assigns.sidebar_mode not in [:file_view, :file_edit] or
          not is_binary(socket.assigns.sidebar_file) ->
        {:noreply, socket}

      stale_revision_payload?(params, socket.assigns.editor_revision) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "#{socket.assigns.sidebar_file} was reloaded before your last edit arrived. That edit was not applied."
         )}

      true ->
        content = get_in(params, ["file", "content"])

        if is_binary(content) do
          {:noreply, assign(socket, :editor_content, content)}
        else
          {:noreply, socket}
        end
    end
  end

  def handle_event("discard_file_edits", _params, socket) do
    cond do
      socket.assigns.active_thread == nil or not is_binary(socket.assigns.sidebar_file) ->
        {:noreply, socket}

      file_has_changes?(socket.assigns) ->
        {:noreply, assign(socket, :pending_discard, %{event: "discard_file_edits", params: %{}})}

      true ->
        perform_discard_file(socket)
    end
  end

  def handle_event("confirm_discard", _params, socket) do
    case socket.assigns.pending_discard do
      nil ->
        {:noreply, socket}

      pending ->
        socket = assign(socket, :pending_discard, nil)

        case pending do
          %{event: "close_sidebar"} ->
            {:noreply, close_file_sidebar(socket)}

          %{event: "open_file", params: %{"filename" => filename}} ->
            {:noreply, open_sidebar_file_socket(socket, filename, :file_view)}

          %{event: "edit_file", params: %{"filename" => filename}} ->
            {:noreply, open_sidebar_file_socket(socket, filename, :file_edit)}

          %{event: "create_starter_spec"} ->
            {:noreply, do_create_starter_spec(socket)}

          %{event: "ensure_thread_knowledge_file", params: %{"filename" => filename}} ->
            {:noreply, open_knowledge_file(socket, filename)}

          %{event: "discard_file_edits"} ->
            perform_discard_file(socket)

          _ ->
            {:noreply, socket}
        end
    end
  end

  def handle_event("cancel_discard", _params, socket) do
    case socket.assigns.pending_discard do
      nil -> {:noreply, socket}
      _ -> {:noreply, assign(socket, :pending_discard, nil)}
    end
  end

  def handle_event("save_file", params, socket) do
    thread = socket.assigns.active_thread
    filename = socket.assigns.sidebar_file

    cond do
      is_nil(thread) or not is_binary(filename) or
          socket.assigns.sidebar_mode not in [:file_view, :file_edit] ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      stale_revision_payload?(params, socket.assigns.editor_revision) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "#{filename} was reloaded before your last edit arrived. That edit was not applied."
         )}

      true ->
        submitted = get_in(params, ["file", "content"])

        socket =
          if is_binary(submitted), do: assign(socket, :editor_content, submitted), else: socket

        save_file_to_disk(socket, thread, filename)
    end
  end

  def handle_event("overwrite_file", _params, socket) do
    thread = socket.assigns.active_thread
    filename = socket.assigns.sidebar_file

    cond do
      is_nil(thread) or not is_binary(filename) or is_nil(socket.assigns.editor_conflict) ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      filename == "spec.md" and planner_active?(thread) ->
        {:noreply,
         put_flash(socket, :error, "Wait for planning to finish before saving spec.md.")}

      true ->
        case SpecFiles.write_file(thread, filename, socket.assigns.editor_content, :replace) do
          {:ok, _path} ->
            Search.reindex_thread(thread.id)
            {:noreply, mark_file_saved(socket, thread, filename)}

          {:error, reason} ->
            {:noreply,
             put_flash(socket, :error, "Failed to save #{filename}: #{inspect(reason)}")}
        end
    end
  end

  def handle_event("load_disk_file", _params, socket) do
    thread = socket.assigns.active_thread
    filename = socket.assigns.sidebar_file

    if is_nil(thread) or not is_binary(filename) or is_nil(socket.assigns.editor_conflict) do
      {:noreply, socket}
    else
      case SpecFiles.read_file(thread, filename) do
        {:ok, disk} ->
          {:noreply,
           socket
           |> assign(:editor_content, disk)
           |> assign(:editor_saved_content, disk)
           |> assign(:editor_new?, false)
           |> assign(:editor_conflict, nil)
           |> bump_editor_revision()}

        {:error, reason} ->
          {:noreply,
           put_flash(socket, :error, "Could not load #{filename} from disk: #{inspect(reason)}")}
      end
    end
  end

  # --- Diff Viewer Events ---

  def handle_event("open_diff", params, socket) do
    run =
      case params do
        %{"run_id" => id} -> Enum.find(socket.assigns.runs, &(&1.id == parse_int(id)))
        _ -> socket.assigns.latest_run
      end

    selected_path = non_blank(params["path"])

    case run do
      nil ->
        {:noreply,
         socket
         |> enter_diff_drawer()
         |> assign(:diff_data, nil)
         |> assign(:diff_run_id, nil)
         |> assign(:diff_error, "This run is unavailable for this thread.")
         |> assign(:selected_diff_path, nil)
         |> clear_run_param()}

      run ->
        case runtime_mod().diff_summary(run) do
          {:ok, diff_data} ->
            {:noreply,
             socket
             |> enter_diff_drawer()
             |> assign(:diff_data, diff_data)
             |> assign(:diff_run_id, run.id)
             |> assign(:diff_error, nil)
             |> assign(:selected_diff_path, selected_path)
             |> clear_run_param()}

          {:error, reason} ->
            {:noreply,
             socket
             |> enter_diff_drawer()
             |> assign(:diff_data, nil)
             |> assign(:diff_run_id, nil)
             |> assign(:diff_error, "Unable to load diff: #{inspect(reason)}")
             |> assign(:selected_diff_path, nil)
             |> clear_run_param()}
        end
    end
  end

  def handle_event("select_diff_file", %{"path" => path}, socket) do
    {:noreply, assign(socket, :selected_diff_path, non_blank(path))}
  end

  # --- 3-Model & Composer Events ---

  def handle_event("update_models", params, socket) do
    model_params = params["models"] || %{}
    thread = socket.assigns.active_thread

    socket =
      case params["workhorse_model"] do
        typed when is_binary(typed) -> assign(socket, :planner_other_value, typed)
        _ -> socket
      end

    location = planner_other_location(socket)
    sentinel? = model_params["planner"] == PlannerSelection.other_workhorse_sentinel()

    {attrs, socket} =
      if sentinel? do
        previous = thread.planner

        socket =
          if socket.assigns.open_role == nil do
            socket
            |> assign(:open_role, :planner)
            |> assign(:control_view, "all")
            |> assign(:control_search, "")
          else
            socket
          end

        {Map.delete(model_params, "planner"), open_planner_other(socket, location, previous)}
      else
        socket =
          if socket.assigns.planner_other_location == location,
            do: close_planner_other(socket),
            else: socket

        {model_params, socket}
      end

    if sentinel? and attrs == %{} do
      # Choosing "Other workhorse model…" alone stores nothing.
      {:noreply, socket}
    else
      case save_thread_models(socket, attrs) do
        {:ok, socket} -> {:noreply, socket}
        {:error, socket} -> {:noreply, socket}
      end
    end
  end

  # --- Models page & role control events ---

  def handle_event("models_search", params, socket) do
    query = params["query"] || params["value"] || ""
    {:noreply, assign(socket, models_search: query, models_tab: "catalog")}
  end

  def handle_event("clear_models_search", _params, socket) do
    {:noreply, assign(socket, :models_search, "")}
  end

  def handle_event("toggle_models_system_roles", _params, socket) do
    {:noreply,
     assign(socket, :models_system_roles_open?, not socket.assigns.models_system_roles_open?)}
  end

  def handle_event("switch_models_tab", %{"tab" => tab}, socket)
      when tab in ["roles", "catalog"] do
    socket =
      socket
      |> assign(:models_tab, tab)
      |> then(fn s ->
        if tab == "catalog",
          do: assign(s, models_picker_role: nil, models_picker_search: ""),
          else: s
      end)

    {:noreply, socket}
  end

  def handle_event("open_models_picker", %{"role" => role_param}, socket) do
    case role_from_param(role_param) do
      nil ->
        {:noreply, socket}

      role ->
        {:noreply,
         assign(socket,
           models_tab: "roles",
           models_picker_role: role,
           models_picker_search: "",
           planner_other_value: "",
           planner_other_error: nil
         )}
    end
  end

  def handle_event("close_models_picker", _params, socket) do
    {:noreply,
     assign(socket,
       models_picker_role: nil,
       models_picker_search: "",
       planner_other_error: nil
     )}
  end

  def handle_event("models_picker_search", params, socket) do
    query = params["query"] || params["value"] || ""
    {:noreply, assign(socket, :models_picker_search, query)}
  end

  def handle_event("pick_role_model", %{"role" => role_param, "model" => model}, socket) do
    workspace = socket.assigns.active_workspace
    role = role_from_param(role_param)

    if is_nil(workspace) or role not in ModelComponents.roles() or
         not ModelComponents.picker_model_allowed?(role, model, socket.assigns.model_catalog) do
      {:noreply, put_flash(socket, :error, "Choose a compatible model for this role.")}
    else
      case Workspaces.set_role_default(workspace, role, %{model: model}) do
        {:ok, updated_ws} ->
          {:noreply,
           socket
           |> assign(:active_workspace, updated_ws)
           |> assign(:workspaces, Workspaces.list_workspaces())
           |> assign(:models_picker_role, nil)
           |> assign(:models_picker_search, "")
           |> assign(:models_saved_role, role)
           |> close_planner_other()}

        {:error, changeset} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Could not update default: #{format_changeset_errors(changeset)}"
           )}
      end
    end
  end

  def handle_event("set_role_reasoning", %{"role" => role_param, "reasoning" => level}, socket) do
    workspace = socket.assigns.active_workspace
    role = role_from_param(role_param)

    if is_nil(workspace) or is_nil(role) do
      {:noreply, socket}
    else
      case Workspaces.set_role_default(workspace, role, %{reasoning: level}) do
        {:ok, updated_ws} ->
          {:noreply,
           socket
           |> assign(:active_workspace, updated_ws)
           |> assign(:workspaces, Workspaces.list_workspaces())
           |> assign(:models_saved_role, role)}

        {:error, changeset} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Could not update reasoning: #{format_changeset_errors(changeset)}"
           )}
      end
    end
  end

  def handle_event("pick_custom_planner_model", %{"workhorse_model" => raw}, socket) do
    workspace = socket.assigns.active_workspace

    with %{} <- workspace,
         {:ok, value} <- custom_planner_value(String.trim(to_string(raw))),
         {:ok, updated_ws} <- Workspaces.set_role_default(workspace, :planner, %{model: value}) do
      {:noreply,
       socket
       |> assign(:active_workspace, updated_ws)
       |> assign(:workspaces, Workspaces.list_workspaces())
       |> assign(:models_picker_role, nil)
       |> assign(:models_picker_search, "")
       |> assign(:models_saved_role, :planner)
       |> close_planner_other()}
    else
      nil ->
        {:noreply, socket}

      {:error, reason} ->
        message = if is_binary(reason), do: reason, else: format_changeset_errors(reason)
        {:noreply, assign(socket, planner_other_value: raw, planner_other_error: message)}
    end
  end

  def handle_event("apply_models_preset", %{"preset" => preset_id}, socket) do
    workspace = socket.assigns.active_workspace
    presets = ModelComponents.workspace_model_presets(socket.assigns.model_catalog)

    case {workspace, Enum.find(presets, &(&1.id == preset_id))} do
      {nil, _} ->
        {:noreply, socket}

      {_, nil} ->
        {:noreply, socket}

      {ws, preset} ->
        case Workspaces.set_role_defaults(ws, preset.assignments) do
          {:ok, updated_ws} ->
            {:noreply,
             socket
             |> assign(:active_workspace, updated_ws)
             |> assign(:workspaces, Workspaces.list_workspaces())
             |> assign(:models_saved_role, nil)
             |> put_flash(:info, "Applied #{preset.name} model profile to #{updated_ws.name}")}

          {:error, changeset} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not apply profile: #{format_changeset_errors(changeset)}"
             )}
        end
    end
  end

  def handle_event("models_filter", %{"filter" => filter}, socket) when is_binary(filter) do
    trimmed = String.trim(filter)

    if trimmed in ~w(all preferred premium workhorse vision decisions openrouter opencode_go cli) or
         Regex.match?(~r/^[a-z][a-z0-9_-]{0,63}$/, trimmed) do
      {:noreply, assign(socket, models_filter: trimmed, models_tab: "catalog")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("models_filter", _params, socket), do: {:noreply, socket}

  def handle_event("refresh_model_catalog", _params, socket) do
    ModelCatalog.refresh_async()

    {:noreply,
     put_flash(socket, :info, "Refreshing OpenRouter, OpenCode Go, and local CLI model catalogs…")}
  end

  def handle_event("toggle_preferred_model", params, socket) do
    value = params["value"] || params["model"]

    case ModelPreferences.key(value) do
      {:ok, key} ->
        current = ModelPreferences.list()

        result =
          if key in current do
            ModelPreferences.unstar(key)
          else
            ModelPreferences.star(key)
          end

        case result do
          {:ok, _key} ->
            {:noreply, assign(socket, :preferred_models, ModelPreferences.list())}

          {:error, :invalid_model} ->
            {:noreply, put_flash(socket, :error, "That model cannot be made preferred")}
        end

      {:error, :invalid_model} ->
        {:noreply, put_flash(socket, :error, "That model cannot be made preferred")}
    end
  end

  def handle_event("open_model_control", params, socket) do
    role = role_from_param(params["role"])

    if is_nil(role) do
      {:noreply, socket}
    else
      socket =
        socket
        |> close_planner_other()
        |> assign(:clamp_notice, nil)

      if socket.assigns.open_role == role do
        socket =
          socket
          |> assign(:composer_roles_open?, true)
          |> assign(:open_role, nil)
          |> assign(:control_search, "")

        {:noreply, socket}
      else
        view =
          ModelComponents.default_control_view(
            role,
            socket.assigns.preferred_models,
            socket.assigns.model_catalog
          )

        {:noreply,
         socket
         |> assign(:composer_roles_open?, true)
         |> assign(:open_role, role)
         |> assign(:control_view, view)
         |> assign(:control_search, "")}
      end
    end
  end

  def handle_event("close_model_control", params, socket) do
    role = role_from_param(params["role"])

    socket =
      if is_nil(role) or socket.assigns.open_role == role do
        close_model_control(socket)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("model_control_view", params, socket) do
    role = role_from_param(params["role"])
    view = if params["view"] == "all", do: "all", else: "preferred"

    socket =
      if socket.assigns.open_role == role do
        assign(socket, control_view: view, control_search: "")
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("model_control_search", params, socket) do
    query =
      cond do
        is_binary(params["query"]) -> params["query"]
        is_binary(params["value"]) -> params["value"]
        true -> ""
      end

    {:noreply, assign(socket, :control_search, query)}
  end

  def handle_event("select_thread_model", params, socket) do
    role = role_from_param(params["role"])
    value = params["model"]

    cond do
      is_nil(role) or not is_binary(value) ->
        {:noreply, socket}

      role == :planner and value == PlannerSelection.other_workhorse_sentinel() ->
        thread = socket.assigns.active_thread

        {:noreply, open_planner_other(socket, "control", thread && thread.planner)}

      true ->
        field = Atom.to_string(Reasoning.model_field(role))

        case save_thread_models(socket, %{field => value}) do
          {:ok, socket} -> {:noreply, socket}
          {:error, socket} -> {:noreply, socket}
        end
    end
  end

  def handle_event("select_thread_reasoning", params, socket) do
    role = role_from_param(params["role"])
    level = params["level"] || ""

    if is_nil(role) do
      {:noreply, socket}
    else
      field = Atom.to_string(Reasoning.reasoning_field(role))

      case save_thread_models(socket, %{field => level}) do
        {:ok, socket} ->
          {:noreply, assign(socket, :clamp_notice, nil)}

        {:error, socket} ->
          {:noreply, socket}
      end
    end
  end

  def handle_event("seed_preferred_models", _params, socket) do
    {:ok, prefs} = ModelPreferences.seed_defaults_if_empty()

    {:noreply,
     socket
     |> assign(:preferred_models, prefs)
     |> put_flash(:info, "Seeded starter preferred models")}
  end

  def handle_event("upgrade_freshness_model", %{"old" => old_key, "new" => new_key}, socket) do
    case ModelFreshness.upgrade_model(old_key, new_key) do
      {:ok, _} ->
        ws =
          if socket.assigns.active_workspace,
            do: Workspaces.get_workspace!(socket.assigns.active_workspace.id),
            else: nil

        {:noreply,
         socket
         |> assign(:preferred_models, ModelPreferences.list())
         |> assign(:active_workspace, ws)
         |> assign(:workspaces, Workspaces.list_workspaces())
         |> put_flash(:info, "Upgraded #{old_key} to #{new_key}")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not upgrade #{old_key}")}
    end
  end

  def handle_event("upgrade_all_freshness_models", _params, socket) do
    alerts =
      ModelFreshness.analyze(
        socket.assigns.preferred_models,
        socket.assigns.workspaces,
        socket.assigns.model_catalog
      )

    {:ok, count} = ModelFreshness.upgrade_all(alerts)

    ws =
      if socket.assigns.active_workspace,
        do: Workspaces.get_workspace!(socket.assigns.active_workspace.id),
        else: nil

    {:noreply,
     socket
     |> assign(:preferred_models, ModelPreferences.list())
     |> assign(:active_workspace, ws)
     |> assign(:workspaces, Workspaces.list_workspaces())
     |> put_flash(
       :info,
       "Upgraded #{count} flagged #{if count == 1, do: "model", else: "models"}"
     )}
  end

  def handle_event("toggle_archived_threads", _params, socket) do
    {:noreply, assign(socket, :show_archived_threads, not socket.assigns.show_archived_threads)}
  end

  def handle_event("archive_thread", %{"id" => id}, socket) do
    with {thread_id, ""} <- Integer.parse(to_string(id)),
         %Thread{} = thread <- Threads.get_thread(thread_id),
         %{id: workspace_id} when workspace_id == thread.workspace_id <-
           socket.assigns.active_workspace,
         {:ok, archived} <- Threads.archive_thread(thread) do
      threads = Threads.list_threads(archived.workspace_id)
      archived_threads = Threads.list_threads(archived.workspace_id, archived: :archived)

      active =
        if socket.assigns.active_thread && socket.assigns.active_thread.id == archived.id,
          do: Threads.get_thread_with_details!(archived.id),
          else: socket.assigns.active_thread

      {:noreply,
       socket
       |> assign(:header_popover, nil)
       |> assign(:threads, threads)
       |> assign(:archived_threads, archived_threads)
       |> assign(:active_thread, active)
       |> put_flash(:info, "Archived ##{archived.slug}")}
    else
      {:error, :cannot_archive_general} ->
        {:noreply, put_flash(socket, :error, "#general cannot be archived")}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not archive channel")}
    end
  end

  def handle_event("unarchive_thread", %{"id" => id}, socket) do
    with {thread_id, ""} <- Integer.parse(to_string(id)),
         %Thread{} = thread <- Threads.get_thread(thread_id),
         %{id: workspace_id} when workspace_id == thread.workspace_id <-
           socket.assigns.active_workspace,
         {:ok, restored} <- Threads.unarchive_thread(thread) do
      threads = Threads.list_threads(restored.workspace_id)
      archived_threads = Threads.list_threads(restored.workspace_id, archived: :archived)

      active =
        if socket.assigns.active_thread && socket.assigns.active_thread.id == restored.id,
          do: Threads.get_thread_with_details!(restored.id),
          else: socket.assigns.active_thread

      {:noreply,
       socket
       |> assign(:header_popover, nil)
       |> assign(:threads, threads)
       |> assign(:archived_threads, archived_threads)
       |> assign(:active_thread, active)
       |> put_flash(:info, "Restored ##{restored.slug}")}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "Could not restore channel")}
    end
  end

  def handle_event("start_edit_message", %{"id" => id}, socket) do
    user_id = get_in(socket.assigns.cloud_account, ["user", "id"])

    with %{deleted_at: nil} = msg <- Enum.find(socket.assigns.messages, &(&1.id == parse_int(id))),
         true <- Threads.own_comment?(msg, socket.assigns.active_workspace, user_id) do
      {:noreply,
       socket
       |> assign(:editing_message_id, msg.id)
       |> assign(:editing_message_body, msg.body)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_edit_message", _params, socket) do
    {:noreply, assign(socket, editing_message_id: nil, editing_message_body: "")}
  end

  def handle_event("save_edit_message", %{"message_id" => id, "body" => body}, socket) do
    with %{} = msg <- Enum.find(socket.assigns.messages, &(to_string(&1.id) == to_string(id))),
         {:ok, _updated} <- Threads.edit_message(msg, body) do
      messages = Threads.list_messages(msg.thread_id)

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> assign(:editing_message_id, nil)
       |> assign(:editing_message_body, "")
       |> put_flash(:info, "Message updated")}
    else
      {:error, :blank_body} ->
        {:noreply, put_flash(socket, :error, "Message cannot be empty")}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not update message")}
    end
  end

  def handle_event("soft_delete_message", %{"id" => id}, socket) do
    with %{} = msg <- Enum.find(socket.assigns.messages, &(to_string(&1.id) == to_string(id))),
         {:ok, _deleted} <- Threads.soft_delete_message(msg) do
      messages = Threads.list_messages(msg.thread_id)

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> assign(:editing_message_id, nil)
       |> put_flash(:info, "Message deleted")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not delete message")}
    end
  end

  def handle_event("restore_message", %{"id" => id}, socket) do
    with %{} = msg <- Enum.find(socket.assigns.messages, &(to_string(&1.id) == to_string(id))),
         {:ok, _restored} <- Threads.restore_message(msg) do
      messages = Threads.list_messages(msg.thread_id)

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> put_flash(:info, "Message restored")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not restore message")}
    end
  end

  def handle_event("set_role_default", params, socket) do
    workspace = socket.assigns.active_workspace
    role = role_from_param(params["role"])

    socket =
      case params["workhorse_model"] do
        typed when is_binary(typed) -> assign(socket, :planner_other_value, typed)
        _ -> socket
      end

    cond do
      is_nil(workspace) or is_nil(role) ->
        {:noreply, socket}

      role == :planner and params["model"] == PlannerSelection.other_workhorse_sentinel() ->
        {:noreply, open_planner_other(socket, "models", workspace.default_planner)}

      true ->
        attrs = changed_default_attrs(workspace, role, params)

        socket =
          if params["model"] != nil do
            if socket.assigns.planner_other_location == "models",
              do: close_planner_other(socket),
              else: socket
          else
            socket
          end

        if attrs == %{} do
          {:noreply, socket}
        else
          case Workspaces.set_role_default(workspace, role, attrs) do
            {:ok, updated_ws} ->
              {:noreply,
               socket
               |> assign(:active_workspace, updated_ws)
               |> assign(:workspaces, Workspaces.list_workspaces())
               |> close_planner_other()}

            {:error, changeset} ->
              {:noreply,
               put_flash(
                 socket,
                 :error,
                 "Could not update default: #{format_changeset_errors(changeset)}"
               )}
          end
        end
    end
  end

  def handle_event("workhorse_model_input", params, socket) do
    value = params["value"] || ""
    {:noreply, assign(socket, :planner_other_value, value)}
  end

  def handle_event("use_workhorse_model", params, socket) do
    location = params["location"] || socket.assigns.planner_other_location

    typed =
      cond do
        Map.has_key?(params, "value") -> params["value"]
        Map.has_key?(params, "workhorse_model") -> params["workhorse_model"]
        true -> socket.assigns.planner_other_value
      end

    case PlannerSelection.planner_workhorse_value(typed) do
      {:error, message} ->
        {:noreply,
         socket
         |> assign(:planner_other_open?, true)
         |> assign(:planner_other_location, location)
         |> assign(:planner_other_value, typed || "")
         |> assign(:planner_other_error, message)}

      {:ok, stored} ->
        cond do
          location == "new-thread" ->
            form = Map.put(socket.assigns.new_thread_form || %{}, "planner", stored)

            {:noreply,
             socket
             |> assign(:new_thread_form, form)
             |> close_planner_other()}

          location == "models" ->
            workspace = socket.assigns.active_workspace

            case Workspaces.set_role_default(workspace, :planner, %{"model" => stored}) do
              {:ok, updated_ws} ->
                {:noreply,
                 socket
                 |> assign(:active_workspace, updated_ws)
                 |> assign(:workspaces, Workspaces.list_workspaces())
                 |> close_planner_other()}

              {:error, changeset} ->
                {:noreply,
                 assign(socket, :planner_other_error, format_changeset_errors(changeset))}
            end

          true ->
            case save_thread_models(socket, %{"planner" => stored}) do
              {:ok, socket} ->
                {:noreply, close_planner_other(socket)}

              {:error, socket} ->
                {:noreply, assign(socket, :planner_other_error, "Unable to use that model")}
            end
        end
    end
  end

  def handle_event("cancel_workhorse_model", params, socket) do
    location = params["location"] || socket.assigns.planner_other_location
    previous = socket.assigns.planner_other_previous

    socket = close_planner_other(socket)

    socket =
      if location == "new-thread" and previous do
        assign(
          socket,
          :new_thread_form,
          Map.put(socket.assigns.new_thread_form || %{}, "planner", previous)
        )
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("toggle_composer_roles", _params, socket) do
    open? = not (socket.assigns.composer_roles_open? or not is_nil(socket.assigns.open_role))

    socket =
      socket
      |> assign(:composer_roles_open?, open?)
      |> assign(:header_popover, nil)
      |> assign(:epic_picker_open?, false)
      |> assign(:epic_picker_query, "")
      |> then(fn s -> if open?, do: s, else: close_model_control(s) end)

    {:noreply, socket}
  end

  def handle_event("close_composer_roles", _params, socket) do
    {:noreply,
     socket
     |> assign(:composer_roles_open?, false)
     |> close_model_control()}
  end

  def handle_event("toggle_compact_models", _params, socket) do
    {:noreply, assign(socket, :show_compact_models, !socket.assigns.show_compact_models)}
  end

  def handle_event("switch_workspace_doc", %{"doc" => doc}, socket)
      when doc in ["todo", "initiatives"] do
    socket =
      socket
      |> assign(:workspace_doc_active, doc)
      |> then(fn s ->
        if doc == "initiatives" and s.assigns.active_workspace != nil do
          assign(
            s,
            :workspace_initiatives_content,
            WorkspaceDocs.read_initiatives(s.assigns.active_workspace, missing: nil)
          )
        else
          s
        end
      end)

    {:noreply, socket}
  end

  def handle_event("switch_todo_tab", %{"tab" => tab}, socket)
      when tab in ["checklist", "markdown"] do
    {:noreply, assign(socket, :workspace_todo_tab, tab)}
  end

  def handle_event("switch_initiatives_tab", %{"tab" => tab}, socket)
      when tab in ["overview", "markdown"] do
    {:noreply, assign(socket, :workspace_initiatives_tab, tab)}
  end

  def handle_event("toggle_initiatives_ai_drawer", _params, socket) do
    {:noreply,
     assign(socket,
       workspace_initiatives_ai_open: not socket.assigns.workspace_initiatives_ai_open,
       workspace_initiatives_ai_error: nil
     )}
  end

  def handle_event("toggle_todo_ai_drawer", _params, socket) do
    {:noreply,
     assign(socket,
       workspace_todo_ai_open: not socket.assigns.workspace_todo_ai_open,
       workspace_todo_ai_error: nil
     )}
  end

  def handle_event("toggle_todo_completed", %{"open" => open}, socket) do
    {:noreply, assign(socket, :workspace_todo_completed_open, open == "true")}
  end

  def handle_event("edit_workspace_containerfile", %{"content" => content} = params, socket) do
    # LiveView can replay this form against a different saved recipe on reconnect.
    saved = socket.assigns.workspace_containerfile
    draft = if content != saved, do: content

    revision =
      if draft,
        do: params["revision"] || socket.assigns.workspace_container_revision,
        else: recipe_revision(saved)

    label =
      cond do
        revision != recipe_revision(saved) -> "File changed. Copy your edits before reloading."
        draft -> "Unsaved changes"
        true -> nil
      end

    {:noreply,
     assign(socket,
       workspace_container_draft: draft,
       workspace_container_revision: revision,
       workspace_env_status_label: label
     )}
  end

  def handle_event("edit_workspace_sandbox_policy", params, socket) do
    policy = sandbox_form_attrs(socket.assigns.active_workspace, params)

    {:noreply,
     assign(socket,
       workspace_sandbox_draft: policy,
       workspace_sandbox_status_label: "Unsaved changes"
     )}
  end

  def handle_event("toggle_env_refine_drawer", _params, socket) do
    {:noreply,
     assign(socket, :workspace_env_refine_open, not socket.assigns.workspace_env_refine_open)}
  end

  def handle_event("switch_env_preview_format", %{"format" => format}, socket)
      when format in ["seatbelt", "openshell"] do
    {:noreply, assign(socket, :workspace_env_preview_format, format)}
  end

  def handle_event("dismiss_container_build_log", _params, socket) do
    if socket.assigns.workspace_container_build_status == :building do
      {:noreply, socket}
    else
      {:noreply,
       assign(socket,
         workspace_container_build_log: nil,
         workspace_container_build_status: :idle
       )}
    end
  end

  def handle_event(event, params, socket)
      when event in ~w(toggle_workspace_todo_item save_workspace_todo quick_add_workspace_todo
                      ai_edit_workspace_todo ai_preset_workspace_todo apply_todo_ai_proposal
                      discard_todo_ai_proposal undo_workspace_todo promote_todo_to_spec
                      create_starter_initiatives save_workspace_initiatives
                      ai_edit_workspace_initiatives apply_initiatives_ai_proposal
                      discard_initiatives_ai_proposal undo_workspace_initiatives
                      generate_workspace_containerfile save_workspace_containerfile
                      refine_workspace_containerfile refine_preset_workspace_containerfile
                      apply_containerfile_proposal discard_containerfile_proposal
                      undo_workspace_containerfile build_workspace_containerfile
                      publish_workspace_containerfile repair_workspace_containerfile) do
    ws = socket.assigns.active_workspace

    cond do
      is_nil(ws) or not WorkspaceDocs.writable?(ws) ->
        {:noreply, read_only_notice(socket)}

      socket.assigns.view_mode == :environment and
        is_binary(socket.assigns.workspace_container_draft) and
          event in ~w(generate_workspace_containerfile apply_containerfile_proposal undo_workspace_containerfile) ->
        {:noreply,
         put_flash(socket, :error, "Save your Containerfile edits before replacing the file.")}

      socket.assigns.view_mode == :environment ->
        {:noreply, container_event(event, params, socket, ws)}

      socket.assigns.view_mode == :thread and
          Helpers.general_thread?(socket.assigns.active_thread) ->
        {:noreply, todo_event(event, params, socket, ws)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_event("save_workspace_sandbox_policy", params, socket) do
    case socket.assigns.active_workspace do
      nil ->
        {:noreply, socket}

      ws ->
        next_attrs = sandbox_form_attrs(ws, params)

        case Workspaces.update_sandbox_policy(ws, next_attrs) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> assign(:active_workspace, updated)
             |> assign(
               workspace_sandbox_status_label: "Saved policy",
               workspace_sandbox_draft: nil
             )
             |> put_flash(:info, "Saved local sandbox and egress policy")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not save sandbox policy")}
        end
    end
  end

  def handle_event("add_workspace_egress_domain", %{"domain" => raw}, socket) do
    case socket.assigns.active_workspace do
      nil ->
        {:noreply, socket}

      ws ->
        case SandboxPolicy.normalize_domain(raw) do
          {:ok, domain} ->
            policy = Workspaces.sandbox_policy(ws)
            updated_domains = Enum.uniq(policy.allowed_domains ++ [domain])

            case Workspaces.update_sandbox_policy(ws, %{policy | allowed_domains: updated_domains}) do
              {:ok, updated} ->
                {:noreply,
                 socket
                 |> assign(:active_workspace, updated)
                 |> put_flash(:info, "Approved egress domain #{domain}")}

              {:error, _} ->
                {:noreply, put_flash(socket, :error, "Could not save egress domain")}
            end

          :error ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Enter a valid public hostname (no IP addresses, localhost, or private suffixes)"
             )}
        end
    end
  end

  def handle_event("remove_workspace_egress_domain", %{"domain" => domain}, socket) do
    case socket.assigns.active_workspace do
      nil ->
        {:noreply, socket}

      ws ->
        policy = Workspaces.sandbox_policy(ws)
        updated_domains = Enum.reject(policy.allowed_domains, &(&1 == domain))

        case Workspaces.update_sandbox_policy(ws, %{policy | allowed_domains: updated_domains}) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> assign(:active_workspace, updated)
             |> put_flash(:info, "Removed egress domain #{domain}")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not update egress domains")}
        end
    end
  end

  def handle_event(
        "save_workspace_secret",
        %{"name" => name, "secret_value" => value} = params,
        socket
      ) do
    case socket.assigns.active_workspace do
      nil ->
        {:noreply, socket}

      ws ->
        scope = if params["scope"] == "run_env", do: "run_env", else: "host_only"

        case WorkspaceSecrets.put(ws, name, value, scope: scope) do
          {:ok, meta} ->
            {:noreply,
             socket
             |> assign(:workspace_secrets, WorkspaceSecrets.list(ws))
             |> put_flash(:info, "Saved encrypted secret #{meta.name} (#{meta.masked})")}

          {:error, :reserved_name} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "That variable name is reserved by the runtime or OS and cannot be overridden."
             )}

          {:error, :invalid_name} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Secret names must be uppercase environment identifiers (e.g. NPM_TOKEN)."
             )}

          {:error, :invalid_secret} ->
            {:noreply,
             put_flash(socket, :error, "Secret value cannot be empty or contain newlines.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not save encrypted workspace secret.")}
        end
    end
  end

  def handle_event("delete_workspace_secret", %{"name" => name}, socket) do
    case socket.assigns.active_workspace do
      nil ->
        {:noreply, socket}

      ws ->
        case WorkspaceSecrets.delete(ws, name) do
          :ok ->
            {:noreply,
             socket
             |> assign(:workspace_secrets, WorkspaceSecrets.list(ws))
             |> put_flash(:info, "Deleted workspace secret #{name}")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not delete workspace secret.")}
        end
    end
  end

  def handle_event("ask_ai_reply", %{"id" => id}, socket) do
    with %Thread{} = thread <- socket.assigns.active_thread,
         true <- workspace_writable?(thread),
         %Message{} = msg <- current_chat(thread, id) do
      ws = socket.assigns.active_workspace
      directives = Toolbox.parse_composer_directives(msg.body, msg.metadata, ws)

      opts =
        case (msg.metadata || %{})["reply_to_message_id"] do
          parent_id when is_integer(parent_id) -> [reply_to_message_id: parent_id]
          _ -> []
        end

      {:noreply, start_reply(socket, thread, msg, directives, opts)}
    else
      false -> {:noreply, read_only_notice(socket)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("accept_action_proposal", %{"id" => id} = params, socket) do
    thread = socket.assigns.active_thread
    workspace = socket.assigns.active_workspace

    with %Message{metadata: meta} <- Proposal.pending(thread, id),
         attrs = proposal_attrs(workspace, meta),
         {:ok, destination} <- Proposal.accept(thread, id, workspace, attrs, meta["summary"]) do
      case destination do
        %{kind: :todo, proposal: proposal} ->
          socket =
            socket
            |> assign(:workspace_doc_active, "todo")
            |> set_todo(proposal.previous)
            |> assign(:workspace_todo_ai_proposal, proposal)
            |> refresh_workspace_threads()
            |> load_thread_details(thread.id)
            |> put_flash(:info, "Staged todo.md update in #general for review")
            |> push_patch(to: ~p"/workspaces/#{workspace.id}/general")

          {:noreply, socket}

        %{kind: :initiatives, proposal: proposal} ->
          socket =
            socket
            |> assign(:workspace_doc_active, "initiatives")
            |> set_initiatives(proposal.previous)
            |> assign(:workspace_initiatives_ai_proposal, proposal)
            |> refresh_workspace_threads()
            |> load_thread_details(thread.id)
            |> put_flash(:info, "Staged initiatives.md update in #general for review")
            |> push_patch(to: ~p"/workspaces/#{workspace.id}/general")

          {:noreply, socket}

        %{kind: :containerfile, proposal: proposal} ->
          socket =
            socket
            |> stage_recipe_base(proposal.previous)
            |> assign(:workspace_container_proposal, proposal)
            |> load_thread_details(thread.id)
            |> put_flash(:info, "Staged Containerfile update in Environment for review")
            |> push_patch(to: ~p"/workspaces/#{workspace.id}/environment")

          {:noreply, socket}

        %{kind: :archive_thread, thread: archived} ->
          socket =
            socket
            |> assign(:threads, Threads.list_threads(archived.workspace_id))
            |> assign(
              :archived_threads,
              Threads.list_threads(archived.workspace_id, archived: :archived)
            )
            |> load_thread_details(archived.id)
            |> put_flash(:info, "Archived ##{archived.slug}")

          {:noreply, socket}

        %{kind: kind, claim: claim} ->
          socket = load_thread_details(socket, thread.id)

          {outcome, socket} =
            case kind do
              :start_run -> start_run_result(socket, [])
              :run_verification -> start_proposed_verification(socket, params)
            end

          case Proposal.finish_dispatch(claim, outcome) do
            {:ok, _} ->
              {:noreply, load_thread_details(socket, thread.id)}

            {:error, _} ->
              {:noreply,
               put_flash(socket, :error, "Could not update the proposal. Check run status.")}
          end

        _ ->
          socket =
            socket
            |> refresh_workspace_threads()
            |> refresh_epics_state(workspace.id)
            |> load_thread_details(thread.id)

          {:noreply, put_flash(socket, :info, "Created #{destination.title}")}
      end
    else
      {:error, :containerfile_missing} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Generate a Containerfile in Environment, then retry this proposal."
         )}

      {:error, :stale} ->
        {:noreply, document_error(socket, {:error, :stale})}

      _ ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Could not apply this proposal. Refresh the thread and try again."
         )}
    end
  end

  def handle_event("customize_action_proposal", %{"id" => id}, socket) do
    case Proposal.pending(socket.assigns.active_thread, id) do
      %Message{metadata: meta} = msg ->
        attrs = proposal_attrs(socket.assigns.active_workspace, meta)

        socket =
          if meta["kind"] == "create_epic" do
            {:noreply, socket} = handle_event("open_new_epic_modal", %{}, socket)
            assign(socket, :new_epic_form, Map.merge(socket.assigns.new_epic_form, attrs))
          else
            {:noreply, socket} = handle_event("start_new_thread", %{}, socket)
            prefill = Map.put(attrs, "prompt", meta["summary"] || "")
            assign(socket, :new_thread_form, Map.merge(socket.assigns.new_thread_form, prefill))
          end

        {:noreply, assign(socket, :customizing_proposal, msg.id)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("dismiss_action_proposal", %{"id" => id}, socket) do
    thread = socket.assigns.active_thread

    case Proposal.dismiss(thread, id) do
      {:ok, _} -> {:noreply, load_thread_details(socket, thread.id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("compact_thread_now", _params, socket) do
    thread = socket.assigns.active_thread

    if workspace_writable?(thread) do
      _ = Compaction.compact(thread, workspace: socket.assigns.active_workspace)

      {:noreply,
       socket
       |> assign(:header_popover, nil)
       |> assign(:thread_compaction, Compaction.get_for_thread(thread.id))
       |> put_flash(:info, "Compacted thread context")}
    else
      {:noreply, socket |> assign(:header_popover, nil) |> read_only_notice()}
    end
  end

  def handle_event("cancel_chat_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :chat_attachments, ref)}
  end

  def handle_event("remove_staged_attachment", %{"id" => id}, socket) do
    with %Thread{} = thread <- socket.assigns.active_thread,
         true <- workspace_writable?(thread),
         {att_id, ""} <- Integer.parse(to_string(id)),
         %ChatAttachments{thread_id: tid} = att when tid == thread.id <-
           ChatAttachments.get(att_id),
         {:ok, _} <- ChatAttachments.delete_staged(att) do
      staged = ChatAttachments.list_staged_for_thread(thread.id)
      {:noreply, assign(socket, :staged_attachments, staged)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("composer_change", %{"composer" => %{"body" => body}}, socket) do
    {:noreply, socket |> assign(:composer_body, body) |> maybe_share_typing(body)}
  end

  def handle_event("send_message", %{"composer" => composer_params}, socket) do
    body = String.trim(composer_params["body"] || "")
    thread = socket.assigns.active_thread
    uploads = socket.assigns.uploads.chat_attachments
    files? = uploads.entries != [] or socket.assigns.staged_attachments != []

    cond do
      is_nil(thread) or (body == "" and not files?) ->
        {:noreply, socket}

      not workspace_writable?(thread) ->
        {:noreply, read_only_notice(socket)}

      uploads.errors != [] ->
        {:noreply, put_flash(socket, :error, "Attach up to six files of 24 MB each.")}

      Enum.any?(uploads.entries, &(&1.cancelled? or not &1.done?)) ->
        {:noreply, put_flash(socket, :error, "Wait for uploads to finish before sending.")}

      true ->
        send_chat_message(socket, thread, body, composer_params)
    end
  end

  # --- Run Thread Events ---

  def handle_event("close_run_thread", _params, socket) do
    card_id = socket.assigns.sidebar_run_id || socket.assigns.url_run_id

    {:noreply,
     socket
     |> assign(:focus_run_on_open, false)
     |> assign(:focus_run_card_id, card_id)
     |> clear_run_param()}
  end

  def handle_event("builder_draft_change", %{"builder" => params}, socket) do
    socket =
      socket
      |> assign(:builder_body, params["body"] || "")
      |> assign(:builder_mode, params["mode"] || socket.assigns.builder_mode)

    {:noreply, socket}
  end

  def handle_event("send_builder_message", %{"builder" => params}, socket) do
    thread = socket.assigns.active_thread
    run_id = parse_int(params["run_id"])
    mode = params["mode"] || "follow_up"
    body = params["body"] || ""

    cond do
      is_nil(thread) ->
        {:noreply, socket}

      non_blank(body) == nil ->
        {:noreply, socket |> assign(:builder_body, body) |> assign(:builder_mode, mode)}

      mode == "follow_up" ->
        mod = runtime_mod()
        author = current_user_author(socket)

        result =
          cond do
            function_exported?(mod, :enqueue_follow_up, 4) ->
              mod.enqueue_follow_up(thread.id, run_id, body,
                author: author,
                author_profile_id: socket.assigns.profile_id
              )

            function_exported?(mod, :send_builder_message, 5) ->
              case mod.send_builder_message(thread.id, run_id, "follow_up", body,
                     author: author,
                     author_profile_id: socket.assigns.profile_id
                   ) do
                {:ok, msg} ->
                  {:ok,
                   %{
                     id: "q-#{Map.get(msg, :id) || System.unique_integer([:positive])}",
                     run_id: run_id,
                     body: String.trim(body),
                     author: author,
                     author_profile_id: socket.assigns.profile_id
                   }}

                {:error, reason} ->
                  {:error, reason}
              end

            true ->
              {:error, :not_running}
          end

        case result do
          {:ok, item} ->
            existing = socket.assigns.queued_follow_ups || []

            queued =
              if Enum.any?(existing, &(to_string(&1.id) == to_string(item.id))),
                do: existing,
                else: existing ++ [item]

            socket =
              socket
              |> assign(:builder_body, "")
              |> assign(:builder_mode, "follow_up")
              |> assign(:builder_error, nil)
              |> assign(:queued_follow_ups, queued)

            {:noreply, socket}

          {:error, reason} ->
            socket =
              socket
              |> assign(:builder_body, body)
              |> assign(:builder_mode, mode)
              |> assign(:builder_error, format_runtime_error(reason))

            {:noreply, socket}
        end

      true ->
        mod = runtime_mod()

        result =
          if function_exported?(mod, :send_builder_message, 5) do
            mod.send_builder_message(thread.id, run_id, mode, body,
              author: current_user_author(socket),
              author_profile_id: socket.assigns.profile_id
            )
          else
            {:error, :not_running}
          end

        case result do
          {:ok, _message} ->
            socket =
              socket
              |> assign(:builder_body, "")
              |> assign(:builder_mode, "follow_up")
              |> assign(:builder_error, nil)
              |> load_thread_details(thread.id)

            {:noreply, socket}

          {:error, reason} ->
            socket =
              socket
              |> assign(:builder_body, body)
              |> assign(:builder_mode, mode)
              |> assign(:builder_error, format_runtime_error(reason))

            {:noreply, socket}
        end
    end
  end

  def handle_event(
        "promote_queued_follow_up",
        %{"run_id" => run_id_param, "queue_id" => queue_id},
        socket
      ) do
    thread = socket.assigns.active_thread
    run_id = parse_int(run_id_param)
    queue_id_str = to_string(queue_id)
    mod = runtime_mod()

    cond do
      is_nil(thread) or not pending_follow_up?(socket, run_id, queue_id_str) ->
        {:noreply, socket}

      function_exported?(mod, :promote_queued_follow_up, 4) ->
        case mod.promote_queued_follow_up(thread.id, run_id, queue_id_str, []) do
          {:ok, _msg} ->
            remaining =
              Enum.reject(
                socket.assigns.queued_follow_ups || [],
                &(to_string(&1.id) == queue_id_str)
              )

            {:noreply,
             socket
             |> assign(:queued_follow_ups, remaining)
             |> assign(:builder_error, nil)
             |> load_thread_details(thread.id)}

          {:error, reason} ->
            {:noreply, assign(socket, :builder_error, format_runtime_error(reason))}
        end

      true ->
        case Enum.find(
               socket.assigns.queued_follow_ups || [],
               &(to_string(&1.id) == queue_id_str)
             ) do
          nil ->
            {:noreply, socket}

          item ->
            result =
              if function_exported?(mod, :send_builder_message, 5) do
                mod.send_builder_message(thread.id, run_id, "steer", item.body,
                  author: item.author,
                  author_profile_id: Map.get(item, :author_profile_id)
                )
              else
                {:error, :not_running}
              end

            case result do
              {:ok, _msg} ->
                remaining =
                  Enum.reject(
                    socket.assigns.queued_follow_ups || [],
                    &(to_string(&1.id) == queue_id_str)
                  )

                {:noreply,
                 socket
                 |> assign(:queued_follow_ups, remaining)
                 |> assign(:builder_error, nil)
                 |> load_thread_details(thread.id)}

              {:error, reason} ->
                {:noreply, assign(socket, :builder_error, format_runtime_error(reason))}
            end
        end
    end
  end

  def handle_event(
        "cancel_queued_follow_up",
        %{"run_id" => run_id_param, "queue_id" => queue_id},
        socket
      ) do
    thread = socket.assigns.active_thread
    run_id = parse_int(run_id_param)
    queue_id_str = to_string(queue_id)
    mod = runtime_mod()

    cond do
      is_nil(thread) or not pending_follow_up?(socket, run_id, queue_id_str) ->
        {:noreply, socket}

      true ->
        if function_exported?(mod, :cancel_queued_follow_up, 3) do
          _ = mod.cancel_queued_follow_up(thread.id, run_id, queue_id_str)
        end

        remaining =
          Enum.reject(
            socket.assigns.queued_follow_ups || [],
            &(to_string(&1.id) == queue_id_str)
          )

        {:noreply, assign(socket, :queued_follow_ups, remaining)}
    end
  end

  def handle_event("retry_run", params, socket) do
    if current_drawer_action?(socket, params, :retry) do
      do_start_run(socket, expected_result: drawer_result(params))
    else
      stale_drawer_action(socket)
    end
  end

  def handle_event("start_follow_up_run", params, socket) do
    if current_drawer_action?(socket, params, :follow_up) do
      {:noreply,
       socket
       |> assign(:pr_form_open, false)
       |> assign(:follow_up_form_open, true)
       |> assign(:follow_up_prompt, "")}
    else
      stale_drawer_action(socket)
    end
  end

  def handle_event("follow_up_form_change", %{"follow_up" => params}, socket) do
    {:noreply, assign(socket, :follow_up_prompt, params["prompt"] || "")}
  end

  def handle_event("cancel_follow_up_run", _params, socket) do
    {:noreply,
     socket
     |> assign(:follow_up_form_open, false)
     |> assign(:follow_up_prompt, "")}
  end

  def handle_event("submit_follow_up_run", %{"follow_up" => params}, socket) do
    if (socket.assigns.follow_up_form_open or socket.assigns.sidebar_mode == :run_thread) and
         current_drawer_action?(socket, params, :follow_up) do
      opts =
        case String.trim(params["prompt"] || "") do
          "" ->
            []

          prompt ->
            [
              prompt: prompt,
              author: current_user_author(socket),
              author_profile_id: socket.assigns.profile_id
            ]
        end

      do_start_run(socket, [expected_result: drawer_result(params)] ++ opts)
    else
      stale_drawer_action(socket)
    end
  end

  # --- Run Execution & Decision Events ---

  def handle_event("run_spec", _params, socket) do
    do_start_run(socket, [])
  end

  def handle_event("start_run", _params, socket) do
    do_start_run(socket, [])
  end

  def handle_event("stop_planning", _params, socket) do
    thread = socket.assigns.active_thread
    mod = runtime_mod()

    result =
      if function_exported?(mod, :cancel_planner, 1) do
        case mod.cancel_planner(thread.id) do
          {:error, :not_running} ->
            FactoryHarnessUi.Runtime.PlannerRunner.recover_interrupted(thread.id)

          other ->
            other
        end
      else
        {:error, :not_running}
      end

    case result do
      :ok ->
        {:noreply,
         socket
         |> load_thread_details(thread.id)
         |> put_flash(:info, "Stopped planning turn")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not stop planner: #{inspect(reason)}")}
    end
  end

  def handle_event("start_shared_fly_run", _, socket) do
    %{cloud_account: account, active_workspace: workspace, active_thread: thread} = socket.assigns

    if workspace && thread && workspace.sync_mode == "linked" && fly_enabled?(account, workspace) do
      prompt = socket.assigns.composer_body

      {:noreply,
       start_async(socket, :shared_fly_run, fn ->
         RunMirror.launch_fly(workspace, thread, prompt)
       end)}
    else
      {:noreply, put_flash(socket, :error, "Cloud runs are unavailable for this workspace")}
    end
  end

  def handle_event("toggle_shared_run_control", _, socket) do
    %{active_thread: thread, active_workspace: workspace, shared_run_control: pending} =
      socket.assigns

    if thread && workspace && workspace.sync_mode == "linked" && DocBridge.writable?(workspace) do
      {:noreply,
       assign(socket, :shared_run_control, if(pending == thread.id, do: nil, else: thread.id))}
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "shared_run_command",
        %{"command" => %{"action" => action, "text" => text}},
        socket
      )
      when action in ["steer", "follow_up", "abort"] do
    run = socket.assigns.sidebar_run
    workspace = socket.assigns.active_workspace

    result =
      with %{sync_mode: "linked"} <- workspace,
           %{owner_user_id: owner} when is_binary(owner) <- run,
           true <- owner != get_in(socket.assigns.cloud_account || %{}, ["user", "id"]),
           true <- action == "abort" or String.trim(text) != "" do
        RunMirror.command(workspace, run, %{
          "type" => action,
          "text" => text,
          "by" => current_user_author(socket)
        })
      else
        _ -> {:error, :team_control_unavailable}
      end

    case result do
      :ok -> {:noreply, put_flash(socket, :info, "Command sent")}
      _ -> {:noreply, put_flash(socket, :error, "Could not send command to this run")}
    end
  end

  def handle_event("stop_run", _params, socket) do
    thread = socket.assigns.active_thread

    case runtime_mod().send_command(thread.id, %{"type" => "abort"}) do
      :ok ->
        {:noreply,
         socket
         |> load_thread_details(thread.id)
         |> put_flash(:info, "Stop signal sent to active run")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not stop run: #{inspect(reason)}")}
    end
  end

  def handle_event("submit_decision", %{"decision" => params}, socket) do
    thread = socket.assigns.active_thread
    msg_id = parse_int(params["message_id"])
    request_id = params["request_id"] || "decision-#{msg_id}"
    choice_int = parse_int(params["choice"])
    note = non_blank(params["text"])
    author = current_user_author(socket)

    run = Threads.latest_run(thread.id)
    msg = Enum.find(Threads.list_messages(thread.id), &(&1.id == msg_id))
    decision_info = if msg, do: Helpers.decision_data(msg, run), else: nil

    chosen_label =
      if decision_info && choice_int do
        case Enum.find(decision_info.alternatives, &(&1.index == choice_int)) do
          %{label: label} -> label
          nil -> "Option #{choice_int}"
        end
      else
        nil
      end

    summary =
      [chosen_label, note]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" — ")
      |> case do
        "" -> "Submitted"
        val -> val
      end

    cmd =
      %{"type" => "answer", "request_id" => request_id, "by" => author}
      |> maybe_put("choice", choice_int)
      |> maybe_put("text", note)

    remote_shared? =
      match?(%{allow_team_control: true, run_dir: nil}, run) and
        match?(%{sync_mode: "linked"}, socket.assigns.active_workspace)

    pending? =
      not is_nil(msg) and (runtime_mod().run_active?(thread.id) or remote_shared?) and
        Helpers.pending_decision?(msg, run) and
        decision_info.request_id == request_id

    with true <- pending?,
         :ok <- send_run_decision(socket, thread, run, cmd, remote_shared?) do
      updated_meta =
        msg.metadata
        |> Map.put("answered", true)
        |> Map.put("answer_choice", choice_int)
        |> Map.put("answer_summary", summary)

      if not remote_shared?, do: Threads.update_message(msg, %{metadata: updated_meta})

      {:ok, _} =
        Threads.create_message(thread, %{
          role: "user",
          author: author,
          author_profile_id: socket.assigns.profile_id,
          kind: "chat",
          body: "Decision answer: #{summary}",
          metadata: %{"run_id" => run.id}
        })

      # The harness decision_answer event owns the run and thread status.
      {:noreply,
       socket
       |> load_thread_details(thread.id)
       |> put_flash(:info, "Answer sent to active run")}
    else
      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "Could not send your answer. Check the run and try again.")}

      _ ->
        {:noreply, put_flash(socket, :error, "This decision is no longer pending.")}
    end
  end

  def handle_event("resume_run", params, socket) do
    thread = socket.assigns.active_thread
    resume_params = Map.get(params, "resume", params)
    message = non_blank(resume_params["message"])
    run = current_action_run(thread, resume_params)

    cond do
      is_nil(run) ->
        {:noreply, put_flash(socket, :error, "No saved run available to resume.")}

      not Helpers.resumable_run?(run, socket.assigns.run_active?, socket.assigns.planner_active?) ->
        {:noreply, put_flash(socket, :error, "This run cannot be resumed right now.")}

      true ->
        opts = if message, do: [message: message], else: []

        case runtime_mod().resume_run(thread, run, opts) do
          {:ok, _resumed} ->
            socket =
              socket
              |> assign(:pr_form_open, false)
              |> assign(:pr_form_location, :channel)
              |> load_thread_details(thread.id)
              |> assign(:composer_mode, :plan)
              |> put_flash(:info, "Resumed Factory Harness run")

            socket = maybe_open_run_thread_url(socket, thread, run.id)
            {:noreply, socket}

          {:error, reason} ->
            {:noreply,
             put_flash(socket, :error, "Could not resume run: #{format_runtime_error(reason)}")}
        end
    end
  end

  # --- Open Pull Request Events ---

  def handle_event("sync_pr_status", _params, socket) do
    socket = assign(socket, :header_popover, nil)
    thread = socket.assigns.active_thread

    cond do
      is_nil(thread) ->
        {:noreply, socket}

      (is_nil(thread.pr_url) or thread.pr_url == "") and is_nil(thread.pr_number) ->
        {:noreply, put_flash(socket, :info, "No pull request linked to this thread yet.")}

      true ->
        case call_sync_pr_status(thread, []) do
          {:ok, {:updated, updated}} ->
            {:noreply,
             socket
             |> load_thread_details(updated.id)
             |> refresh_workspace_threads()
             |> put_flash(:info, "PR status updated: #{Helpers.status_label(updated.status)}")}

          {:ok, :unchanged} ->
            {:noreply,
             socket
             |> load_thread_details(thread.id)
             |> refresh_workspace_threads()
             |> put_flash(
               :info,
               "PR status is up to date (#{Helpers.status_label(thread.status)})"
             )}

          {:error, reason} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not refresh PR status: #{format_runtime_error(reason)}"
             )}
        end
    end
  end

  def handle_event("start_open_pr", params, socket) do
    thread = socket.assigns.active_thread
    allow_blocked? = params["allow_blocked"] == "true"

    case current_action_run(thread, params) do
      %{status: status} = run
      when status == "finished" or (status == "blocked" and allow_blocked?) ->
        verification = Map.get(socket.assigns.verifications_by_run_id, run.id)

        result_id =
          parse_int(params["result_id"]) || Helpers.latest_result_id(run, socket.assigns.messages)

        pr_form = %{
          "run_id" => run.id,
          "result_id" => result_id,
          "allow_blocked" => allow_blocked?,
          "title" => Helpers.default_pr_title(thread, socket.assigns.spec_content),
          "body" =>
            Helpers.default_pr_body(thread, socket.assigns.spec_content, run, verification)
        }

        location =
          case params["location"] do
            "pane" -> :pane
            "banner" -> :banner
            "verification" -> :verification
            _ -> :channel
          end

        {:noreply,
         socket
         |> reset_pr_draft()
         |> assign(
           pr_form_open: true,
           pr_form: pr_form,
           pr_form_location: location,
           follow_up_form_open: false,
           follow_up_prompt: ""
         )}

      _ ->
        {:noreply,
         put_flash(socket, :error, "Open the latest finished result to create a pull request.")}
    end
  end

  # --- Post-Review Verification Planning & Execution Events ---

  def handle_event("plan_verification", params, socket) do
    thread = socket.assigns.active_thread
    run_id = parse_int(params["run_id"])

    run =
      (run_id && Enum.find(socket.assigns.runs, &(&1.id == run_id))) ||
        socket.assigns.latest_run

    cond do
      is_nil(thread) or is_nil(run) ->
        {:noreply, put_flash(socket, :error, "Select a finished run to plan verification.")}

      true ->
        case call_runtime(:plan_verification, [thread, run]) do
          {:ok, verification} ->
            {:noreply,
             socket
             |> load_thread_details(thread.id)
             |> maybe_sync_verification_drawer(verification)
             |> put_flash(:info, "Started verification planning")}

          {:error, reason} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not plan verification: #{format_runtime_error(reason)}"
             )}
        end
    end
  end

  def handle_event("run_verification", params, socket) do
    thread = socket.assigns.active_thread
    verification = lookup_verification_from_params(socket, params)

    cond do
      is_nil(thread) or is_nil(verification) ->
        {:noreply, put_flash(socket, :error, "Verification plan not found.")}

      true ->
        case call_runtime(:run_verification, [thread, verification]) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> load_thread_details(thread.id)
             |> put_flash(:info, "Started local verification")}

          {:error, reason} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not start verification: #{format_runtime_error(reason)}"
             )}
        end
    end
  end

  def handle_event("stop_verification", _params, socket) do
    thread = socket.assigns.active_thread

    if is_nil(thread) do
      {:noreply, socket}
    else
      case call_runtime(:stop_verification, [thread.id]) do
        :ok ->
          {:noreply,
           socket
           |> load_thread_details(thread.id)
           |> put_flash(:info, "Stopped verification")}

        {:error, :not_running} ->
          {:noreply, load_thread_details(socket, thread.id)}

        {:error, reason} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Could not stop verification: #{format_runtime_error(reason)}"
           )}
      end
    end
  end

  def handle_event("resume_from_verification_failure", params, socket) do
    thread = socket.assigns.active_thread
    verification = lookup_verification_from_params(socket, params)

    cond do
      is_nil(thread) or is_nil(verification) ->
        {:noreply, put_flash(socket, :error, "Verification record not found.")}

      true ->
        case call_runtime(:resume_from_verification_failure, [thread, verification]) do
          {:ok, _run} ->
            {:noreply,
             socket
             |> load_thread_details(thread.id)
             |> refresh_workspace_threads()
             |> put_flash(:info, "Resumed run to fix failing verification gates")}

          {:error, reason} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not resume run: #{format_runtime_error(reason)}"
             )}
        end
    end
  end

  def handle_event("inspect_verification_gate", params, socket) do
    handle_event("open_verification_plan", Map.put(params, "tab", "evidence"), socket)
  end

  def handle_event("open_verification_plan", params, socket) do
    id = parse_int(params["verification_id"])

    case Map.get(socket.assigns.verifications_by_id, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Verification plan not found.")}

      verification ->
        socket =
          if socket.assigns.sidebar_verification_id == id do
            socket
          else
            json_text =
              case call_runtime(:read_verification_plan, [verification]) do
                {:ok, text} when is_binary(text) -> text
                _ -> encode_plan_fallback(verification.plan_json)
              end

            assign(socket,
              sidebar_verification_id: id,
              verification_plan_json: json_text,
              verification_plan_saved_json: json_text,
              verification_plan_error: nil
            )
          end

        {:noreply,
         socket
         |> reset_model_control()
         |> clear_run_param()
         |> assign(:sidebar_mode, :verification_plan)
         |> assign(
           :verification_drawer_tab,
           parse_verification_drawer_tab(params["tab"], :structured)
         )
         |> assign(
           :verification_selected_gate_id,
           params["gate_id"] || first_gate_id(verification)
         )
         |> assign(:verification_visual_capture_id, nil)
         |> assign(:verification_coverage_file, nil)}
    end
  end

  def handle_event("select_verification_evidence_filter", %{"filter" => filter}, socket) do
    allowed = ~w(all visual coverage security performance migration generic)
    next = if filter in allowed, do: filter, else: "all"
    {:noreply, assign(socket, :verification_evidence_filter, next)}
  end

  def handle_event("select_verification_visual_capture", %{"capture_id" => id}, socket) do
    {:noreply, assign(socket, :verification_visual_capture_id, id)}
  end

  def handle_event("select_verification_coverage_file", %{"path" => path}, socket) do
    {:noreply, assign(socket, :verification_coverage_file, path)}
  end

  def handle_event("record_verification_review", params, socket) do
    id = parse_int(params["verification_id"])
    gate_id = socket.assigns.verification_selected_gate_id

    with true <- socket.assigns.sidebar_mode == :verification_plan,
         true <- id == socket.assigns.sidebar_verification_id,
         %{} = verification <- Map.get(socket.assigns.verifications_by_id, id),
         {:ok, updated} <-
           EvidenceArtifacts.record_review_action(
             verification,
             gate_id,
             params["action"],
             params["target"]
           ) do
      {:noreply, load_thread_details(socket, updated.thread_id)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Review not saved. Reopen the current evidence.")}
    end
  end

  def handle_event("set_verification_drawer_tab", %{"tab" => tab}, socket) do
    next_tab = parse_verification_drawer_tab(tab, :structured)
    {:noreply, assign(socket, :verification_drawer_tab, next_tab)}
  end

  def handle_event("verification_plan_json_change", %{"plan_json" => text}, socket) do
    error =
      case Jason.decode(text) do
        {:ok, %{"gates" => gates}} when is_list(gates) -> nil
        {:ok, %{}} -> "Plan JSON must include a `gates` array."
        {:ok, _} -> "Verification plan must be a JSON object."
        {:error, err} -> "Invalid JSON: #{Exception.message(err)}"
      end

    {:noreply,
     socket
     |> assign(:verification_plan_json, text)
     |> assign(:verification_plan_error, error)}
  end

  def handle_event("revert_verification_plan", _params, socket) do
    {:noreply,
     socket
     |> assign(:verification_plan_json, socket.assigns.verification_plan_saved_json)
     |> assign(:verification_plan_error, nil)}
  end

  def handle_event("save_verification_plan", params, socket) do
    verification =
      Map.get(socket.assigns.verifications_by_id, socket.assigns.sidebar_verification_id)

    json_text = Map.get(params, "plan_json", socket.assigns.verification_plan_json)

    cond do
      is_nil(verification) ->
        {:noreply, put_flash(socket, :error, "Verification plan not found.")}

      json_text == socket.assigns.verification_plan_saved_json ->
        {:noreply, socket}

      true ->
        case call_runtime(:save_verification_plan, [verification, json_text]) do
          {:ok, updated} ->
            pretty =
              case call_runtime(:read_verification_plan, [updated]) do
                {:ok, text} when is_binary(text) -> text
                _ -> encode_plan_fallback(updated.plan_json)
              end

            {:noreply,
             socket
             |> load_thread_details(updated.thread_id)
             |> assign(:verification_plan_json, pretty)
             |> assign(:verification_plan_saved_json, pretty)
             |> assign(:verification_plan_error, nil)
             |> put_flash(:info, "Saved verification plan")}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:verification_plan_json, json_text)
             |> assign(:verification_plan_error, format_runtime_error(reason))}
        end
    end
  end

  def handle_event("cancel_open_pr", _params, socket) do
    {:noreply,
     socket
     |> reset_pr_draft()
     |> assign(:pr_form_open, false)
     |> assign(:pr_form_location, :channel)}
  end

  def handle_event("pr_form_change", %{"pr" => params}, socket) do
    changes = Map.take(params, ["title", "body"])
    {:noreply, update(socket, :pr_form, &Map.merge(&1, changes))}
  end

  def handle_event("draft_pr_copy", _params, socket) do
    thread = socket.assigns.active_thread
    ws = socket.assigns.active_workspace
    run = thread && current_action_run(thread, socket.assigns.pr_form)

    cond do
      not socket.assigns.pr_form_open or is_nil(thread) or is_nil(run) ->
        {:noreply, socket}

      socket.assigns.drafting_pr_copy? ->
        {:noreply, socket}

      true ->
        token = socket.assigns.pr_draft_token + 1

        original = Map.take(socket.assigns.pr_form, ["title", "body"])
        opts = [workspace: ws] ++ credentials_opts()

        {:noreply,
         socket
         |> assign(:drafting_pr_copy?, true)
         |> assign(:pr_draft_token, token)
         |> start_async({:draft_pr_copy, token}, fn ->
           # Resuming a blocked run can change its checkout without changing the run ID.
           diff =
             case runtime_mod().draft_summary(run) do
               {:ok, summary} -> summary
               _ -> %{}
             end

           with {:ok, draft} <-
                  UtilityModel.draft_pr_copy(thread, run, [diff_summary: diff] ++ opts) do
             {:ok, draft, original}
           end
         end)}
    end
  end

  def handle_event("confirm_open_pr", %{"pr" => params}, socket) do
    thread = Threads.get_thread!(socket.assigns.active_thread.id)
    run = current_action_run(thread, params)
    run_id = socket.assigns.pr_form["run_id"]

    allow_blocked? =
      socket.assigns.pr_form["allow_blocked"] == true and params["allow_blocked"] == "true"

    title = String.trim(params["title"] || "")
    body = String.trim(params["body"] || "")

    valid_status? =
      not is_nil(run) and
        (run.status == "finished" or (run.status == "blocked" and allow_blocked?))

    cond do
      not socket.assigns.pr_form_open or not valid_status? or
        run.id != run_id or parse_int(params["result_id"]) != socket.assigns.pr_form["result_id"] or
          thread.pr_url not in [nil, ""] ->
        {:noreply,
         socket
         |> assign(:pr_form_open, false)
         |> put_flash(
           :error,
           "The run changed. Review the latest result before opening a pull request."
         )}

      title == "" ->
        {:noreply,
         socket
         |> assign(:pr_form, %{
           "run_id" => run_id,
           "result_id" => socket.assigns.pr_form["result_id"],
           "allow_blocked" => allow_blocked?,
           "title" => title,
           "body" => body
         })
         |> put_flash(:error, "Pull request title cannot be blank.")}

      true ->
        pr_opts =
          [title: title, body: body] ++
            if(allow_blocked?, do: [allow_blocked: true], else: [])

        case runtime_mod().open_pr(thread, run, pr_opts) do
          {:ok, pr_info} ->
            pr_url = pr_info[:url] || pr_info["url"]
            pr_number = pr_info[:number] || pr_info["number"]
            branch = pr_info[:branch] || pr_info["branch"] || "spec/#{thread.slug}"

            reloaded = Threads.get_thread!(thread.id)

            reloaded =
              if is_nil(reloaded.pr_url) or reloaded.pr_url == "" do
                {:ok, updated} =
                  Threads.update_thread(reloaded, %{
                    pr_url: pr_url,
                    pr_number: pr_number,
                    status: "pr_open"
                  })

                updated
              else
                reloaded
              end

            existing_pr_msg? =
              Threads.list_messages(reloaded.id)
              |> Enum.any?(&(&1.kind == "pr" and (&1.metadata || %{})["url"] == pr_url))

            if not existing_pr_msg? do
              {:ok, _} =
                Threads.create_message(reloaded, %{
                  role: "system",
                  author: "Factory Harness",
                  kind: "pr",
                  body: "Opened pull request ##{pr_number} on GitHub.",
                  metadata: %{
                    "url" => pr_url,
                    "number" => pr_number,
                    "branch" => branch,
                    "allow_blocked" => allow_blocked?
                  }
                })
            end

            {:noreply,
             socket
             |> assign(:pr_form_open, false)
             |> assign(:pr_form_location, :channel)
             |> load_thread_details(reloaded.id)
             |> refresh_workspace_threads()
             |> put_flash(:info, "Pull request ##{pr_number} opened")}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:pr_form, %{
               "run_id" => run_id,
               "result_id" => socket.assigns.pr_form["result_id"],
               "allow_blocked" => allow_blocked?,
               "title" => title,
               "body" => body
             })
             |> put_flash(
               :error,
               "Could not open pull request: #{format_runtime_error(reason)}"
             )}
        end
    end
  end

  # --- Lightweight Epics & Multi-Hop Lineage Events ---

  def handle_event("open_new_epic_modal", _params, socket) do
    {:noreply,
     socket
     |> reset_model_control()
     |> assign(:customizing_proposal, nil)
     |> assign(:new_epic_modal_open, true)
     |> assign(:new_epic_form, %{"title" => "", "slug" => "", "goal" => ""})
     |> assign(:new_epic_error, nil)}
  end

  def handle_event("close_new_epic_modal", _params, socket) do
    {:noreply,
     socket
     |> assign(:customizing_proposal, nil)
     |> assign(:new_epic_modal_open, false)
     |> assign(:new_epic_error, nil)}
  end

  def handle_event("new_epic_form_change", %{"epic" => params}, socket) do
    form = %{
      "title" => params["title"] || "",
      "slug" => params["slug"] || "",
      "goal" => params["goal"] || ""
    }

    {:noreply, assign(socket, :new_epic_form, form)}
  end

  def handle_event("submit_new_epic", %{"epic" => params}, socket) do
    ws = socket.assigns.active_workspace

    if is_nil(ws) do
      {:noreply, socket}
    else
      attrs = %{
        "title" => String.trim(params["title"] || ""),
        "slug" => String.trim(params["slug"] || ""),
        "goal" => String.trim(params["goal"] || "")
      }

      case create_destination(socket, ws, attrs, &Epics.create_epic/2) do
        {:ok, epic} ->
          {:noreply,
           socket
           |> assign(:customizing_proposal, nil)
           |> assign(:new_epic_modal_open, false)
           |> assign(:new_epic_error, nil)
           |> refresh_epics_state(ws.id)
           |> put_flash(:info, "Created epic #{epic.slug}")
           |> push_patch(to: ~p"/workspaces/#{ws.id}/epics/#{epic.slug}")}

        {:error, changeset} ->
          {:noreply, assign(socket, :new_epic_error, format_changeset_errors(changeset))}
      end
    end
  end

  def handle_event("set_epics_filter", %{"filter" => filter}, socket)
      when filter in ["all", "needs_you", "active", "shipped"] do
    {:noreply, assign(socket, :epics_filter, filter)}
  end

  def handle_event("set_epic_tab", %{"tab" => tab_str}, socket) do
    tab = parse_epic_tab(tab_str, :status)

    socket =
      socket
      |> assign(:epic_tab, tab)
      |> assign(:attach_thread_menu_open?, false)
      |> then(fn s ->
        if tab != :lineage, do: assign(s, :selected_lineage_node_id, nil), else: s
      end)

    {:noreply, socket}
  end

  def handle_event("select_lineage_node", %{"thread_id" => id_str}, socket) do
    id = parse_int(id_str)

    next =
      if socket.assigns.selected_lineage_node_id == id, do: nil, else: id

    {:noreply, assign(socket, :selected_lineage_node_id, next)}
  end

  def handle_event("close_lineage_inspector", _params, socket) do
    {:noreply, assign(socket, :selected_lineage_node_id, nil)}
  end

  def handle_event("start_edit_epic_goal", _params, socket) do
    goal =
      case socket.assigns.active_epic_view do
        %{epic: epic} -> epic.goal || ""
        _ -> ""
      end

    {:noreply,
     socket
     |> assign(:editing_epic_goal?, true)
     |> assign(:epic_goal_input, goal)}
  end

  def handle_event("cancel_edit_epic_goal", _params, socket) do
    {:noreply, assign(socket, :editing_epic_goal?, false)}
  end

  def handle_event("save_epic_goal", %{"goal" => goal}, socket) do
    case socket.assigns.active_epic_view do
      %{epic: epic} ->
        case Epics.update_epic(epic, %{"goal" => String.trim(goal || "")}) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> assign(:editing_epic_goal?, false)
             |> refresh_epics_state(epic.workspace_id)
             |> put_flash(:info, "Updated epic goal")}

          {:error, changeset} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not update goal: #{format_changeset_errors(changeset)}"
             )}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_attach_thread_menu", _params, socket) do
    open? = not socket.assigns.attach_thread_menu_open?

    unassigned =
      if open? and socket.assigns.active_workspace do
        Epics.list_unassigned_threads(socket.assigns.active_workspace.id)
      else
        socket.assigns.unassigned_threads
      end

    {:noreply,
     socket
     |> assign(:attach_thread_menu_open?, open?)
     |> assign(:unassigned_threads, unassigned)}
  end

  def handle_event("attach_thread_to_epic", %{"thread_id" => tid_str}, socket) do
    tid = parse_int(tid_str)

    case {socket.assigns.active_epic_view, tid && Threads.get_thread(tid)} do
      {%{epic: epic}, %Thread{epic_id: nil} = thread} ->
        case Epics.attach_thread_to_epic(epic, thread) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> assign(:attach_thread_menu_open?, false)
             |> refresh_epics_state(epic.workspace_id)
             |> put_flash(:info, "Added #{thread.slug} to #{epic.slug}")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Could not attach thread: #{inspect(reason)}")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("detach_thread_from_epic", %{"thread_id" => tid_str}, socket) do
    tid = parse_int(tid_str)

    case {socket.assigns.active_workspace, socket.assigns.active_epic_view,
          tid && Threads.get_thread(tid)} do
      {%{id: ws_id} = ws, %{epic: %{id: epic_id, workspace_id: ws_id}},
       %Thread{workspace_id: ws_id, epic_id: epic_id} = thread} ->
        case Epics.detach_thread_from_epic(thread) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> refresh_epics_state(ws.id)
             |> then(fn s ->
               if s.assigns.selected_lineage_node_id == thread.id,
                 do: assign(s, :selected_lineage_node_id, nil),
                 else: s
             end)
             |> put_flash(:info, "Removed #{thread.slug} from epic")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Could not detach thread: #{inspect(reason)}")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("start_new_spec_in_epic", _params, socket) do
    ws = socket.assigns.active_workspace
    epic = socket.assigns.active_epic_view && socket.assigns.active_epic_view.epic

    if is_nil(ws) do
      {:noreply, socket}
    else
      ws = Workspaces.get_workspace!(ws.id)

      form = %{
        "thread_type" => "spec",
        "title" => "",
        "prompt" => "",
        "design_package_path" => "",
        "repo_path" => List.first(ws.repo_paths) || "",
        "planner" => ws.default_planner,
        "builder" => ws.default_builder,
        "reviewer" => ws.default_reviewer
      }

      {:noreply,
       socket
       |> reset_model_control()
       |> assign(:active_workspace, ws)
       |> assign(:view_mode, :new_thread)
       |> assign(:customizing_proposal, nil)
       |> assign(:pending_new_thread_epic_id, epic && epic.id)
       |> assign(:new_thread_form, form)
       |> assign(:new_thread_error, nil)
       |> assign(:page_title, "New spec thread")
       |> close_planner_other()}
    end
  end

  def handle_event("spawn_child_spec_from_inspector", %{"thread_id" => tid_str}, socket) do
    ws = socket.assigns.active_workspace
    tid = parse_int(tid_str)

    case {ws, tid && Threads.get_thread(tid)} do
      {%{id: ws_id}, %Thread{workspace_id: ws_id, thread_type: type} = source}
      when type in ["research", "design"] ->
        {:noreply,
         socket
         |> assign(:inspector_handoff_id, source.id)
         |> assign(:selected_lineage_node_id, nil)
         |> push_patch(to: ~p"/workspaces/#{ws.id}/threads/#{source.id}")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_header_popover", %{"name" => name}, socket) do
    target =
      case name do
        "checkout" -> :checkout
        "handoff" -> :handoff
        "more" -> :more
        "lineage" -> :lineage
        _ -> nil
      end

    next = if socket.assigns.header_popover == target, do: nil, else: target

    {:noreply,
     socket
     |> assign(:header_popover, next)
     |> assign(:composer_roles_open?, false)
     |> assign(:epic_picker_open?, false)
     |> assign(:epic_picker_query, "")}
  end

  def handle_event("close_header_popover", _params, socket) do
    {:noreply, assign(socket, :header_popover, nil)}
  end

  def handle_event("copy_checkout_path", %{"copied" => true}, socket) do
    {:noreply,
     socket
     |> assign(:header_popover, nil)
     |> put_flash(:info, "Copied checkout path to clipboard")}
  end

  def handle_event("copy_checkout_path", _params, socket) do
    {:noreply,
     socket
     |> assign(:header_popover, :checkout)
     |> put_flash(
       :error,
       "Could not copy the checkout path. Select the path and copy it manually."
     )}
  end

  def handle_event("toggle_epic_picker", _params, socket) do
    open? = not socket.assigns.epic_picker_open?

    socket =
      socket
      |> assign(:header_popover, nil)
      |> assign(:composer_roles_open?, false)
      |> assign(:epic_picker_open?, open?)
      |> assign(:epic_picker_query, "")

    {:noreply, socket}
  end

  def handle_event("close_epic_picker", _params, socket) do
    {:noreply,
     socket
     |> assign(:epic_picker_open?, false)
     |> assign(:epic_picker_query, "")}
  end

  def handle_event("epic_picker_filter_change", %{"query" => query}, socket) do
    {:noreply, assign(socket, :epic_picker_query, query || "")}
  end

  def handle_event("set_thread_epic", %{"epic_id" => epic_id_str}, socket) do
    thread = socket.assigns.active_thread
    ws = socket.assigns.active_workspace

    if is_nil(thread) or is_nil(ws) do
      {:noreply, socket}
    else
      target_epic =
        case parse_int(epic_id_str) do
          nil -> nil
          id -> Epics.get_epic(id)
        end

      case Epics.set_thread_epic(thread, target_epic) do
        {:ok, _updated} ->
          msg =
            if target_epic,
              do: "Labeled thread with epic: #{target_epic.slug}",
              else: "Removed epic label"

          {:noreply,
           socket
           |> assign(:epic_picker_open?, false)
           |> assign(:epic_picker_query, "")
           |> load_thread_details(thread.id)
           |> refresh_epics_state(ws.id)
           |> put_flash(:info, msg)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Could not update epic: #{inspect(reason)}")}
      end
    end
  end

  def handle_event("create_and_attach_thread_epic", params, socket) do
    thread = socket.assigns.active_thread
    ws = socket.assigns.active_workspace
    query = String.trim(params["query"] || socket.assigns.epic_picker_query || "")

    cond do
      is_nil(thread) or is_nil(ws) or query == "" ->
        {:noreply, socket}

      true ->
        matches = EpicComponents.exact_epic_matches(Epics.list_epics(ws.id), query)

        case matches do
          [epic] ->
            handle_event("set_thread_epic", %{"epic_id" => to_string(epic.id)}, socket)

          [] ->
            create_picker_epic(socket, ws, thread, query)

          _ ->
            {:noreply, put_flash(socket, :error, "Choose an epic from the matching labels.")}
        end
    end
  end

  def handle_event("open_spawn_epic_modal", _params, socket) do
    thread = socket.assigns.active_thread
    ws = socket.assigns.active_workspace

    if is_nil(thread) or is_nil(ws) do
      {:noreply, socket}
    else
      starter_specs = build_starter_epic_specs(thread, socket.assigns.design_package)

      form = %{
        "epic_id" => if(thread.epic_id, do: to_string(thread.epic_id), else: ""),
        "epic_title" => thread.title,
        "epic_goal" => "",
        "repo_path" => thread.repo_path || List.first(ws.repo_paths) || "",
        "specs" => starter_specs
      }

      {:noreply,
       socket
       |> assign(:header_popover, nil)
       |> reset_model_control()
       |> assign(:spawn_epic_modal_open, true)
       |> assign(:spawn_epic_form, form)
       |> assign(:spawn_epic_error, nil)}
    end
  end

  def handle_event("close_spawn_epic_modal", _params, socket) do
    {:noreply, reset_spawn_epic_modal(socket)}
  end

  def handle_event("spawn_epic_form_change", %{"spawn" => params}, socket) do
    prev = socket.assigns.spawn_epic_form || %{}
    prev_rows = prev["specs"] || []
    updated_rows = merge_spawn_epic_rows(prev_rows, params["specs"] || %{})

    form = %{
      "epic_id" => Map.get(params, "epic_id", prev["epic_id"] || ""),
      "epic_title" => Map.get(params, "epic_title", prev["epic_title"] || ""),
      "epic_goal" => Map.get(params, "epic_goal", prev["epic_goal"] || ""),
      "repo_path" => Map.get(params, "repo_path", prev["repo_path"] || ""),
      "specs" => updated_rows
    }

    {:noreply, assign(socket, :spawn_epic_form, form)}
  end

  def handle_event("add_spawn_epic_spec_row", _params, socket) do
    rows =
      (socket.assigns.spawn_epic_form["specs"] || []) ++
        [%{"selected" => true, "title" => "", "summary" => "", "screen_file" => ""}]

    {:noreply, update(socket, :spawn_epic_form, &Map.put(&1, "specs", rows))}
  end

  def handle_event("remove_spawn_epic_spec_row", %{"index" => idx_str}, socket) do
    idx = parse_int(idx_str) || -1
    rows = socket.assigns.spawn_epic_form["specs"] || []

    updated =
      if idx >= 0 and length(rows) > 1 do
        List.delete_at(rows, idx)
      else
        rows
      end

    {:noreply, update(socket, :spawn_epic_form, &Map.put(&1, "specs", updated))}
  end

  def handle_event("submit_spawn_epic", %{"spawn" => params}, socket) do
    source = socket.assigns.active_thread
    ws = socket.assigns.active_workspace

    if not socket.assigns.spawn_epic_modal_open or is_nil(source) or is_nil(ws) do
      {:noreply, socket}
    else
      prev_rows = socket.assigns.spawn_epic_form["specs"] || []
      rows = merge_spawn_epic_rows(prev_rows, params["specs"] || %{})
      repo_path = params["repo_path"] || source.repo_path

      selected_specs =
        rows
        |> Enum.filter(fn row ->
          row["selected"] != false and String.trim(row["title"] || "") != ""
        end)
        |> Enum.map(fn row ->
          %{
            "title" => String.trim(row["title"]),
            "repo_path" => repo_path,
            "summary" => non_blank(row["summary"])
          }
        end)

      attrs = %{
        "epic_id" => params["epic_id"],
        "epic_title" => String.trim(params["epic_title"] || ""),
        "epic_goal" => String.trim(params["epic_goal"] || ""),
        "specs" => selected_specs
      }

      case Epics.spawn_epic_and_specs_from_thread(source, attrs) do
        {:ok, %{epic: epic, specs: specs}} ->
          spec_noun = if length(specs) == 1, do: "spec", else: "specs"

          flash_msg =
            if String.trim(to_string(params["epic_id"] || "")) != "" do
              "Added #{length(specs)} linked #{spec_noun} to epic #{epic.slug}"
            else
              "Created epic #{epic.slug} with #{length(specs)} linked #{spec_noun}"
            end

          {:noreply,
           socket
           |> reset_spawn_epic_modal()
           |> refresh_workspace_threads()
           |> refresh_epics_state(ws.id)
           |> put_flash(:info, flash_msg)
           |> push_patch(to: ~p"/workspaces/#{ws.id}/epics/#{epic.slug}?tab=lineage")}

        {:error, :no_specs_requested} ->
          {:noreply, assign(socket, :spawn_epic_error, "Select at least one spec with a title.")}

        {:error, changeset} when is_struct(changeset, Ecto.Changeset) ->
          {:noreply, assign(socket, :spawn_epic_error, format_changeset_errors(changeset))}

        {:error, reason} ->
          {:noreply,
           assign(socket, :spawn_epic_error, "Could not create epic: #{inspect(reason)}")}
      end
    end
  end

  defp sandbox_form_attrs(ws, params) do
    existing = Workspaces.sandbox_policy(ws)

    presets =
      for key <- ~w(package_registries github_readonly),
          params["preset_#{key}"] == "true",
          do: key

    %{
      "mode" => params["mode"] || existing.mode,
      "egress_mode" => params["egress_mode"] || existing.egress_mode,
      "egress_presets" => presets,
      "allowed_domains" => existing.allowed_domains,
      "allow_loopback_tests" => params["allow_loopback_tests"] == "true"
    }
  end

  defp maybe_assign_env_tab(socket, :environment, tab) do
    assign(
      socket,
      :workspace_env_tab,
      if(tab in ~w(sandbox secrets), do: tab, else: "containerfile")
    )
  end

  defp maybe_assign_env_tab(socket, _mode, _tab), do: socket

  defp maybe_assign_models_params(socket, :models, params) do
    socket =
      case params["tab"] do
        tab when tab in ["roles", "catalog"] -> assign(socket, :models_tab, tab)
        _ -> socket
      end

    case role_from_param(params["pick"]) do
      nil ->
        socket

      role ->
        assign(socket, models_tab: "roles", models_picker_role: role, models_picker_search: "")
    end
  end

  defp maybe_assign_models_params(socket, _mode, _params), do: socket

  defp reset_workspace_documents(socket) do
    socket
    |> assign(
      workspace_doc_active: "todo",
      workspace_todo_content: "",
      workspace_todo_tab: "checklist",
      workspace_todo_ai_open: false,
      workspace_todo_completed_open: nil,
      workspace_todo_ai_error: nil,
      workspace_todo_status_label: nil,
      workspace_todo_ai_prompt: "",
      workspace_todo_ai_proposal: nil,
      workspace_todo_undo: nil,
      workspace_initiatives_content: nil,
      workspace_initiatives_tab: "overview",
      workspace_initiatives_ai_open: false,
      workspace_initiatives_ai_error: nil,
      workspace_initiatives_status_label: nil,
      workspace_initiatives_ai_prompt: "",
      workspace_initiatives_ai_proposal: nil,
      workspace_initiatives_undo: nil,
      workspace_container_prompt: "",
      workspace_container_undo: nil,
      workspace_env_tab: "containerfile",
      workspace_env_refine_open: false,
      workspace_env_preview_format: "seatbelt",
      workspace_sandbox_status_label: nil,
      workspace_sandbox_draft: nil
    )
    |> set_recipe(nil)
  end

  defp load_workspace_documents(socket, ws, thread, mode) do
    cond do
      # A tab patch must not rebase a draft onto someone else's newer file.
      mode == :environment and is_binary(socket.assigns.workspace_container_draft) ->
        socket

      mode == :environment ->
        current =
          case WorkspaceDocs.read_containerfile(ws) do
            {:ok, content} -> content
            _ -> nil
          end

        if current == socket.assigns.workspace_containerfile,
          do: socket,
          else: set_recipe(socket, current)

      mode == :thread and Helpers.general_thread?(thread) ->
        current_todo = WorkspaceDocs.read_todo(ws)
        current_init = WorkspaceDocs.read_initiatives(ws, missing: nil)

        socket
        |> then(fn s ->
          if current_todo == s.assigns.workspace_todo_content,
            do: s,
            else: set_todo(s, current_todo)
        end)
        |> then(fn s ->
          if current_init == s.assigns.workspace_initiatives_content,
            do: s,
            else: set_initiatives(s, current_init)
        end)

      true ->
        socket
    end
  end

  defp set_todo(socket, content) do
    assign(socket,
      workspace_todo_content: content,
      workspace_todo_status_label: nil,
      workspace_todo_ai_error: nil,
      workspace_todo_ai_proposal: nil,
      workspace_todo_undo: nil
    )
  end

  defp set_initiatives(socket, content) do
    assign(socket,
      workspace_initiatives_content: content,
      workspace_initiatives_status_label: nil,
      workspace_initiatives_ai_error: nil,
      workspace_initiatives_ai_proposal: nil,
      workspace_initiatives_undo: nil
    )
  end

  defp recipe_revision(nil), do: nil
  defp recipe_revision(content), do: :crypto.hash(:sha256, content) |> Base.encode16()

  defp stage_recipe_base(%{assigns: %{workspace_container_draft: nil}} = socket, previous),
    do: set_recipe(socket, previous)

  defp stage_recipe_base(socket, _previous), do: socket

  defp set_recipe(socket, content) do
    assign(socket,
      workspace_containerfile: content,
      workspace_container_revision: recipe_revision(content),
      workspace_container_draft: nil,
      workspace_env_status_label: nil,
      workspace_env_refine_error: nil,
      workspace_container_undo: nil,
      workspace_container_proposal: nil,
      workspace_container_build_status: :idle,
      workspace_container_build_log: nil,
      workspace_build_token: nil
    )
  end

  defp document_error(socket, {:error, :stale}),
    do: put_flash(socket, :error, "The document changed. Reload before trying again.")

  defp document_error(socket, {:error, :read_only}), do: read_only_notice(socket)

  defp document_error(socket, _),
    do: put_flash(socket, :error, "Could not update the workspace document.")

  defp todo_event("toggle_workspace_todo_item", %{"line" => raw}, socket, ws) do
    with {line, ""} when line >= 0 <- Integer.parse(to_string(raw)),
         {:ok, updated} <-
           WorkspaceDocs.toggle_todo_item(ws, line,
             expected: socket.assigns.workspace_todo_content
           ) do
      socket |> set_todo(updated) |> assign(:workspace_todo_status_label, "Saved")
    else
      error -> todo_error(socket, error)
    end
  end

  defp todo_event("save_workspace_todo", %{"content" => content}, socket, ws) do
    save_todo(socket, ws, content, socket.assigns.workspace_todo_content, "Saved")
  end

  defp todo_event("quick_add_workspace_todo", %{"text" => raw}, socket, ws) do
    case String.trim(to_string(raw)) do
      "" ->
        socket

      item_text ->
        current = socket.assigns.workspace_todo_content || ""
        updated = WorkspaceDocs.append_todo_item(current, item_text)
        save_todo(socket, ws, updated, current, "Added")
    end
  end

  defp todo_event("ai_edit_workspace_todo", %{"instruction" => instruction}, socket, ws) do
    propose_todo(socket, ws, String.trim(instruction), append_on_error: true)
  end

  defp todo_event("ai_preset_workspace_todo", %{"preset" => preset}, socket, ws) do
    instruction =
      case preset do
        "group" ->
          "Group open tasks cleanly under ## Next up and ## Backlog by priority, keeping all #slug links."

        "archive" ->
          "Move completed tasks into a ## Completed section without removing any open tasks or #slug links."

        "tighten" ->
          "Tighten and clarify checklist item wording while preserving every task, section, and #slug link."

        _ ->
          ""
      end

    propose_todo(socket, ws, instruction, append_on_error: false)
  end

  defp todo_event("apply_todo_ai_proposal", _, socket, ws) do
    case socket.assigns.workspace_todo_ai_proposal do
      %{previous: previous, proposed: proposed} ->
        case WorkspaceDocs.write_todo(ws, proposed, expected: previous) do
          {:ok, saved} ->
            socket
            |> set_todo(saved)
            |> assign(:workspace_todo_undo, %{previous: previous, applied: saved})
            |> assign(:workspace_todo_status_label, "Updated")
            |> put_flash(:info, "Applied AI update to todo.md")

          error ->
            todo_error(socket, error)
        end

      _ ->
        socket
    end
  end

  defp todo_event("undo_workspace_todo", _, socket, ws) do
    case socket.assigns.workspace_todo_undo do
      %{previous: previous, applied: applied} ->
        case WorkspaceDocs.write_todo(ws, previous, expected: applied) do
          {:ok, saved} ->
            socket
            |> set_todo(saved)
            |> assign(:workspace_todo_status_label, "Reverted")
            |> put_flash(:info, "Reverted todo.md update")

          error ->
            todo_error(socket, error)
        end

      _ ->
        socket
    end
  end

  defp todo_event("discard_todo_ai_proposal", _, socket, _),
    do: assign(socket, :workspace_todo_ai_proposal, nil)

  defp todo_event("promote_todo_to_spec", %{"line" => raw}, socket, ws) do
    content = socket.assigns.workspace_todo_content

    with {line, ""} <- Integer.parse(to_string(raw)),
         items = WorkspaceDocs.parse_todo_items(content),
         %{text: text} <- Enum.find(items, &(&1.line_index == line)),
         attrs = %{
           title: String.slice(text, 0, 72),
           thread_type: "spec",
           repo_path: List.first(ws.repo_paths),
           source_thread_id: socket.assigns.active_thread.id
         },
         {:ok, {thread, updated}} <- promote_item(ws, attrs, line, content) do
      socket
      |> set_todo(updated)
      |> assign(:workspace_todo_status_label, "Spec created")
      |> refresh_workspace_threads()
      |> put_flash(:info, "Created spec ##{thread.slug}")
    else
      error -> todo_error(socket, error)
    end
  end

  defp todo_event("create_starter_initiatives", _, socket, ws) do
    starter = WorkspaceDocs.default_initiatives()

    case WorkspaceDocs.write_initiatives(ws, starter, expected: nil) do
      {:ok, saved} ->
        socket
        |> set_initiatives(saved)
        |> assign(:workspace_initiatives_tab, "markdown")
        |> assign(:workspace_initiatives_status_label, "Created")

      error ->
        initiatives_error(socket, error)
    end
  end

  defp todo_event("save_workspace_initiatives", %{"content" => content}, socket, ws) do
    expected = socket.assigns.workspace_initiatives_content

    case WorkspaceDocs.write_initiatives(ws, content, expected: expected) do
      {:ok, saved} ->
        socket
        |> set_initiatives(saved)
        |> assign(:workspace_initiatives_status_label, "Saved")

      error ->
        initiatives_error(socket, error)
    end
  end

  defp todo_event("ai_edit_workspace_initiatives", %{"instruction" => instruction}, socket, ws) do
    case String.trim(to_string(instruction)) do
      "" ->
        socket

      trimmed ->
        case WorkspaceDocs.ai_edit_initiatives(ws, trimmed, credentials_opts()) do
          {:ok, proposal} ->
            assign(socket,
              workspace_initiatives_ai_prompt: "",
              workspace_initiatives_ai_open: false,
              workspace_initiatives_ai_error: nil,
              workspace_initiatives_ai_proposal: proposal
            )

          {:error, _} ->
            assign(socket,
              workspace_initiatives_ai_error:
                "Could not draft an initiatives.md update. Try again or edit Markdown directly.",
              workspace_initiatives_status_label: nil,
              workspace_initiatives_ai_proposal: nil
            )
        end
    end
  end

  defp todo_event("apply_initiatives_ai_proposal", _, socket, ws) do
    case socket.assigns.workspace_initiatives_ai_proposal do
      %{previous: previous, proposed: proposed} ->
        case WorkspaceDocs.write_initiatives(ws, proposed, expected: previous) do
          {:ok, saved} ->
            socket
            |> set_initiatives(saved)
            |> assign(:workspace_initiatives_undo, %{previous: previous, applied: saved})
            |> assign(:workspace_initiatives_status_label, "Updated")
            |> put_flash(:info, "Applied update to initiatives.md")

          error ->
            initiatives_error(socket, error)
        end

      _ ->
        socket
    end
  end

  defp todo_event("discard_initiatives_ai_proposal", _, socket, _),
    do: assign(socket, :workspace_initiatives_ai_proposal, nil)

  defp todo_event("undo_workspace_initiatives", _, socket, ws) do
    case socket.assigns.workspace_initiatives_undo do
      %{previous: previous, applied: applied} ->
        case WorkspaceDocs.undo_initiatives(ws, previous, applied) do
          {:ok, saved} ->
            socket
            |> set_initiatives(saved)
            |> assign(:workspace_initiatives_status_label, "Reverted")
            |> put_flash(:info, "Reverted initiatives.md update")

          error ->
            initiatives_error(socket, error)
        end

      _ ->
        socket
    end
  end

  defp todo_event(_, _, socket, _), do: socket

  defp initiatives_error(socket, error) do
    socket |> assign(:workspace_initiatives_status_label, nil) |> document_error(error)
  end

  defp todo_error(socket, error) do
    socket |> assign(:workspace_todo_status_label, nil) |> document_error(error)
  end

  defp propose_todo(socket, _ws, "", _opts), do: socket

  defp propose_todo(socket, ws, instruction, opts) do
    case WorkspaceDocs.ai_edit_todo(ws, instruction, opts) do
      {:ok, proposal} ->
        assign(socket,
          workspace_todo_ai_prompt: "",
          workspace_todo_ai_open: false,
          workspace_todo_ai_error: nil,
          workspace_todo_ai_proposal: proposal
        )

      {:error, _} ->
        assign(socket,
          workspace_todo_ai_error:
            "The organizer couldn't update this list. Try again or edit Markdown.",
          workspace_todo_status_label: nil,
          workspace_todo_ai_proposal: nil
        )
    end
  end

  defp promote_item(ws, attrs, line, content) do
    Threads.defer_broadcasts(fn ->
      FactoryHarnessUi.Repo.transact(
        fn ->
          with true <- WorkspaceDocs.read_todo(ws) == content,
               {:ok, thread} <- Threads.create_thread(ws, attrs),
               {:ok, updated} <-
                 WorkspaceDocs.link_todo_item(ws, line, thread.slug, expected: content) do
            {:ok, {thread, updated}}
          else
            false -> {:error, :stale}
            error -> error
          end
        end,
        mode: :immediate
      )
    end)
  end

  defp save_todo(socket, ws, content, expected, status_label) do
    case WorkspaceDocs.write_todo(ws, content, expected: expected) do
      {:ok, saved} ->
        socket
        |> set_todo(saved)
        |> assign(:workspace_todo_status_label, status_label)
        |> put_flash(:info, "Saved workspace todo.md")

      error ->
        todo_error(socket, error)
    end
  end

  defp container_event("generate_workspace_containerfile", _, socket, ws) do
    case ContainerGenerator.generate(ws, expected: socket.assigns.workspace_containerfile) do
      {:ok, %{content: content}} ->
        socket
        |> assign(:active_workspace, Workspaces.get_workspace!(ws.id))
        |> set_recipe(content)
        |> assign(:workspace_env_status_label, "Generated")
        |> put_flash(:info, "Generated workspace Containerfile")

      error ->
        document_error(socket, error)
    end
  end

  defp container_event(
         "save_workspace_containerfile",
         %{"content" => content} = params,
         socket,
         ws
       ) do
    saved = socket.assigns.workspace_containerfile
    revision = params["revision"] || socket.assigns.workspace_container_revision

    if revision == recipe_revision(saved) do
      save_recipe(socket, ws, content, saved)
    else
      document_error(socket, {:error, :stale})
    end
  end

  defp container_event(
         "refine_workspace_containerfile",
         %{"instruction" => instruction},
         socket,
         ws
       ) do
    refine_containerfile(socket, ws, instruction, :custom)
  end

  defp container_event("refine_preset_workspace_containerfile", %{"preset" => preset}, socket, ws) do
    instruction =
      case preset do
        "postgres" ->
          "Add postgresql-client-16 and jq to the apt-get install layer."

        "playwright" ->
          "Add Playwright Chromium system runtime libraries (libnss3, libatk1.0-0, libgbm1, libasound2)."

        "trim" ->
          "Combine RUN layers and clean apt lists to keep the final image compact."

        _ ->
          ""
      end

    refine_containerfile(socket, ws, instruction, :preset)
  end

  defp container_event("apply_containerfile_proposal", _, socket, ws) do
    case socket.assigns.workspace_container_proposal do
      %{previous: previous, proposed: proposed} ->
        case WorkspaceDocs.write_containerfile(ws, proposed, expected: previous) do
          {:ok, saved} ->
            socket
            |> set_recipe(saved)
            |> assign(:workspace_container_undo, %{previous: previous, applied: saved})
            |> assign(:workspace_env_status_label, "Updated")
            |> put_flash(:info, "Applied AI refinement to Containerfile")

          error ->
            document_error(socket, error)
        end

      _ ->
        socket
    end
  end

  defp container_event("undo_workspace_containerfile", _, socket, ws) do
    case socket.assigns.workspace_container_undo do
      %{previous: previous, applied: applied} ->
        case WorkspaceDocs.write_containerfile(ws, previous, expected: applied) do
          {:ok, saved} ->
            socket
            |> set_recipe(saved)
            |> assign(:workspace_env_status_label, "Reverted")
            |> put_flash(:info, "Reverted Containerfile update")

          error ->
            document_error(socket, error)
        end

      _ ->
        socket
    end
  end

  defp container_event("discard_containerfile_proposal", _, socket, _),
    do: assign(socket, :workspace_container_proposal, nil)

  defp container_event("publish_workspace_containerfile", params, socket, ws) do
    account = socket.assigns.cloud_account
    org_id = params["org_id"]
    user_id = get_in(account, ["user", "id"])
    content = socket.assigns.workspace_containerfile
    token = make_ref()

    cond do
      not is_binary(user_id) or params["user_id"] != user_id or
          not Enum.any?(runner_images_orgs(account), &(&1["id"] == org_id)) ->
        put_flash(socket, :error, "Select an organization with runner images enabled.")

      socket.assigns.workspace_container_build_status == :building ->
        socket

      is_nil(content) or WorkspaceDocs.read_containerfile(ws) != {:ok, content} ->
        document_error(socket, {:error, :stale})

      true ->
        socket
        |> assign(
          workspace_container_build_status: :building,
          workspace_container_build_log: nil,
          workspace_build_token: token
        )
        |> start_async({:workspace_publish, ws.id, token}, fn ->
          RunnerImages.publish_workspace(org_id, ws, user_id: user_id, expected: content)
        end)
    end
  end

  defp container_event("build_workspace_containerfile", _, socket, ws) do
    content = socket.assigns.workspace_containerfile
    token = make_ref()

    cond do
      socket.assigns.workspace_container_build_status == :building ->
        socket

      is_nil(content) or WorkspaceDocs.read_containerfile(ws) != {:ok, content} ->
        document_error(socket, {:error, :stale})

      true ->
        socket
        |> assign(
          workspace_container_build_status: :building,
          workspace_container_build_log: nil,
          workspace_build_token: token
        )
        |> start_async({:workspace_build, ws.id, token}, fn ->
          RunnerImages.build_workspace_local(ws, expected: content)
        end)
    end
  end

  defp container_event("repair_workspace_containerfile", _, socket, ws) do
    with log when is_binary(log) and log != "" <- socket.assigns.workspace_container_build_log,
         true <-
           WorkspaceDocs.read_containerfile(ws) == {:ok, socket.assigns.workspace_containerfile},
         {:ok, proposal} <- ContainerGenerator.repair_from_error(ws, log) do
      assign(socket, :workspace_container_proposal, proposal)
    else
      false ->
        document_error(socket, {:error, :stale})

      _ ->
        put_flash(
          socket,
          :error,
          "AI repair unavailable. Edit the Containerfile or try again later."
        )
    end
  end

  defp container_event(_, _, socket, _), do: socket

  defp refine_containerfile(socket, ws, instruction, kind) do
    with text when text != "" <- String.trim(instruction),
         {:ok, proposal} <- ContainerGenerator.refine(ws, text),
         false <- kind == :preset and proposal.model == "deterministic" do
      assign(socket,
        workspace_container_prompt: "",
        workspace_env_refine_error: nil,
        workspace_env_refine_open: false,
        workspace_container_proposal: proposal
      )
    else
      "" ->
        socket

      _ ->
        assign(
          socket,
          :workspace_env_refine_error,
          "Couldn’t create a proposal. Check your model connection and try again."
        )
    end
  end

  defp save_recipe(socket, ws, content, expected) do
    case WorkspaceDocs.write_containerfile(ws, content, expected: expected) do
      {:ok, saved} ->
        socket
        |> set_recipe(saved)
        |> assign(:workspace_env_status_label, "Saved")
        |> put_flash(:info, "Saved workspace Containerfile")

      error ->
        document_error(socket, error)
    end
  end

  # --- PubSub Live Updates ---

  @impl true
  def handle_info({:design_mode, mode}, socket) do
    send_update(FactoryHarnessUiWeb.DesignStage,
      id: "stage-#{socket.assigns.active_thread.id}",
      action: {:mode, mode}
    )

    {:noreply, socket}
  end

  def handle_info({:pathguided_account, account}, socket) do
    socket = assign(socket, cloud_account: account, workspaces: Workspaces.list_workspaces())

    socket =
      if socket.assigns.view_mode == :activity do
        socket |> assign(:activity_quick_reply_sent, nil) |> refresh_global_activity()
      else
        socket
      end

    workspace = socket.assigns.active_workspace

    if workspace && workspace.sync_mode == "linked" &&
         workspace.cloud_user_id != get_in(account || %{}, ["user", "id"]) do
      {:noreply, push_patch(socket, to: ~p"/accounts")}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:shared_sync_status, id, status, queued}, socket) do
    if match?(%{id: ^id}, socket.assigns.active_workspace),
      do: {:noreply, assign(socket, shared_status: status, shared_queued: queued)},
      else: {:noreply, socket}
  end

  def handle_info({:shared_reactions_updated, id}, socket) do
    if match?(%{id: ^id}, socket.assigns.active_thread),
      do: {:noreply, assign(socket, :shared_reactions, Events.reactions(id))},
      else: {:noreply, socket}
  end

  def handle_info({:custom_emojis_updated, workspace_id}, socket) do
    if match?(%{id: ^workspace_id}, socket.assigns.active_workspace) do
      custom_emojis = Emojis.list_custom_emojis(workspace_id)

      {:noreply,
       socket
       |> assign(:custom_emojis, custom_emojis)
       |> push_event("custom_emojis:updated", %{
         custom_emojis: Emojis.serialize_custom_emojis(custom_emojis)
       })}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:shared_topic_frame, topic, "trace:chunk", {:binary, cipher}}, socket) do
    if topic == socket.assigns.shared_run_topic do
      workspace = socket.assigns.active_workspace

      case RunMirror.decrypt_trace(workspace, topic, cipher, socket.assigns.shared_run_key) do
        {:ok, frames, key} ->
          {:noreply, socket |> assign(:shared_run_key, key) |> append_shared_trace(frames)}

        _ ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info({:shared_topic_frame, _, _, _}, socket), do: {:noreply, socket}

  def handle_info({:shared_workspace_frame, id, event, payload}, socket) do
    if match?(%{id: ^id}, socket.assigns.active_workspace),
      do: {:noreply, shared_frame(socket, event, payload)},
      else: {:noreply, socket}
  end

  def handle_info({:clear_shared_typing, user, ref}, socket) do
    typing = socket.assigns.shared_typing
    typing = if match?({_, ^ref}, typing[user]), do: Map.delete(typing, user), else: typing
    {:noreply, assign(socket, :shared_typing, typing)}
  end

  def handle_info({:design_variant_updated, id}, socket) do
    if socket.assigns.design_stage && socket.assigns.active_thread.id == id do
      send_update(FactoryHarnessUiWeb.DesignStage, id: "stage-#{id}", action: :variants)
    end

    {:noreply, socket}
  end

  def handle_info({:design_width, width}, socket),
    do: {:noreply, assign(socket, :design_width, width)}

  def handle_info({:design_attach, label, text}, socket),
    do: {:noreply, DesignStudio.attach(socket, label, text)}

  def handle_info({:design_prompt, text}, socket),
    do: handle_event("send_message", %{"composer" => %{"body" => text}}, socket)

  def handle_info({:design_refresh, receipt}, socket) do
    socket = DesignStudio.reload(socket)
    socket = if is_nil(receipt), do: update(socket, :design_refresh, &(&1 + 1)), else: socket
    {:noreply, if(receipt, do: assign(socket, :design_undo, {nil, receipt}), else: socket)}
  end

  def handle_info({:expire_snap, ref}, socket) do
    case socket.assigns.design_undo do
      {^ref, _} -> {:noreply, assign(socket, :design_undo, nil)}
      _ -> {:noreply, socket}
    end
  end

  def handle_info({:profile_image_changed, profile_id}, socket) do
    if ProfileImages.valid_id?(profile_id) do
      viewer = socket.assigns[:profile_id]

      loaded_author? =
        Enum.any?(socket.assigns[:messages] || [], fn m ->
          Map.get(m, :role) == "user" and Map.get(m, :author_profile_id) == profile_id
        end)

      if profile_id == viewer or loaded_author? do
        {:noreply, refresh_profile_image_owner(socket, profile_id)}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info({:model_preferences_updated, keys}, socket) do
    {:noreply, assign(socket, :preferred_models, keys)}
  end

  def handle_info({:model_catalog_updated, catalog}, socket) do
    fingerprint = ModelCatalog.fingerprint(catalog)

    # Always take the new catalog: a refresh can change only status
    # fields (last_error / refreshed_at), which the Accounts page shows,
    # and dropping those updates would leave stale status on screen.
    # When the menu-relevant fingerprint is unchanged the rendered menu
    # HTML is identical, so LiveView's DOM patch is a no-op for an open
    # menu select.
    {:noreply,
     socket
     |> assign(:model_catalog, catalog)
     |> assign(:model_catalog_fingerprint, fingerprint)}
  end

  def handle_info({:workspace_activity, workspace_id, thread_id}, socket) do
    case socket.assigns.active_workspace do
      nil -> {:noreply, socket}
      %{id: ^workspace_id} -> {:noreply, socket}
      _ -> {:noreply, refresh_background_activity(socket, thread_id)}
    end
  end

  def handle_info({:workspace_alert_cleared, workspace_id, thread_id}, socket) do
    case socket.assigns.active_workspace do
      nil -> {:noreply, socket}
      %{id: ^workspace_id} -> {:noreply, socket}
      _ -> {:noreply, apply_cleared_alerts(socket, [thread_id])}
    end
  end

  def handle_info({:queued_follow_ups_updated, thread_id, run_id, items}, socket) do
    if match?(%Thread{id: ^thread_id}, socket.assigns.active_thread) and
         (is_nil(socket.assigns.sidebar_run_id) or socket.assigns.sidebar_run_id == run_id or
            match?(%{id: ^run_id}, socket.assigns.latest_run)) do
      {:noreply, assign(socket, :queued_follow_ups, items)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({event, thread_id}, socket)
      when event in [:thread_updated] do
    {:noreply, handle_thread_pubsub_update(socket, thread_id)}
  end

  def handle_info({:thread_alert_cleared, thread_id}, socket) do
    {:noreply, apply_cleared_alerts(socket, [thread_id])}
  end

  def handle_info({:planner_stream_event, thread_id, progress_message_id, event}, socket) do
    if socket.assigns.active_thread &&
         socket.assigns.active_thread.id == thread_id &&
         socket.assigns.sidebar_mode == :planner_thread &&
         socket.assigns.sidebar_planner_message_id == progress_message_id do
      entries = PlannerTrace.apply_event(socket.assigns.planner_stream_entries, event)
      {:noreply, assign(socket, :planner_stream_entries, entries)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({event, thread_id, _payload}, socket)
      when event in [
             :planner_status,
             :message_created,
             :message_updated,
             :run_updated,
             :verification_updated
           ] do
    {:noreply, handle_thread_pubsub_update(socket, thread_id)}
  end

  def handle_info({:proactive_updated, _ws_id, tid}, socket) do
    if match?(%Thread{id: ^tid}, socket.assigns.active_thread) do
      {:noreply, maybe_reload_proactive(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:workspace_updated, workspace_id}, socket) do
    workspaces = Workspaces.list_workspaces()

    socket =
      socket
      |> assign(:workspaces, workspaces)
      |> then(fn s ->
        if s.assigns.active_workspace && s.assigns.active_workspace.id == workspace_id do
          ws = Workspaces.get_workspace!(workspace_id)

          if ws.repo_paths != s.assigns.active_workspace.repo_paths,
            do: send(self(), :repository_search_changed)

          s
          |> assign(:active_workspace, ws)
          |> then(fn s ->
            if s.assigns.view_mode == :repositories do
              assign(s, :repo_statuses, Workspaces.list_repo_statuses(ws))
            else
              s
            end
          end)
          |> then(fn s ->
            if s.assigns.active_thread do
              s
              |> DesignStudio.load(s.assigns.active_thread, s.assigns.design_package)
              |> assign_thread_repo_state(s.assigns.active_thread, ws)
            else
              s
            end
          end)
          |> assign(:threads, Threads.list_threads(workspace_id))
          |> assign(:archived_threads, Threads.list_threads(workspace_id, archived: :archived))
          |> refresh_epics_state(workspace_id)
          |> refresh_shared_attachments()
        else
          s
        end
      end)

    {:noreply, socket}
  end

  def handle_info({:attachment_analyzed, thread_id, _attachment}, socket) do
    if match?(%Thread{id: ^thread_id}, socket.assigns.active_thread) do
      {:noreply,
       assign(socket, :message_attachments, ChatAttachments.grouped_by_message(thread_id))}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:thread_deleted, thread_id}, socket) do
    socket = refresh_workspace_threads(socket)

    if match?(%Thread{id: ^thread_id}, socket.assigns.active_thread) do
      {:noreply,
       socket
       |> cancel_search_timer()
       |> discard_search_work(clear_results: true)
       # Clear the deleted thread through normal routing without unmounting the editor.
       |> assign(:keep_files_on_thread_delete, socket.assigns.view_mode == :files)
       |> push_patch(
         to: ~p"/workspaces/#{socket.assigns.active_workspace.id}",
         replace: socket.assigns.view_mode == :files
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:repository_search_changed, socket) do
    socket = discard_search_work(socket, clear_results: true)

    if socket.assigns.view_mode == :search do
      handle_event("search_submit", %{"query" => socket.assigns.search_query}, socket)
    else
      {:noreply, socket}
    end
  end

  def handle_info({:local_search_index, {id, _}, info}, socket) do
    a = socket.assigns

    if a.view_mode == :search and a.active_workspace.id == id and a.search_submitted? and
         a.search_scope not in ["threads", "specs", "files", "journeys"] and
         info.status in [:ready, :error] and
         (info.status == :error or
            a.repository_notice in [:pending, :updating, :keyword, :unavailable] or
            (info[:upsert_files] || 0) > 0 or (info[:delete_files] || 0) > 0) do
      if a.search_loading or not is_nil(a.search_preview) do
        {:noreply, assign(socket, :search_pending_rerun, true)}
      else
        {:noreply, start_search_auto_rerun(socket)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info({:search_status, status}, socket) do
    socket = assign(socket, :search_status, status)

    socket =
      if socket.assigns.view_mode == :search do
        maybe_trigger_auto_rerun(socket, status)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info({:search_debounce, ref}, socket) do
    if socket.assigns.search_timer == ref do
      socket = assign(socket, :search_timer, nil)

      if socket.assigns.view_mode == :search do
        query = socket.assigns.search_query || ""
        trimmed = String.trim(query)

        cond do
          trimmed == "" ->
            {:noreply, socket}

          String.length(trimmed) > 500 ->
            {:noreply, socket}

          true ->
            {:noreply, start_search_submission(socket, query)}
        end
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info({:search_loading_visible, token}, socket) do
    if socket.assigns.search_loading and socket.assigns.search_loading_token == token and
         socket.assigns.view_mode == :search do
      {:noreply, assign(socket, :search_loading_visible, true)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:clock_tick, socket) do
    if connected?(socket), do: Process.send_after(self(), :clock_tick, 1_000)
    {:noreply, assign(socket, :now, DateTime.utc_now())}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # --- Internal Helpers ---

  defp search_query_from_params(params) when is_map(params) do
    cond do
      is_binary(Map.get(params, "query")) -> Map.get(params, "query")
      is_binary(get_in(params, ["search", "query"])) -> get_in(params, ["search", "query"])
      is_binary(Map.get(params, "value")) -> Map.get(params, "value")
      is_binary(get_in(params, ["search", "value"])) -> get_in(params, ["search", "value"])
      true -> nil
    end
  end

  defp search_query_from_params(query) when is_binary(query), do: query
  defp search_query_from_params(_), do: nil

  defp handle_search_query_change(socket, query) do
    query = if is_binary(query), do: query, else: ""
    socket = cancel_search_timer(socket)
    trimmed = String.trim(query)

    cond do
      trimmed == "" ->
        socket
        |> discard_search_work(clear_results: true)
        |> assign(:search_query, query)

      String.length(trimmed) > 500 ->
        socket
        |> discard_search_work(clear_results: true)
        |> assign(:search_query, query)

      true ->
        socket =
          if socket.assigns.search_submitted? or socket.assigns.search_loading or
               socket.assigns.search_active_key != nil do
            invalidate_search_submission(socket)
          else
            socket
          end

        ref = make_ref()
        Process.send_after(self(), {:search_debounce, ref}, 300)

        socket
        |> assign(:search_query, query)
        |> assign(:search_timer, ref)
        |> assign(:search_error, nil)
    end
  end

  defp start_search_submission(socket, query) do
    case socket.assigns.active_workspace do
      nil ->
        socket

      workspace ->
        socket = socket |> cancel_search_timer() |> cancel_search_async()
        token = socket.assigns.search_token + 1
        loading_token = socket.assigns.search_loading_token + 1
        key = {:search, workspace.id, token}
        scope = socket.assigns.search_scope
        starting_status = Search.status()
        Process.send_after(self(), {:search_loading_visible, loading_token}, 300)

        socket
        |> assign(:search_query, query)
        |> assign(:search_token, token)
        |> assign(:search_preview, nil)
        |> assign(:search_active_key, key)
        |> assign(:search_loading, true)
        |> assign(:search_loading_visible, false)
        |> assign(:search_loading_token, loading_token)
        |> assign(:search_error, nil)
        |> assign(:search_submitted?, true)
        |> assign(:search_starting_status, starting_status)
        |> assign(:search_rerun_flags, %{indexing: false, model: false})
        |> assign(:search_pending_rerun, false)
        |> assign(:search_status, starting_status)
        |> start_async(key, fn ->
          FactoryHarnessUi.UnifiedSearch.query(workspace, query, scope)
        end)
    end
  end

  defp start_search_auto_rerun(socket) do
    case socket.assigns.active_workspace do
      nil ->
        socket

      workspace ->
        socket = cancel_search_async(socket)
        token = socket.assigns.search_token + 1
        loading_token = socket.assigns.search_loading_token + 1
        key = {:search, workspace.id, token}
        scope = socket.assigns.search_scope
        query = socket.assigns.search_query
        Process.send_after(self(), {:search_loading_visible, loading_token}, 300)

        socket
        |> assign(:search_token, token)
        |> assign(:search_preview, nil)
        |> assign(:search_active_key, key)
        |> assign(:search_loading, true)
        |> assign(:search_loading_visible, false)
        |> assign(:search_loading_token, loading_token)
        |> assign(:search_error, nil)
        |> start_async(key, fn ->
          FactoryHarnessUi.UnifiedSearch.query(workspace, query, scope)
        end)
    end
  end

  defp maybe_trigger_auto_rerun(socket, status) do
    starting = socket.assigns.search_starting_status

    if is_map(starting) and socket.assigns.search_submitted? do
      flags = socket.assigns.search_rerun_flags

      indexing_condition =
        starting.indexing == true and status.indexing == false and not flags.indexing

      model_now_complete? = status.model == :ready and Map.get(status, :pending, 0) == 0

      model_starting_complete? =
        starting.model == :ready and Map.get(starting, :pending, 0) == 0

      model_condition =
        model_now_complete? and not model_starting_complete? and not flags.model

      if indexing_condition or model_condition do
        new_flags = %{
          indexing: flags.indexing or indexing_condition,
          model: flags.model or model_condition
        }

        socket = assign(socket, :search_rerun_flags, new_flags)

        if socket.assigns.search_loading or not is_nil(socket.assigns.search_preview) do
          assign(socket, :search_pending_rerun, true)
        else
          start_search_auto_rerun(socket)
        end
      else
        socket
      end
    else
      socket
    end
  end

  defp invalidate_search_submission(socket) do
    socket = cancel_search_async(socket)

    socket
    |> assign(:search_token, socket.assigns.search_token + 1)
    |> assign(:search_loading, false)
    |> assign(:search_loading_visible, false)
    |> assign(:search_loading_token, socket.assigns.search_loading_token + 1)
    |> assign(:search_error, nil)
    |> assign(:search_submitted?, false)
    |> assign(:search_starting_status, nil)
    |> assign(:search_rerun_flags, %{indexing: false, model: false})
    |> assign(:search_pending_rerun, false)
  end

  defp discard_search_work(socket, opts) do
    socket = invalidate_search_submission(socket)

    if Keyword.get(opts, :clear_results, true) do
      assign(socket,
        search_results: [],
        search_selected_index: 0,
        search_action_menu_open: false,
        search_preview: nil,
        repository_notice: nil
      )
    else
      socket
    end
  end

  defp cancel_search_timer(socket) do
    case socket.assigns[:search_timer] do
      ref when is_reference(ref) -> Process.cancel_timer(ref)
      _ -> :ok
    end

    assign(socket, :search_timer, nil)
  end

  defp cancel_search_async(socket) do
    case socket.assigns[:search_active_key] do
      nil ->
        socket

      key ->
        socket
        |> cancel_async(key)
        |> assign(:search_active_key, nil)
    end
  end

  defp reset_search_for_workspace_change(socket) do
    socket
    |> assign(:start_work_modal, nil)
    |> cancel_search_timer()
    |> discard_search_work(clear_results: true)
    |> assign(:search_query, "")
    |> assign(:search_status, nil)
    |> assign(:browser_request, nil)
    |> assign(:search_scope, "all")
    |> assign(:auto_open_file, nil)
    |> assign(:pending_scroll_target, nil)
  end

  defp search_failed(socket) do
    socket
    |> assign(:search_loading, false)
    |> assign(:search_loading_visible, false)
    |> assign(:search_error, :failed)
    |> assign(:search_pending_rerun, false)
  end

  defp return_to_thread(socket) do
    socket = assign(socket, :view_mode, :thread)

    case socket.assigns.active_thread do
      nil -> socket
      thread -> load_thread_details(socket, thread.id)
    end
  end

  defp show_workspace_view(socket, mode, target) do
    socket
    |> cancel_search_timer()
    |> invalidate_search_submission()
    |> assign(
      view_mode: mode,
      page_title: String.capitalize(Atom.to_string(mode)),
      browser_request: %{mode: mode, target: target, token: make_ref()}
    )
  end

  defp open_thread_result(socket, result) do
    cond do
      replaces_unsaved_file?(socket.assigns, result) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Close search and save or discard your file edits before opening this result."
         )}

      true ->
        workspace_id = socket.assigns.active_workspace.id
        socket = invalidate_search_submission(socket)

        case result.source do
          :thread ->
            socket =
              socket
              |> assign(:pending_scroll_target, nil)
              |> assign(:auto_open_file, nil)

            {:noreply,
             push_patch(socket, to: "/workspaces/#{workspace_id}/threads/#{result.thread_id}")}

          :message ->
            {path, target_id} = message_destination(workspace_id, result)

            socket =
              socket
              |> assign(:pending_scroll_target, %{
                thread_id: result.thread_id,
                element_id: target_id
              })
              |> assign(:auto_open_file, nil)

            {:noreply, push_patch(socket, to: path)}

          :file ->
            case result.filename do
              "workspace:initiatives.md" ->
                {:noreply,
                 socket
                 |> assign(:workspace_doc_active, "initiatives")
                 |> assign(:auto_open_file, nil)
                 |> assign(:pending_scroll_target, nil)
                 |> push_patch(to: ~p"/workspaces/#{workspace_id}/general")}

              "workspace:todo.md" ->
                {:noreply,
                 socket
                 |> assign(:workspace_doc_active, "todo")
                 |> assign(:auto_open_file, nil)
                 |> assign(:pending_scroll_target, nil)
                 |> push_patch(to: ~p"/workspaces/#{workspace_id}/general")}

              "research:" <> rest ->
                case String.split(rest, ":", parts: 2) do
                  [slug, file_path] when slug != "" and file_path != "" ->
                    {:noreply,
                     push_navigate(socket,
                       to:
                         "/workspaces/#{workspace_id}/research/#{slug}?file=#{URI.encode_www_form(file_path)}"
                     )}

                  [slug] when slug != "" ->
                    {:noreply,
                     push_navigate(socket, to: "/workspaces/#{workspace_id}/research/#{slug}")}

                  _ ->
                    {:noreply, socket}
                end

              _ ->
                socket =
                  socket
                  |> assign(:auto_open_file, %{
                    thread_id: result.thread_id,
                    filename: result.filename
                  })
                  |> assign(:pending_scroll_target, nil)

                {:noreply,
                 push_patch(socket, to: "/workspaces/#{workspace_id}/threads/#{result.thread_id}")}
            end

          _ ->
            {:noreply, socket}
        end
    end
  end

  defp replaces_unsaved_file?(assigns, result) do
    assigns.active_thread != nil and file_has_changes?(assigns) and
      (result.thread_id != assigns.active_thread.id or
         (result.source == :file and result.filename != assigns.sidebar_file))
  end

  defp message_destination(workspace_id, result) do
    base = "/workspaces/#{workspace_id}/threads/#{result.thread_id}"

    cond do
      is_nil(result.message_id) ->
        {base, nil}

      is_nil(result.run_id) or result.message_kind in ["result", "pr"] ->
        {base <> "#message-#{result.message_id}", "message-#{result.message_id}"}

      true ->
        {base <> "?run=#{result.run_id}#thread-message-#{result.message_id}",
         "thread-message-#{result.message_id}"}
    end
  end

  defp maybe_open_auto_file(socket, %Thread{} = thread) do
    case socket.assigns[:auto_open_file] do
      %{thread_id: thread_id, filename: filename} ->
        socket = assign(socket, :auto_open_file, nil)

        if thread_id == thread.id and is_binary(filename) do
          open_sidebar_file_socket(socket, filename, :file_view)
        else
          socket
        end

      _ ->
        socket
    end
  end

  defp maybe_open_auto_file(socket, _thread), do: socket

  defp maybe_scroll_to_pending_target(socket, %Thread{} = thread) do
    case socket.assigns[:pending_scroll_target] do
      %{thread_id: thread_id, element_id: element_id} ->
        socket = assign(socket, :pending_scroll_target, nil)

        if thread_id == thread.id and is_binary(element_id) do
          push_event(socket, "scroll_to_message", %{id: element_id})
        else
          socket
        end

      _ ->
        socket
    end
  end

  defp maybe_scroll_to_pending_target(socket, _thread), do: socket

  defp reset_chat_draft(socket) do
    socket.assigns.uploads.chat_attachments.entries
    |> Enum.reject(& &1.cancelled?)
    |> Enum.reduce(socket, fn entry, acc -> cancel_upload(acc, :chat_attachments, entry.ref) end)
    |> assign(composer_body: "", staged_attachments: [])
  end

  defp clear_composer(socket) do
    socket
    |> assign(:composer_body, "")
    |> push_event("composer:clear", %{thread_id: socket.assigns.active_thread.id})
  end

  defp send_chat_message(socket, thread, body, params) do
    workspace = socket.assigns.active_workspace

    entities =
      case Jason.decode(params["entities"] || "[]") do
        {:ok, list} when is_list(list) -> Enum.filter(list, &is_map/1)
        _ -> []
      end

    directives =
      Toolbox.parse_composer_directives(body, %{"entities" => entities}, workspace,
        preferred_models: socket.assigns.preferred_models,
        model_catalog: socket.assigns.model_catalog
      )

    uploads =
      consume_uploaded_entries(socket, :chat_attachments, fn %{path: path}, entry ->
        with {:ok, bytes} <- File.read(path),
             {:ok, attachment} <-
               ChatAttachments.store_bytes(workspace, thread, entry.client_name, bytes,
                 content_type: entry.client_type
               ) do
          {:ok, attachment}
        else
          _ -> {:postpone, {:failed, entry.client_name}}
        end
      end)

    {failed, saved} = Enum.split_with(uploads, &match?({:failed, _}, &1))
    staged = socket.assigns.staged_attachments ++ saved
    socket = assign(socket, :staged_attachments, staged)

    with [] <- failed,
         {:ok, message} <- save_composer_message(socket, thread, body, entities, directives) do
      {:ok, attached} = ChatAttachments.attach_to_message(Enum.map(staged, & &1.id), message)
      Enum.each(attached, &VisionAnalyzer.analyze_async/1)

      design_chips = socket.assigns.design_chips

      {:noreply,
       socket
       |> clear_composer()
       |> assign(:design_chips, [])
       |> assign(:staged_attachments, [])
       |> route_composer_turn(thread, message, body, directives, design_chips)
       |> load_thread_details(thread.id)}
    else
      [{:failed, name} | _] ->
        {:noreply, put_flash(socket, :error, "Could not attach #{name}. Remove it or try again.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not send your message.")}
    end
  end

  defp save_composer_message(socket, thread, body, entities \\ [], directives \\ nil) do
    metadata =
      %{}
      |> then(fn m -> if entities != [], do: Map.put(m, "entities", entities), else: m end)
      |> then(fn m ->
        if is_map(directives) do
          refs =
            %{
              "models" => Enum.map(directives.model_mentions, & &1.resolved_key),
              "repos" => Enum.map(directives.repo_mentions, & &1.alias),
              "threads" => Enum.map(directives.thread_mentions, & &1.slug),
              "skills" => Enum.map(directives.skill_directives, & &1.id)
            }

          if Enum.any?(Map.values(refs), &(&1 != [])),
            do: Map.put(m, "references", refs),
            else: m
        else
          m
        end
      end)

    Threads.create_message(thread, %{
      role: "user",
      author: current_user_author(socket),
      author_profile_id: socket.assigns.profile_id,
      kind: "chat",
      body: body,
      metadata: metadata
    })
  end

  defp spec_plan_goal(socket, thread) do
    case non_blank(socket.assigns.composer_body) do
      nil ->
        messages =
          for {:message, message} <-
                Helpers.channel_feed(socket.assigns.messages, socket.assigns.runs),
              do: message

        {:ok, latest_user_prompt(messages) || thread.title}

      goal ->
        with {:ok, _} <- save_composer_message(socket, thread, goal), do: {:ok, goal}
    end
  end

  defp proposal_attrs(_, %{"kind" => "create_epic"} = meta) do
    %{"title" => meta["title"], "goal" => meta["summary"] || ""}
  end

  defp proposal_attrs(workspace, meta) do
    %{
      "title" => meta["title"],
      "thread_type" => if(meta["kind"] == "create_design", do: "design", else: "spec"),
      "repo_path" => resolve_proposal_repo_path(workspace, meta["repo_alias"])
    }
  end

  defp create_destination(socket, workspace, attrs, create) do
    case socket.assigns.customizing_proposal do
      nil -> create.(workspace, attrs)
      id -> Proposal.accept(socket.assigns.active_thread, id, workspace, attrs)
    end
  end

  defp resolve_proposal_repo_path(workspace, alias_name) when is_binary(alias_name) do
    Map.get(workspace.repo_bindings || %{}, alias_name) ||
      Enum.find(workspace.repo_paths, fn p -> Path.basename(p) == alias_name end) ||
      List.first(workspace.repo_paths)
  end

  defp resolve_proposal_repo_path(workspace, _), do: List.first(workspace.repo_paths)

  defp current_chat(thread, id) do
    with id when is_integer(id) <- parse_int(id),
         %Message{deleted_at: nil} = msg <-
           FactoryHarnessUi.Repo.get_by(Message,
             id: id,
             thread_id: thread.id,
             role: "user",
             kind: "chat"
           ) do
      msg
    else
      _ -> nil
    end
  end

  defp route_composer_turn(socket, thread, message, body, directives, design_chips) do
    workspace = socket.assigns.active_workspace
    opts = Keyword.put(credentials_opts(), :workspace, workspace)

    decision =
      DecisionRouter.route(
        thread,
        body,
        directives,
        Keyword.put(opts, :defer_classification, true)
      )

    case decision do
      :classify when design_chips != [] ->
        dispatch_planner_message(socket, thread, DesignStudio.prompt(body, design_chips))

      :classify ->
        socket
        |> assign(:chat_thinking, %{thread_id: thread.id, label: "Routing message…"})
        |> start_async({:route_chat, thread.id, message.id}, fn ->
          if workspace_writable?(thread) and
               match?(%Message{body: ^body}, current_chat(thread, message.id)) do
            {body, DecisionRouter.route(thread, body, directives, opts)}
          end
        end)

      _ ->
        apply_chat_decision(socket, thread, message, decision, design_chips)
    end
  end

  defp apply_chat_decision(socket, thread, msg, {action, _}, chips)
       when action in [:plan, :invoke_skill] do
    dispatch_planner_message(socket, thread, DesignStudio.prompt(msg.body, chips))
  end

  defp apply_chat_decision(socket, thread, msg, {:implement, data}, chips) do
    dispatch_implementation_message(socket, thread, DesignStudio.prompt(msg.body, chips), data)
  end

  defp apply_chat_decision(socket, thread, msg, {:summon_models, data}, _) do
    start_multi_model_fanout(
      socket,
      thread,
      msg,
      data.models,
      data.directives,
      reply_to_message_id: msg.id,
      scope_parent_id: msg.id,
      sender_name: msg.author
    )
  end

  defp apply_chat_decision(socket, thread, msg, {:summon_model, data}, _) do
    start_reply(socket, thread, msg, data.directives,
      model: data.model,
      summoned_alias: data.alias,
      harness: Map.get(data, :harness, "http"),
      sender_name: msg.author,
      trigger_message_id: msg.id
    )
  end

  defp apply_chat_decision(socket, thread, msg, {:reply, data}, _) do
    opts =
      case Map.get(data, :routing_gates) do
        %{} = gates -> [routing_gates: gates]
        _ -> []
      end

    start_reply(socket, thread, msg, data.directives, opts)
  end

  defp apply_chat_decision(socket, _thread, msg, {:stay_quiet, data}, _) do
    reason = if is_binary(data.reason), do: data.reason, else: "Team discussion"

    metadata =
      Map.merge(msg.metadata || %{}, %{
        "router_disposition" => "stay_quiet",
        "router_reason" => reason
      })

    case Threads.update_message(msg, %{metadata: metadata}) do
      {:ok, _} -> socket
      _ -> read_only_notice(socket)
    end
  end

  defp apply_chat_decision(socket, thread, _, {:propose_action, proposal}, _) do
    scope =
      proposal
      |> Map.take([:surface_ids, :scope_digest, :destination])
      |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)

    case Threads.create_message(thread, %{
           role: "system",
           author: "Decision Router",
           kind: "action_proposal",
           body: proposal.title,
           metadata:
             Map.merge(scope, %{
               "kind" => proposal.kind,
               "title" => proposal.title,
               "repo_alias" => proposal.repo_alias,
               "summary" => proposal.summary,
               "proposal_status" => "pending"
             })
         }) do
      {:ok, _} -> socket
      _ -> put_flash(socket, :error, "Could not save the proposal.")
    end
  end

  defp apply_chat_decision(socket, _, _, {:error, reason}, _) do
    put_flash(socket, :error, format_runtime_error(reason))
  end

  defp maybe_dispatch_side_thread_mentions(socket, thread, reply, parent_id, author) do
    ws = socket.assigns.active_workspace || Workspaces.get_workspace!(thread.workspace_id)
    directives = Toolbox.parse_composer_directives(reply.body, %{}, ws)

    case Enum.take(directives.model_mentions, 4) do
      [] ->
        socket

      models ->
        start_multi_model_fanout(
          socket,
          thread,
          reply,
          models,
          directives,
          reply_to_message_id: parent_id,
          scope_parent_id: parent_id,
          sender_name: author
        )
    end
  end

  defp start_multi_model_fanout(socket, thread, trigger_msg, models, directives, extra_opts) do
    base_opts =
      credentials_opts() |> Keyword.merge(extra_opts) |> Keyword.put(:directives, directives)

    aliases = Enum.map(models, &"@#{&1.alias}")
    label = "Asking #{Enum.join(aliases, ", ")}…"
    parent_id = Keyword.get(extra_opts, :reply_to_message_id)

    pending_keys =
      Enum.map(models, fn m -> {thread.id, trigger_msg.id, m.resolved_key} end)

    pending_map =
      Enum.reduce(models, socket.assigns.pending_model_fanout || %{}, fn m, acc ->
        Map.put(acc, {thread.id, trigger_msg.id, m.resolved_key}, %{
          alias: m.alias,
          parent_id: parent_id,
          thread_id: thread.id
        })
      end)

    socket =
      socket
      |> assign(:pending_model_fanout, pending_map)
      |> assign(:chat_thinking, %{thread_id: thread.id, label: label})

    Enum.reduce(Enum.zip(models, pending_keys), socket, fn {m, async_key}, sock ->
      model_opts =
        base_opts
        |> Keyword.put(:model, m.resolved_key)
        |> Keyword.put(:summoned_alias, m.alias)
        |> Keyword.put(:harness, Map.get(m, :harness, "http"))
        |> Keyword.put(:trigger_message_id, trigger_msg.id)

      start_async(sock, {:chat_reply_fanout, async_key}, fn ->
        with true <- workspace_writable?(thread),
             %Message{body: body} when body == trigger_msg.body <-
               current_chat(thread, trigger_msg.id) do
          dispatch_single_model_reply(thread, body, model_opts)
        else
          _ -> {:error, :unavailable}
        end
      end)
    end)
  end

  defp start_reply(socket, thread, msg, directives, opts) do
    opts =
      credentials_opts()
      |> Keyword.merge(opts)
      |> Keyword.put(:directives, directives)
      |> Keyword.put_new(:sender_name, msg.author)
      |> Keyword.put_new(:trigger_message_id, msg.id)

    label =
      case opts[:summoned_alias] do
        alias_name when is_binary(alias_name) and alias_name != "" ->
          "Asking @#{alias_name}…"

        _ ->
          "Thinking…"
      end

    socket
    |> assign(:chat_thinking, %{thread_id: thread.id, label: label})
    |> start_async({:chat_reply, thread.id, msg.id}, fn ->
      with true <- workspace_writable?(thread),
           %Message{body: body} when body == msg.body <- current_chat(thread, msg.id) do
        dispatch_single_model_reply(thread, body, opts)
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp dispatch_single_model_reply(thread, body, opts) do
    harness = Keyword.get(opts, :harness, "http")
    model = Keyword.get(opts, :model)

    if harness in ["claude", "codex", "agy", "pi"] and is_binary(model) do
      FactoryHarnessUi.Runtime.CliChatRunner.run_turn(thread, model, body, opts)
    else
      ConversationRunner.run_turn(thread, body, opts)
    end
  end

  defp composer_catalog_json(
         workspace,
         active_thread,
         preferred_models,
         model_catalog,
         shared_presence,
         cloud_account,
         threads,
         archived_threads,
         custom_emojis
       ) do
    Jason.encode!(
      Toolbox.autocomplete_catalog(workspace,
        thread_type: active_thread && Helpers.thread_type(active_thread),
        preferred_models: preferred_models,
        model_catalog: model_catalog,
        people: composer_people(workspace, shared_presence, cloud_account),
        threads: threads ++ archived_threads,
        custom_emojis: custom_emojis
      )
    )
  end

  defp valid_reaction_for_toggle?(message, emoji, custom_emojis, assigns) when is_binary(emoji) do
    if Emojis.valid_reaction_emoji?(emoji, custom_emojis) do
      true
    else
      # Allow untoggling an existing reaction token (e.g. if a custom emoji was later removed)
      if Emojis.valid_reaction_token?(emoji) do
        local_exists? = Map.has_key?((message.metadata || %{})["local_reactions"] || %{}, emoji)

        shared_exists? =
          assigns.shared_reactions
          |> Map.get(message.sync_id, [])
          |> Enum.any?(&(&1.emoji == emoji))

        local_exists? or shared_exists?
      else
        false
      end
    end
  end

  defp valid_reaction_for_toggle?(_, _, _, _), do: false

  defp custom_emoji_error_message(:invalid_shortcode),
    do:
      "Shortcode must start with a letter or number and use only lowercase letters, numbers, _ or -."

  defp custom_emoji_error_message(:empty_file), do: "Selected image file is empty."
  defp custom_emoji_error_message(:file_too_large), do: "Image exceeds the 512 KB size limit."

  defp custom_emoji_error_message(:unsupported_image_format),
    do: "Unsupported format. Upload a PNG, JPEG, GIF, or WebP raster image (SVG is not allowed)."

  defp custom_emoji_error_message(:content_type_mismatch),
    do: "File contents do not match the declared image type."

  defp custom_emoji_error_message(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _opts} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp custom_emoji_error_message(_), do: "Could not save custom emoji."

  defp proactive_actor_opts(socket) do
    user = get_in(socket.assigns.cloud_account || %{}, ["user"]) || %{}

    [
      actor_name: user["name"] || "You",
      actor_user_id: user["id"]
    ]
  end

  defp maybe_reload_proactive(%{assigns: %{active_thread: %Thread{id: tid}}} = socket) do
    socket
    |> assign(:proactive_config, FactoryHarnessUi.Proactive.get_or_default_config(tid))
    |> assign(:proactive_drafts, FactoryHarnessUi.Proactive.list_pending_drafts(tid))
    |> assign(:proactive_runs, FactoryHarnessUi.Proactive.list_recent_runs(tid))
  end

  defp maybe_reload_proactive(socket), do: socket

  defp clear_chat_thinking(%{assigns: %{chat_thinking: %{thread_id: tid}}} = socket, tid),
    do: assign(socket, :chat_thinking, nil)

  defp clear_chat_thinking(socket, _tid), do: socket

  defp runner_images_orgs(%{"orgs" => orgs}) when is_list(orgs),
    do: Enum.filter(orgs, &(&1["runner_images_enabled"] == true and is_binary(&1["id"])))

  defp runner_images_orgs(_), do: []

  defp dispatch_planner_message(socket, thread, body) do
    mode =
      case Helpers.thread_type(thread) do
        "research" -> :research
        "design" -> :design
        _ -> if SpecFiles.spec_ready?(thread), do: :revise, else: :full
      end

    case runtime_mod().run_planner(thread, body, mode: mode) do
      {:ok, _pid} ->
        socket

      {:error, reason} ->
        put_flash(socket, :error, planner_start_error(reason))
    end
  end

  defp dispatch_implementation_message(socket, thread, body, _data) do
    opts =
      credentials_opts()
      |> Keyword.merge(local_env_opts())
      |> Keyword.put(:workspace, Workspaces.get_workspace(thread.workspace_id))

    case runtime_mod().run_implementation(thread, body, opts) do
      {:ok, _pid} ->
        socket

      {:error, :already_running} ->
        put_flash(socket, :error, "An agent turn is already running on this thread.")

      {:error, reason} ->
        put_flash(socket, :error, "Builder could not start: #{format_runtime_error(reason)}")
    end
  end

  defp latest_run_id(socket), do: socket.assigns.latest_run && socket.assigns.latest_run.id

  defp send_run_decision(socket, _thread, run, command, true),
    do: RunMirror.command(socket.assigns.active_workspace, run, command)

  defp send_run_decision(_socket, thread, _run, command, _),
    do: runtime_mod().send_command(thread.id, command)

  defp shared_run_options(socket, thread, opts) do
    if match?(%{sync_mode: "linked"}, socket.assigns.active_workspace),
      do: Keyword.put(opts, :allow_team_control, socket.assigns.shared_run_control == thread.id),
      else: opts
  end

  defp consume_team_control(socket, thread) do
    if socket.assigns.shared_run_control == thread.id,
      do: assign(socket, :shared_run_control, nil),
      else: socket
  end

  defp start_proposed_verification(%{assigns: assigns} = socket, params) do
    run = assigns.latest_run
    plan = run && assigns.verifications_by_run_id[run.id]

    cond do
      not match?(%{status: "finished"}, run) or assigns.run_active? or
        assigns.planner_active? or assigns.verification_active? ->
        {:error, put_flash(socket, :error, "Wait for a finished run and idle verification.")}

      parse_int(params["run_id"]) != run.id or
          parse_int(params["verification_id"]) != (plan && plan.id) ->
        {:error,
         put_flash(socket, :error, "The run or verification plan changed. Review it and retry.")}

      plan && plan.status in ["planning", "running"] ->
        {:error, put_flash(socket, :error, "Verification is already in progress.")}

      true ->
        {action, target, notice} =
          if plan do
            {:run_verification, plan, "Started local verification"}
          else
            {:plan_verification, run, "Started verification planning"}
          end

        case call_runtime(action, [assigns.active_thread, target]) do
          {:ok, _} -> {action, put_flash(socket, :info, notice)}
          {:error, reason} -> {:error, put_flash(socket, :error, format_runtime_error(reason))}
        end
    end
  end

  defp do_start_run(socket, opts) do
    {_outcome, socket} = start_run_result(socket, opts)
    {:noreply, socket}
  end

  defp start_run_result(socket, opts) do
    thread = socket.assigns.active_thread

    cond do
      is_nil(thread) ->
        {:error, put_flash(socket, :error, "Select a thread first.")}

      not Helpers.spec_thread?(thread) ->
        {:error, put_flash(socket, :error, format_runtime_error(:not_a_spec_thread))}

      planner_active?(thread) ->
        {:error,
         put_flash(
           socket,
           :error,
           "Wait for spec planning to finish (or stop it) before running Factory Harness."
         )}

      not SpecFiles.spec_ready?(thread) ->
        {:error,
         put_flash(
           socket,
           :error,
           "A description isn't a runnable spec yet. Use Write spec or Fast spec (or edit spec.md) first."
         )}

      true ->
        case runtime_mod().start_run(thread, shared_run_options(socket, thread, opts)) do
          {:ok, _run} ->
            socket =
              socket
              |> consume_team_control(thread)
              |> assign(:follow_up_form_open, false)
              |> assign(:follow_up_prompt, "")
              |> load_thread_details(thread.id)
              |> assign(:composer_mode, :plan)
              |> put_flash(:info, "Factory Harness run started")

            {:start_run, maybe_open_run_thread_url(socket, thread, latest_run_id(socket))}

          {:error, :stale_result} ->
            {:noreply, socket} = stale_drawer_action(socket)
            {:error, socket}

          {:error, reason} ->
            {:error,
             put_flash(socket, :error, "Could not start run: #{format_runtime_error(reason)}")}
        end
    end
  end

  defp planner_start_error(:already_running),
    do: "The Planner is already working on this thread."

  defp planner_start_error(reason), do: "Planner could not start: #{format_runtime_error(reason)}"

  defp drawer_result(params), do: {parse_int(params["run_id"]), parse_int(params["result_id"])}

  defp current_drawer_action?(%{assigns: assigns}, params, action) do
    with %{sidebar_mode: :run_thread, active_thread: %{} = thread, sidebar_run_id: id} <- assigns,
         %{id: ^id} = run <- current_action_run(thread, params) do
      not Helpers.resumable_run?(run, false, false) and
        case action do
          :retry -> run.status in ["error", "cancelled"]
          :follow_up -> run.status in ["finished", "blocked", "waiting_decision"]
        end
    else
      _ -> false
    end
  end

  defp stale_drawer_action(socket) do
    {:noreply,
     socket
     |> assign(follow_up_form_open: false, follow_up_prompt: "")
     |> put_flash(
       :error,
       "The run changed. Review the latest result before starting another run."
     )}
  end

  # Each resume reuses the run ID but appends a new result. Validate the
  # submitted snapshot even if the socket has not processed PubSub yet.
  defp current_action_run(thread, params) do
    unless runtime_mod().run_active?(thread.id) do
      Threads.current_run_for_result(thread.id, drawer_result(params))
    end
  end

  defp handle_thread_pubsub_update(socket, thread_id) do
    socket = refresh_workspace_threads(socket)

    socket =
      if socket.assigns.active_workspace && socket.assigns.view_mode in [:epics, :epic] do
        refresh_epics_state(socket, socket.assigns.active_workspace.id)
      else
        socket
      end

    active_viewing? =
      socket.assigns.view_mode == :thread and
        not is_nil(socket.assigns.active_thread) and
        socket.assigns.active_thread.id == thread_id

    if active_viewing? do
      socket
      |> load_thread_details(thread_id)
      |> refresh_unread_and_global_counts(socket.assigns.active_workspace.id)
    else
      refresh_background_activity(socket, thread_id)
    end
  end

  defp refresh_background_activity(socket, thread_id) do
    socket = update(socket, :unread_thread_ids, &MapSet.put(&1, thread_id))

    case socket.assigns do
      %{view_mode: :activity} -> refresh_global_activity(socket)
      %{active_workspace: nil} -> socket
      %{active_workspace: workspace} -> refresh_unread_and_global_counts(socket, workspace.id)
    end
  end

  defp clear_displayed_alert(socket, %Thread{alert_revision: revision} = thread, revision) do
    case Threads.clear_thread_alert(thread, exclude: self()) do
      {:ok, _} -> apply_cleared_alerts(socket, [thread.id])
      {:error, :stale_alert} -> socket
    end
  end

  defp clear_displayed_alert(socket, _, _), do: socket

  defp apply_cleared_alerts(socket, ids) do
    id_set = MapSet.new(ids)

    socket =
      socket
      |> update(:unread_thread_ids, &MapSet.difference(&1, id_set))
      |> refresh_workspace_threads()

    socket =
      if socket.assigns.active_workspace && socket.assigns.epic_rollups != [] do
        refresh_epics_state(socket, socket.assigns.active_workspace.id)
      else
        socket
      end

    socket =
      if socket.assigns.view_mode == :thread and
           not is_nil(socket.assigns.active_thread) and
           MapSet.member?(id_set, socket.assigns.active_thread.id) do
        load_thread_details(socket, socket.assigns.active_thread.id)
      else
        socket
      end

    case socket.assigns do
      %{view_mode: :activity} -> refresh_global_activity(socket)
      %{active_workspace: nil} -> socket
      %{active_workspace: workspace} -> refresh_unread_and_global_counts(socket, workspace.id)
    end
  end

  # Include live events even when they fall in the same second as last_read_at.
  defp unread_workspaces(all_active, unread_ids) do
    Enum.reduce(all_active, Threads.unread_workspace_ids(), fn thread, ids ->
      if MapSet.member?(unread_ids, thread.id),
        do: MapSet.put(ids, thread.workspace_id),
        else: ids
    end)
  end

  defp refresh_unread_and_global_counts(socket, workspace_id) do
    db_unread = Threads.unread_thread_ids_for_workspace(workspace_id)
    merged_unread = MapSet.union(socket.assigns.unread_thread_ids, db_unread)
    all_active = Threads.list_all_active_threads()
    unread_ws = unread_workspaces(all_active, merged_unread)
    global_needs = Enum.count(all_active, &Helpers.needs_attention?/1)

    socket
    |> assign(:unread_thread_ids, merged_unread)
    |> assign(:unread_workspace_ids, unread_ws)
    |> assign(:global_needs_count, global_needs)
  end

  defp selected_activity_thread(socket, id) when is_integer(id) do
    if socket.assigns.view_mode == :activity and socket.assigns.activity_selected_id == id do
      Enum.find(Threads.list_all_active_threads(), &(&1.id == id))
    end
  end

  defp selected_activity_thread(_, _), do: nil

  defp mark_activity_read(socket, ids) do
    Enum.each(ids, &Threads.mark_thread_read/1)

    socket
    |> update(:unread_thread_ids, &MapSet.difference(&1, MapSet.new(ids)))
    |> refresh_global_activity()
  end

  # Pin even the initial selection so a live reorder cannot redirect a draft.
  defp select_visible_activity(socket) do
    assigns = socket.assigns

    visible =
      Enum.filter(assigns.global_activity_items, fn t ->
        workspace? =
          is_nil(assigns.activity_workspace_id) or t.workspace_id == assigns.activity_workspace_id

        matches? =
          case assigns.activity_filter do
            "needs" -> Helpers.needs_attention?(t)
            "running" -> Helpers.working_thread?(t, assigns.live_working_ids)
            "unread" -> MapSet.member?(assigns.unread_thread_ids, t.id)
            _ -> true
          end

        workspace? and matches?
      end)

    selected = Enum.find(visible, &(&1.id == assigns.activity_selected_id)) || List.first(visible)
    assign(socket, activity_visible_items: visible, activity_selected_id: selected && selected.id)
  end

  defp refresh_global_activity(socket) do
    workspaces = Workspaces.list_workspaces()
    all_active = Threads.list_all_active_threads(workspaces)
    live_working = compute_live_working_ids(all_active)

    unread_ws =
      unread_workspaces(all_active, socket.assigns.unread_thread_ids)
      |> MapSet.intersection(MapSet.new(workspaces, & &1.id))

    db_unread_all =
      unread_ws
      |> Enum.reduce(socket.assigns.unread_thread_ids, fn ws_id, acc ->
        MapSet.union(acc, Threads.unread_thread_ids_for_workspace(ws_id))
      end)

    items =
      all_active
      |> Enum.filter(fn t ->
        Helpers.needs_attention?(t) or Helpers.working_thread?(t, live_working) or
          MapSet.member?(db_unread_all, t.id)
      end)
      |> Enum.sort_by(fn t ->
        cond do
          Helpers.needs_attention?(t) -> 0
          Helpers.working_thread?(t, live_working) -> 1
          true -> 2
        end
      end)

    global_needs = Enum.count(all_active, &Helpers.needs_attention?/1)
    previews = load_activity_previews(items, socket.assigns.profile_id)

    socket
    |> assign(:workspaces, workspaces)
    |> assign(:global_activity_items, items)
    |> assign(:global_needs_count, global_needs)
    |> assign(:activity_previews, previews)
    |> assign(:unread_thread_ids, db_unread_all)
    |> assign(:unread_workspace_ids, unread_ws)
    |> assign(:live_working_ids, live_working)
    |> select_visible_activity()
  end

  defp load_activity_previews([], _viewer_id), do: %{}

  defp load_activity_previews(items, viewer_id) do
    import Ecto.Query
    ids = Enum.map(items, & &1.id)

    FactoryHarnessUi.Repo.all(
      from m in Message,
        where: m.thread_id in ^ids and is_nil(m.deleted_at),
        order_by: [desc: m.inserted_at, desc: m.id],
        select: map(m, [:thread_id, :author, :author_profile_id, :role, :body])
    )
    |> Enum.reduce(%{}, fn row, acc ->
      if Map.has_key?(acc, row.thread_id) do
        acc
      else
        body = String.trim(row.body || "")

        if body == "" do
          acc
        else
          Map.put(acc, row.thread_id, %{
            actor:
              Helpers.display_author(row, viewer_id) || String.capitalize(row.role || "Agent"),
            body: String.slice(body, 0, 800)
          })
        end
      end
    end)
  end

  defp open_workspace_diff(socket, checkout, file) do
    socket =
      socket
      |> enter_diff_drawer()
      |> assign(diff_run_id: nil, selected_diff_path: file.path)
      |> clear_run_param()

    case WorkspaceFiles.diff(checkout, file.change) do
      {:ok, raw} ->
        assign(socket, diff_data: %{raw: raw, files: [file]}, diff_error: nil)

      {:error, _} ->
        assign(socket,
          diff_data: nil,
          diff_error: "Change unavailable. Refresh Git Changes and try again."
        )
    end
  end

  defp refresh_sidebar_git_changes(socket) do
    changes =
      compute_sidebar_git_changes(
        socket.assigns.active_workspace,
        socket.assigns.latest_run,
        socket.assigns.checkout_info
      )

    assign(socket, :sidebar_git_changes, changes)
  end

  defp compute_sidebar_git_changes(workspace, latest_run, checkout_info) do
    empty = %{files: [], count: 0, branch: nil, total_add: 0, total_del: 0, source: nil}

    run_result =
      if latest_run && is_binary(latest_run.checkout_dir) && File.dir?(latest_run.checkout_dir) do
        mod = runtime_mod()

        summary =
          cond do
            function_exported?(mod, :draft_summary, 1) -> mod.draft_summary(latest_run)
            function_exported?(mod, :diff_summary, 1) -> mod.diff_summary(latest_run)
            true -> :error
          end

        case summary do
          {:ok, %{files: files}} when is_list(files) ->
            normalized =
              Enum.map(files, fn f ->
                add = Map.get(f, :additions) || 0
                del = Map.get(f, :deletions) || 0

                status = if f[:untracked], do: "A", else: Map.get(f, :status, "M")

                %{path: f.path, status: status, additions: add, deletions: del}
              end)

            total_add = Enum.reduce(normalized, 0, &(&1.additions + &2))
            total_del = Enum.reduce(normalized, 0, &(&1.deletions + &2))
            branch = (checkout_info && checkout_info[:branch]) || nil

            %{
              source: :run,
              run_id: latest_run.id,
              branch: branch,
              files: normalized,
              count: length(normalized),
              total_add: total_add,
              total_del: total_del
            }

          _ ->
            nil
        end
      else
        nil
      end

    case run_result do
      %{} = result ->
        result

      nil ->
        compute_workspace_repo_git_changes(workspace) || empty
    end
  rescue
    _ -> %{files: [], count: 0, branch: nil, total_add: 0, total_del: 0, source: nil}
  end

  defp compute_workspace_repo_git_changes(nil), do: nil

  defp compute_workspace_repo_git_changes(workspace) do
    case WorkspaceFiles.workspace_checkouts(workspace.id) do
      [checkout | _] ->
        branch =
          case WorkspaceFiles.Git.branch(checkout.root) do
            {:ok, b} -> b
            _ -> checkout.repo
          end

        case WorkspaceFiles.change_summary(checkout) do
          {:ok, files} ->
            %{
              source: :workspace,
              checkout: checkout,
              branch: branch,
              files: files,
              count: length(Enum.uniq_by(files, & &1.path)),
              total_add: Enum.reduce(files, 0, &(&1.additions + &2)),
              total_del: Enum.reduce(files, 0, &(&1.deletions + &2))
            }

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  defp refresh_workspace_threads(socket) do
    case socket.assigns.active_workspace do
      nil ->
        socket

      ws ->
        threads = Threads.list_threads(ws.id)
        archived_threads = Threads.list_threads(ws.id, archived: :archived)

        socket
        |> assign(:threads, threads)
        |> assign(:archived_threads, archived_threads)
        |> assign(:live_working_ids, compute_live_working_ids(threads))
    end
  end

  defp load_thread_details(socket, thread_id, opts \\ []) do
    thread = Threads.get_thread_with_details!(thread_id)
    latest_run = List.first(thread.runs)
    run_active? = runtime_mod().run_active?(thread.id)
    planner_active? = planner_active?(thread)
    verifications = Threads.list_verifications_for_thread(thread.id)
    verifications_by_id = Map.new(verifications, &{&1.id, &1})

    verifications_by_run_id =
      verifications
      |> Enum.reverse()
      |> Map.new(&{&1.run_id, &1})

    latest_verification = List.first(verifications)
    verification_active? = verification_active?(thread.id)
    checkout_info = fetch_checkout_info(latest_run, thread)
    allow_blocked_form? = socket.assigns.pr_form["allow_blocked"] == true

    # A refresh must not attach an open draft to a newer result on the same run.
    socket =
      if socket.assigns.follow_up_form_open and
           (run_active? or is_nil(latest_run) or latest_run.id != socket.assigns.sidebar_run_id or
              Helpers.latest_result_id(latest_run, thread.messages) !=
                Helpers.latest_result_id(latest_run, socket.assigns.messages)) do
        assign(socket, follow_up_form_open: false, follow_up_prompt: "")
      else
        socket
      end

    pr_form_still_valid? =
      socket.assigns.pr_form_open and
        not is_nil(latest_run) and
        latest_run.id == socket.assigns.pr_form["run_id"] and
        Helpers.latest_result_id(latest_run, thread.messages) ==
          socket.assigns.pr_form["result_id"] and
        (latest_run.status == "finished" or
           (latest_run.status == "blocked" and allow_blocked_form?))

    page_title =
      cond do
        socket.assigns.view_mode == :models ->
          "Models"

        socket.assigns.view_mode in [:files, :changes, :architecture, :search] ->
          String.capitalize(Atom.to_string(socket.assigns.view_mode))

        true ->
          "##{thread.slug}"
      end

    source_thread = Threads.get_source_thread(thread)
    spawned_threads = Threads.list_spawned_threads(thread.id)
    lineage_chain = Epics.thread_lineage_chain(thread)

    design_package =
      if Helpers.design_thread?(thread) do
        DesignArtifacts.inspect_package(thread.design_package_path)
      else
        nil
      end

    if socket.assigns.view_mode == :thread do
      Threads.mark_thread_read(thread.id)
    end

    unread_ids =
      if socket.assigns.view_mode == :thread do
        MapSet.delete(socket.assigns.unread_thread_ids, thread.id)
      else
        socket.assigns.unread_thread_ids
      end

    socket =
      socket
      |> assign(:page_title, page_title)
      |> assign(:active_thread, thread)
      |> assign_thread_repo_state(thread, socket.assigns.active_workspace)
      |> assign(:unread_thread_ids, unread_ids)
      |> assign(:source_thread, source_thread)
      |> assign(:spawned_threads, spawned_threads)
      |> assign(:lineage_chain, lineage_chain)
      |> DesignStudio.load(thread, design_package)
      |> assign(:design_path_input, thread.design_package_path || "")
      |> assign(:messages, thread.messages)
      |> assign(:message_attachments, ChatAttachments.grouped_by_message(thread.id))
      |> assign(:staged_attachments, ChatAttachments.list_staged_for_thread(thread.id))
      |> assign(:thread_compaction, Compaction.get_for_thread(thread.id))
      |> assign(:proactive_config, FactoryHarnessUi.Proactive.get_or_default_config(thread.id))
      |> assign(:proactive_drafts, FactoryHarnessUi.Proactive.list_pending_drafts(thread.id))
      |> assign(:proactive_runs, FactoryHarnessUi.Proactive.list_recent_runs(thread.id))
      |> assign(:runs, thread.runs)
      |> assign(:latest_run, latest_run)
      |> assign(:verifications, verifications)
      |> assign(:verifications_by_id, verifications_by_id)
      |> assign(:verifications_by_run_id, verifications_by_run_id)
      |> assign(:latest_verification, latest_verification)
      |> assign(:verification_active?, verification_active?)
      |> assign(:checkout_info, checkout_info)
      |> assign(:pr_form_open, pr_form_still_valid?)
      |> assign(:run_active?, run_active?)
      |> assign(
        :queued_follow_ups,
        load_queued_follow_ups(
          thread.id,
          socket.assigns.sidebar_run_id || (latest_run && latest_run.id),
          run_active?,
          socket.assigns.queued_follow_ups
        )
      )
      |> assign(:planner_active?, planner_active?)
      |> assign(:now, DateTime.utc_now())
      |> refresh_spec_files(thread)
      |> refresh_verification_drawer_buffer()
      |> refresh_sidebar_git_changes()
      |> refresh_profile_images()

    if Keyword.get(opts, :reset_composer_mode?, false) or run_active? do
      assign(socket, :composer_mode, :plan)
    else
      socket
    end
  end

  defp refresh_spec_files(socket, thread) do
    spec_files = DocBridge.list_files(socket.assigns.active_workspace, thread)
    spec_ready? = SpecFiles.spec_ready?(thread)

    spec_content =
      case SpecFiles.read_file(thread, "spec.md") do
        {:ok, content} -> content
        {:error, _} -> nil
      end

    socket =
      socket
      |> assign(:spec_files, spec_files)
      |> assign(:spec_content, spec_content)
      |> assign(:spec_ready?, spec_ready?)

    # Refresh the Document buffer only when it is clean and not a new unsaved spec.
    if socket.assigns.sidebar_mode == :file_view and is_binary(socket.assigns.sidebar_file) and
         not socket.assigns.editor_new? and
         socket.assigns.editor_content == socket.assigns.editor_saved_content do
      case SpecFiles.read_file(thread, socket.assigns.sidebar_file) do
        {:ok, fresh} ->
          if fresh == socket.assigns.editor_saved_content and
               fresh == socket.assigns.editor_content do
            socket
          else
            socket
            |> assign(:editor_new?, false)
            |> assign(:editor_saved_content, fresh)
            |> assign(:editor_content, fresh)
            |> assign(:editor_conflict, nil)
            |> bump_editor_revision()
          end

        {:error, _} ->
          socket
      end
    else
      socket
    end
  end

  defp open_sidebar_file_socket(socket, filename, mode, allow_new? \\ false) do
    thread = socket.assigns.active_thread

    cond do
      mode == :file_edit and not workspace_writable?(thread) ->
        read_only_notice(socket)

      socket.assigns.sidebar_file == filename and file_has_changes?(socket.assigns) ->
        socket
        |> assign(:sidebar_mode, mode)
        |> assign(:file_return_mode, mode)
        |> assign(:show_compact_models, false)
        |> clear_run_param()

      true ->
        # A remote note has no local Markdown yet. The document channel
        # loads its checkpoint before the editor seeds from disk.
        result =
          case SpecFiles.read_file(thread, filename) do
            {:error, :enoent} = error ->
              if Enum.any?(
                   socket.assigns.spec_files,
                   &(&1.name == filename and Map.get(&1, :remote, false))
                 ), do: {:ok, ""}, else: error

            other ->
              other
          end

        case result do
          {:ok, content} ->
            socket
            |> assign(:editor_new?, false)
            |> assign(:sidebar_mode, mode)
            |> assign(:file_return_mode, mode)
            |> assign(:sidebar_file, filename)
            |> assign(:editor_saved_content, content)
            |> assign(:editor_content, content)
            |> assign(:editor_conflict, nil)
            |> assign(:pending_discard, nil)
            |> assign(:show_compact_models, false)
            |> bump_editor_revision()
            |> clear_run_param()

          {:error, :enoent} when allow_new? ->
            socket
            |> assign(:editor_new?, true)
            |> assign(:sidebar_mode, mode)
            |> assign(:file_return_mode, mode)
            |> assign(:sidebar_file, filename)
            |> assign(:editor_saved_content, "")
            |> assign(:editor_content, "")
            |> assign(:editor_conflict, nil)
            |> assign(:pending_discard, nil)
            |> assign(:show_compact_models, false)
            |> bump_editor_revision()
            |> clear_run_param()

          {:error, :enoent} ->
            if socket.assigns.sidebar_file == filename and socket.assigns.editor_new? do
              socket
              |> assign(:sidebar_mode, mode)
              |> assign(:file_return_mode, mode)
              |> assign(:show_compact_models, false)
              |> clear_run_param()
            else
              put_flash(socket, :error, "Could not open #{filename}: :enoent")
            end

          {:error, reason} ->
            put_flash(socket, :error, "Could not open #{filename}: #{inspect(reason)}")
        end
    end
  end

  defp workspace_writable?(%Thread{workspace_id: workspace_id}),
    do: DocBridge.writable?(Workspaces.get_workspace(workspace_id))

  defp workspace_writable?(_), do: false

  defp read_only_notice(socket),
    do: put_flash(socket, :error, "Sign in with a workspace editor account to make changes.")

  defp open_knowledge_file(socket, filename) do
    thread = socket.assigns.active_thread
    workspace = socket.assigns.active_workspace

    cond do
      not workspace_writable?(thread) ->
        read_only_notice(socket)

      Enum.any?(DocBridge.list_files(workspace, thread), &(&1.name == filename)) ->
        socket |> refresh_spec_files(thread) |> open_sidebar_file_socket(filename, :file_view)

      true ->
        case ThreadKnowledge.ensure_file(thread, filename) do
          {:ok, status, _content} ->
            linked? = workspace.sync_mode == "linked"
            mode = if linked?, do: :file_view, else: :file_edit

            socket =
              socket |> refresh_spec_files(thread) |> open_sidebar_file_socket(filename, mode)

            if linked? and status == :created,
              do: assign(socket, :new_shared_note_revision, socket.assigns.editor_revision),
              else: socket

          {:error, _reason} ->
            put_flash(socket, :error, "Could not create #{filename}.")
        end
    end
  end

  defp do_create_starter_spec(socket) do
    thread = socket.assigns.active_thread

    cond do
      is_nil(thread) ->
        socket

      not workspace_writable?(thread) ->
        read_only_notice(socket)

      planner_active?(thread) ->
        put_flash(socket, :error, "Stop planning before creating a spec manually.")

      socket.assigns.sidebar_file == "spec.md" and editor_dirty?(socket.assigns) ->
        socket
        |> assign(:sidebar_mode, :file_view)
        |> assign(:file_return_mode, :file_view)
        |> assign(:show_compact_models, false)

      true ->
        open_sidebar_file_socket(socket, "spec.md", :file_view, true)
    end
  end

  defp save_file_to_disk(socket, thread, filename) do
    buffer = socket.assigns.editor_content

    if filename == "spec.md" and planner_active?(thread) do
      {:noreply, put_flash(socket, :error, "Wait for planning to finish before saving spec.md.")}
    else
      case SpecFiles.read_file(thread, filename) do
        {:ok, disk} when disk == buffer ->
          {:noreply, mark_file_saved(socket, thread, filename)}

        {:ok, disk} ->
          cond do
            socket.assigns.editor_new? ->
              {:noreply, show_file_conflict(socket, :new)}

            disk == socket.assigns.editor_saved_content ->
              write_file_saved(socket, thread, filename, buffer, :replace)

            true ->
              {:noreply, show_file_conflict(socket, :opened)}
          end

        {:error, :enoent} ->
          mode = if socket.assigns.editor_new?, do: :create, else: :replace
          write_file_saved(socket, thread, filename, buffer, mode)

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Failed to save #{filename}: #{inspect(reason)}")}
      end
    end
  end

  defp write_file_saved(socket, thread, filename, buffer, mode) do
    case SpecFiles.write_file(thread, filename, buffer, mode) do
      {:ok, _path} ->
        Search.reindex_thread(thread.id)

        {:noreply,
         socket
         |> assign(:editor_content, buffer)
         |> mark_file_saved(thread, filename)}

      {:error, :eexist} when mode == :create ->
        {:noreply, show_file_conflict(socket, :new)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to save #{filename}: #{inspect(reason)}")}
    end
  end

  defp mark_file_saved(socket, thread, filename) do
    socket
    |> assign(:editor_saved_content, socket.assigns.editor_content)
    |> assign(:editor_new?, false)
    |> assign(:editor_conflict, nil)
    |> assign(:pending_discard, nil)
    |> refresh_spec_files(thread)
    |> put_flash(:info, "Saved #{filename}")
  end

  defp show_file_conflict(socket, kind) do
    socket
    |> assign(:editor_conflict, kind)
    |> assign(:pending_discard, nil)
  end

  defp perform_discard_file(socket) do
    thread = socket.assigns.active_thread
    filename = socket.assigns.sidebar_file

    cond do
      is_nil(thread) or not is_binary(filename) ->
        {:noreply, socket}

      true ->
        case SpecFiles.read_file(thread, filename) do
          {:ok, disk} ->
            {:noreply,
             socket
             |> assign(:editor_content, disk)
             |> assign(:editor_saved_content, disk)
             |> assign(:editor_new?, false)
             |> assign(:editor_conflict, nil)
             |> assign(:pending_discard, nil)
             |> bump_editor_revision()
             |> put_flash(:info, "Discarded unsaved edits")}

          {:error, :enoent} ->
            if socket.assigns.editor_new? do
              {:noreply,
               socket
               |> assign(:editor_content, "")
               |> assign(:editor_saved_content, "")
               |> assign(:editor_new?, true)
               |> assign(:editor_conflict, nil)
               |> assign(:pending_discard, nil)
               |> bump_editor_revision()
               |> put_flash(:info, "Discarded unsaved edits")}
            else
              saved = socket.assigns.editor_saved_content

              {:noreply,
               socket
               |> assign(:editor_content, saved)
               |> assign(:editor_saved_content, saved)
               |> assign(:editor_new?, false)
               |> assign(:editor_conflict, nil)
               |> assign(:pending_discard, nil)
               |> bump_editor_revision()
               |> put_flash(:info, "Discarded unsaved edits")}
            end

          {:error, reason} ->
            {:noreply,
             put_flash(socket, :error, "Could not discard #{filename}: #{inspect(reason)}")}
        end
    end
  end

  defp close_file_sidebar(socket) do
    socket
    |> assign(:sidebar_mode, nil)
    |> assign(:sidebar_file, nil)
    |> assign(:sidebar_verification_id, nil)
    |> assign(:sidebar_planner_message_id, nil)
    |> assign(:planner_stream_entries, [])
    |> assign(:verification_plan_error, nil)
    |> assign(:editor_new?, false)
    |> assign(:editor_content, "")
    |> assign(:editor_saved_content, "")
    |> assign(:editor_conflict, nil)
    |> assign(:pending_discard, nil)
    |> assign(:file_return_mode, nil)
    |> assign(:show_compact_models, false)
    |> bump_editor_revision()
    |> clear_run_param()
  end

  defp verification_active?(thread_id) do
    mod = runtime_mod()

    if function_exported?(mod, :verification_active?, 1) do
      mod.verification_active?(thread_id)
    else
      false
    end
  end

  defp call_runtime(fun, args) do
    mod = runtime_mod()

    if function_exported?(mod, fun, length(args)) do
      apply(mod, fun, args)
    else
      apply(FactoryHarnessUi.Runtime, fun, args)
    end
  end

  defp lookup_verification_from_params(socket, params) do
    id = parse_int(params["verification_id"])

    (id && Map.get(socket.assigns.verifications_by_id, id)) ||
      (id && Threads.get_verification(id)) ||
      socket.assigns.latest_verification
  end

  defp maybe_sync_verification_drawer(socket, verification) do
    if socket.assigns.sidebar_mode == :verification_plan and verification do
      json_text =
        case call_runtime(:read_verification_plan, [verification]) do
          {:ok, text} when is_binary(text) -> text
          _ -> encode_plan_fallback(verification.plan_json)
        end

      socket
      |> assign(:sidebar_verification_id, verification.id)
      |> assign(:verification_plan_json, json_text)
      |> assign(:verification_plan_saved_json, json_text)
      |> assign(:verification_plan_error, nil)
    else
      socket
    end
  end

  defp refresh_verification_drawer_buffer(socket) do
    if socket.assigns.sidebar_mode == :verification_plan and
         socket.assigns.verification_plan_json == socket.assigns.verification_plan_saved_json do
      case Map.get(socket.assigns.verifications_by_id, socket.assigns.sidebar_verification_id) do
        nil ->
          socket

        verification ->
          json_text =
            case call_runtime(:read_verification_plan, [verification]) do
              {:ok, text} when is_binary(text) -> text
              _ -> encode_plan_fallback(verification.plan_json)
            end

          socket
          |> assign(:verification_plan_json, json_text)
          |> assign(:verification_plan_saved_json, json_text)
      end
    else
      socket
    end
  end

  defp encode_plan_fallback(%{} = map) when map_size(map) > 0 do
    Jason.encode!(map, pretty: true) <> "\n"
  end

  defp encode_plan_fallback(_), do: "{\n  \"gates\": []\n}\n"

  defp stale_revision_payload?(params, current_revision) do
    file = get_in(params, ["file"])

    if is_map(file) and Map.has_key?(file, "revision") do
      not revision_matches?(Map.get(file, "revision"), current_revision)
    else
      false
    end
  end

  defp revision_matches?(revision, current) when is_integer(revision), do: revision == current

  defp revision_matches?(revision, current) when is_binary(revision) do
    case Integer.parse(revision) do
      {value, ""} -> value == current
      _ -> false
    end
  end

  defp revision_matches?(_revision, _current), do: false

  defp bump_editor_revision(socket) do
    assign(socket, :editor_revision, socket.assigns.editor_revision + 1)
  end

  defp apply_run_param(socket, _run_param, _thread, true, _models?), do: socket

  defp apply_run_param(socket, _run_param, _thread, _accounts?, true) do
    close_run_thread_if_open(socket)
  end

  defp apply_run_param(socket, run_param, thread, _accounts?, _models?) do
    run_id = parse_int(run_param)
    run = if run_id, do: Enum.find(socket.assigns.runs, &(&1.id == run_id))

    cond do
      run != nil ->
        run_changed? = socket.assigns.sidebar_run_id != run.id
        auto_open? = socket.assigns.auto_open_run_id == run.id

        socket =
          socket
          |> assign(:sidebar_mode, :run_thread)
          |> assign(:sidebar_run_id, run.id)
          |> assign(:url_run_id, run.id)
          |> assign(:show_compact_models, false)
          |> assign(:auto_open_run_id, nil)
          |> assign(:focus_run_on_open, not auto_open?)
          |> assign(:focus_run_card_id, nil)
          |> then(fn s ->
            if run_changed? do
              s
              |> assign(:builder_body, "")
              |> assign(:builder_error, nil)
              |> assign(:builder_mode, "follow_up")
              |> assign(
                :queued_follow_ups,
                load_queued_follow_ups(
                  thread.id,
                  run.id,
                  s.assigns.run_active?,
                  []
                )
              )
              |> assign(:pr_form_open, false)
              |> assign(:pr_form_location, :channel)
              |> assign(:follow_up_form_open, false)
              |> assign(:follow_up_prompt, "")
            else
              s
            end
          end)

        socket =
          if not is_nil(socket.assigns.latest_run) and socket.assigns.latest_run.id == run.id do
            assign(socket, :pane_checkout_info, nil)
          else
            if run_changed? or is_nil(socket.assigns.pane_checkout_info) do
              assign(socket, :pane_checkout_info, fetch_checkout_info(run, thread))
            else
              socket
            end
          end

        shared_run_subscription(socket, run)

      socket.assigns.sidebar_mode == :run_thread ->
        close_run_thread_if_open(socket)

      true ->
        socket =
          socket
          |> assign(:url_run_id, nil)
          |> assign(:focus_run_on_open, false)
          |> assign(:follow_up_form_open, false)
          |> assign(:follow_up_prompt, "")

        if socket.assigns.pr_form_location == :pane do
          socket |> assign(:pr_form_open, false) |> assign(:pr_form_location, :channel)
        else
          socket
        end
    end
  end

  defp pending_follow_up?(socket, run_id, queue_id) do
    socket.assigns.run_active? and match?(%{id: ^run_id}, socket.assigns.latest_run) and
      Enum.any?(socket.assigns.queued_follow_ups, fn item ->
        item.run_id == run_id and to_string(item.id) == queue_id
      end)
  end

  defp load_queued_follow_ups(_thread_id, nil, _active?, _existing), do: []
  defp load_queued_follow_ups(_thread_id, _run_id, false, _existing), do: []

  defp load_queued_follow_ups(thread_id, run_id, true, existing) do
    mod = runtime_mod()

    if function_exported?(mod, :queued_follow_ups, 2) do
      mod.queued_follow_ups(thread_id, run_id)
    else
      Enum.filter(existing || [], &(&1[:run_id] == run_id))
    end
  end

  defp shared_run_subscription(socket, run) do
    workspace = socket.assigns.active_workspace

    topic =
      if run && workspace && workspace.sync_mode == "linked" && run.owner_user_id,
        do: RunMirror.topic(workspace, run)

    old = socket.assigns.shared_run_topic

    if connected?(socket) and old != topic do
      if old, do: Connection.unfollow(old)
      socket = assign(socket, shared_run_topic: topic, shared_trace: [], shared_run_key: nil)

      if topic && is_nil(run.run_dir) do
        Connection.follow(topic)

        start_async(socket, {:shared_trace, topic}, fn -> RunMirror.historical(workspace, run) end)
      else
        socket
      end
    else
      socket
    end
  end

  defp close_run_thread_if_open(socket) do
    socket = shared_run_subscription(socket, nil)

    socket
    |> assign(:url_run_id, nil)
    |> assign(:focus_run_on_open, false)
    |> then(fn s ->
      if s.assigns.sidebar_mode == :run_thread do
        s =
          assign(s, :sidebar_mode, nil)
          |> assign(:focus_run_card_id, s.assigns.sidebar_run_id)
          |> assign(:sidebar_run_id, nil)
          |> assign(:pane_checkout_info, nil)
          |> assign(:follow_up_form_open, false)
          |> assign(:follow_up_prompt, "")

        if s.assigns.pr_form_location == :pane do
          s |> assign(:pr_form_open, false) |> assign(:pr_form_location, :channel)
        else
          s
        end
      else
        s
      end
    end)
  end

  defp clear_run_param(socket) do
    if socket.assigns.url_run_id != nil and not is_nil(socket.assigns.active_thread) and
         not is_nil(socket.assigns.active_workspace) do
      thread = socket.assigns.active_thread
      push_patch(socket, to: "/workspaces/#{thread.workspace_id}/threads/#{thread.id}")
    else
      socket
    end
  end

  defp maybe_open_run_thread_url(socket, _thread, nil), do: socket

  defp maybe_open_run_thread_url(socket, thread, run_id) do
    if file_drawer_dirty?(socket.assigns) do
      socket
    else
      path = "/workspaces/#{thread.workspace_id}/threads/#{thread.id}?run=#{run_id}"

      socket
      |> assign(:auto_open_run_id, run_id)
      |> push_patch(to: path)
    end
  end

  defp editor_dirty?(assigns) do
    Map.get(assigns, :editor_new?, false) or file_has_changes?(assigns)
  end

  defp file_has_changes?(assigns) do
    Map.get(assigns, :editor_content, "") != Map.get(assigns, :editor_saved_content, "")
  end

  defp file_drawer_dirty?(assigns) do
    assigns.sidebar_mode in [:file_view, :file_edit] and editor_dirty?(assigns)
  end

  defp enter_diff_drawer(socket) do
    dirty_file? = editor_dirty?(socket.assigns)

    socket
    |> assign(:sidebar_mode, :diff)
    |> then(fn s ->
      if dirty_file? do
        s
      else
        s |> assign(:sidebar_file, nil)
      end
    end)
  end

  defp fly_enabled?(%{"workspaces" => entries}, workspace),
    do:
      Enum.any?(
        entries,
        &(&1["id"] == workspace.cloud_workspace_id and &1["fly_available"] == true)
      )

  defp fly_enabled?(_, _), do: false

  defp append_shared_trace(socket, frames) do
    update(socket, :shared_trace, fn current ->
      (current ++ Enum.filter(frames, &is_map/1))
      |> Enum.uniq_by(& &1["seq"])
      |> Enum.sort_by(& &1["seq"])
      |> Enum.take(-200)
    end)
  end

  defp refresh_shared_attachments(
         %{
           assigns: %{active_workspace: %{sync_mode: "linked"}, active_thread: %Thread{} = thread}
         } = socket
       ) do
    assign(socket,
      shared_attachments: Attachments.list(thread.id),
      shared_attachment_candidates: Attachments.candidates(thread)
    )
  end

  defp refresh_shared_attachments(socket), do: socket

  defp sync_shared_focus(socket, workspace, thread, previous_workspace_id) do
    if workspace.sync_mode == "linked" and socket.assigns.cloud_account do
      if connected?(socket), do: Connection.focus(workspace.cloud_workspace_id, thread.sync_id)

      socket =
        if workspace.id != previous_workspace_id,
          do:
            assign(socket,
              shared_presence: %{},
              shared_status: :syncing,
              shared_queued: 0,
              shared_typing: %{}
            ),
          else: socket

      assign(socket,
        shared_reactions: Events.reactions(thread.id),
        shared_attachments: Attachments.list(thread.id),
        shared_attachment_candidates: Attachments.candidates(thread)
      )
    else
      socket
    end
  end

  defp shared_frame(socket, "presence_state", state), do: assign(socket, :shared_presence, state)

  defp shared_frame(socket, "presence_diff", %{"joins" => joins, "leaves" => leaves}) do
    presence =
      Enum.reduce(leaves, socket.assigns.shared_presence, fn {key, %{"metas" => removed}}, acc ->
        refs = MapSet.new(removed, & &1["phx_ref"])
        current = get_in(acc, [key, "metas"]) || []
        kept = Enum.reject(current, &MapSet.member?(refs, &1["phx_ref"]))
        if kept == [], do: Map.delete(acc, key), else: Map.put(acc, key, %{"metas" => kept})
      end)
      |> Map.merge(joins, fn _key, left, right ->
        %{"metas" => Enum.uniq_by(left["metas"] ++ right["metas"], & &1["phx_ref"])}
      end)

    assign(socket, :shared_presence, presence)
  end

  defp shared_frame(socket, "typing", %{"thread" => thread_id, "user_id" => user, "name" => name}) do
    if match?(%Thread{sync_id: ^thread_id}, socket.assigns.active_thread) and
         get_in(socket.assigns.cloud_account || %{}, ["user", "id"]) != user do
      ref = make_ref()
      Process.send_after(self(), {:clear_shared_typing, user, ref}, 3_000)
      update(socket, :shared_typing, &Map.put(&1, user, {name, ref}))
    else
      socket
    end
  end

  defp shared_frame(socket, _, _), do: socket

  defp typing_teammates(typing),
    do: typing |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

  defp composer_people(%{sync_mode: "linked"}, presence, account) do
    current_id = get_in(account, ["user", "id"])

    presence
    |> Map.values()
    |> Enum.flat_map(& &1["metas"])
    |> Enum.filter(fn meta ->
      meta["user_id"] && meta["user_id"] != current_id && is_binary(meta["name"]) &&
        meta["name"] != ""
    end)
    |> Enum.uniq_by(& &1["user_id"])
    |> Enum.map(&%{id: &1["user_id"], name: &1["name"]})
    |> Enum.sort_by(& &1.name)
  end

  defp composer_people(_, _, _), do: []

  defp viewing_teammates(presence, thread, account) do
    user_id = account["user"]["id"]

    presence
    |> Map.values()
    |> Enum.flat_map(& &1["metas"])
    |> Enum.filter(
      &(&1["active_thread_id"] == thread.sync_id and &1["user_id"] != user_id and
          is_binary(&1["name"]) and &1["name"] != "")
    )
    |> Enum.uniq_by(& &1["user_id"])
  end

  defp maybe_share_typing(socket, body) do
    workspace = socket.assigns.active_workspace
    thread = socket.assigns.active_thread
    now = System.monotonic_time(:millisecond)
    past = socket.assigns.shared_last_typed_at

    if workspace && workspace.sync_mode == "linked" && workspace.cloud_role in ["admin", "editor"] &&
         thread && body != "" && (is_nil(past) or now - past > 1_000) do
      Connection.typing(workspace.cloud_workspace_id, thread.sync_id)
      assign(socket, :shared_last_typed_at, now)
    else
      socket
    end
  end

  defp sync_workspace_subscription(socket, workspace_id) do
    old_id = socket.assigns.subscribed_workspace_id

    if connected?(socket) and old_id != workspace_id do
      if old_id do
        Phoenix.PubSub.unsubscribe(FactoryHarnessUi.PubSub, Threads.workspace_topic(old_id))
      end

      Threads.subscribe_workspace(workspace_id)
      assign(socket, :subscribed_workspace_id, workspace_id)
    else
      socket
    end
  end

  defp sync_thread_subscription(socket, thread_id) do
    old_id = socket.assigns.subscribed_thread_id

    if connected?(socket) and old_id != thread_id do
      if old_id do
        Phoenix.PubSub.unsubscribe(FactoryHarnessUi.PubSub, Threads.thread_topic(old_id))
      end

      Threads.subscribe_thread(thread_id)
      assign(socket, :subscribed_thread_id, thread_id)
    else
      socket
    end
  end

  defp unsubscribe_thread(socket) do
    if connected?(socket) and socket.assigns.subscribed_thread_id do
      Phoenix.PubSub.unsubscribe(
        FactoryHarnessUi.PubSub,
        Threads.thread_topic(socket.assigns.subscribed_thread_id)
      )
    end

    assign(socket, :subscribed_thread_id, nil)
  end

  defp unsubscribe_all(socket) do
    socket = unsubscribe_thread(socket)

    if connected?(socket) and socket.assigns.subscribed_workspace_id do
      Phoenix.PubSub.unsubscribe(
        FactoryHarnessUi.PubSub,
        Threads.workspace_topic(socket.assigns.subscribed_workspace_id)
      )
    end

    assign(socket, :subscribed_workspace_id, nil)
  end

  defp select_workspace(workspaces, nil), do: hd(workspaces)

  defp select_workspace(workspaces, id_param) do
    case parse_int(id_param) do
      nil -> hd(workspaces)
      id -> Enum.find(workspaces, hd(workspaces), &(&1.id == id))
    end
  end

  defp select_thread(threads, archived, id_param) do
    id = parse_int(id_param)

    Enum.find(threads, &(&1.id == id)) ||
      Enum.find(archived, &(&1.id == id)) ||
      List.first(threads)
  end

  defp current_user_author(%{assigns: assigns}),
    do: current_user_author(assigns, assigns[:active_workspace])

  defp current_user_author(assigns) when is_map(assigns),
    do: current_user_author(assigns, assigns[:active_workspace])

  defp current_user_author(%{assigns: assigns}, workspace),
    do: current_user_author(assigns, workspace)

  defp current_user_author(
         %{cloud_account: %{"user" => %{"name" => name}}},
         %{sync_mode: "linked"}
       ),
       do: name

  defp current_user_author(assigns, _workspace) when is_map(assigns) do
    case assigns[:github_user] do
      %{authenticated: true, login: login} when is_binary(login) and login != "" ->
        "@#{login}"

      _ ->
        "You"
    end
  end

  defp runtime_mod do
    Application.get_env(:factory_harness_ui, :runtime_module, FactoryHarnessUi.Runtime)
  end

  defp fetch_checkout_info(nil, _thread), do: nil

  defp fetch_checkout_info(run, thread) do
    mod = runtime_mod()

    if function_exported?(mod, :checkout_info, 2) do
      mod.checkout_info(run, thread)
    else
      FactoryHarnessUi.Runtime.checkout_info(run, thread)
    end
  end

  defp planner_active?(%Thread{id: id, status: status}) do
    mod = runtime_mod()

    status == "planning" or
      (function_exported?(mod, :planner_active?, 1) and mod.planner_active?(id))
  end

  defp planner_active?(_), do: false

  defp latest_user_prompt(messages) when is_list(messages) do
    messages
    |> Enum.reverse()
    |> Enum.find_value(fn
      %{role: "user", kind: "chat", deleted_at: nil, body: body} -> non_blank(body)
      _ -> nil
    end)
  end

  defp latest_user_prompt(_), do: nil

  defp format_runtime_error(:invalid_surface_selection),
    do: "Choose 1 to 16 current surfaces with connected repositories and try again."

  defp format_runtime_error(:workspace_model_policy),
    do: "This workspace requires a model route the local CLI cannot verify."

  defp format_runtime_error(reason) do
    mod = runtime_mod()

    if function_exported?(mod, :format_error, 1) do
      mod.format_error(reason)
    else
      FactoryHarnessUi.Runtime.format_error(reason)
    end
  end

  defp refresh_local_accounts(socket) do
    c_opts = credentials_opts()
    env_opts = local_env_opts()
    catalog = ModelCatalog.snapshot()

    socket
    |> assign(:accounts_scan, :idle)
    |> assign(:planning_clis, LocalEnv.planning_clis(env_opts))
    |> assign(:storage_description, Credentials.storage_description(c_opts))
    |> assign(:model_catalog, catalog)
    |> assign(:model_catalog_fingerprint, ModelCatalog.fingerprint(catalog))
    |> start_async(:github_user, fn -> LocalEnv.github_user(env_opts) end)
    |> start_async(:credential_statuses, fn -> Credentials.all_statuses(c_opts) end)
  end

  @impl true
  def handle_async({:workspace_build, id, token}, result, socket) do
    ws = socket.assigns.active_workspace
    recipe = socket.assigns.workspace_containerfile

    cond do
      is_nil(ws) or ws.id != id or socket.assigns.workspace_build_token != token ->
        {:noreply, socket}

      WorkspaceDocs.read_containerfile(ws) != {:ok, recipe} or not WorkspaceDocs.writable?(ws) ->
        {:noreply,
         socket
         |> assign(
           workspace_build_token: nil,
           workspace_container_build_status: :idle,
           workspace_container_build_log: nil
         )
         |> document_error({:error, :stale})}

      true ->
        socket = assign(socket, :workspace_build_token, nil)

        case result do
          {:ok, {:ok, %{tag: tag, output: log}}} ->
            {:noreply,
             socket
             |> assign(workspace_container_build_status: :ok, workspace_container_build_log: log)
             |> put_flash(:info, "Built local image #{tag}")}

          {:ok, {:error, %{output: log}}} ->
            {:noreply,
             socket
             |> assign(
               workspace_container_build_status: :error,
               workspace_container_build_log: log
             )
             |> put_flash(:error, "Container build failed. Inspect the log or ask AI to fix it.")}

          _ ->
            {:noreply,
             socket
             |> assign(:workspace_container_build_status, :error)
             |> put_flash(:error, "Build interrupted. Try again.")}
        end
    end
  end

  def handle_async({:workspace_publish, id, token}, result, socket) do
    ws = socket.assigns.active_workspace

    if is_nil(ws) or ws.id != id or socket.assigns.workspace_build_token != token do
      {:noreply, socket}
    else
      socket = assign(socket, :workspace_build_token, nil)

      case result do
        {:ok, {:ok, _published}} ->
          {:noreply,
           socket
           |> assign(:workspace_container_build_status, :ok)
           |> put_flash(:info, "Published workspace runner image to PathGuided")}

        {:ok, {:error, reason}} ->
          {:noreply,
           socket
           |> assign(:workspace_container_build_status, :error)
           |> put_flash(:error, "Publish failed: #{inspect(reason)}")}

        _ ->
          {:noreply,
           socket
           |> assign(:workspace_container_build_status, :error)
           |> put_flash(:error, "Publish interrupted. Try again.")}
      end
    end
  end

  def handle_async({:route_chat, tid, id}, {:ok, {body, decision}}, socket) do
    socket = clear_chat_thinking(socket, tid)

    with %Thread{} = thread <- Threads.get_thread(tid),
         true <- workspace_writable?(thread),
         %Message{body: ^body} = msg <- current_chat(thread, id) do
      {:noreply, apply_chat_decision(socket, thread, msg, decision, [])}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_async({:proactive_scout_run, tid}, result, socket) do
    socket = assign(socket, :proactive_running?, false)

    socket =
      if match?(%Thread{id: ^tid}, socket.assigns.active_thread) do
        socket = maybe_reload_proactive(socket)

        case result do
          {:ok, {:ok, %{draft: %FactoryHarnessUi.Proactive.Draft{}}}} ->
            put_flash(
              socket,
              :info,
              "Proactive Scout placed a verified insight in the review tray."
            )

          {:ok, {:ok, %{run: %{outcome: outcome}}}} ->
            put_flash(
              socket,
              :info,
              "Proactive Scout finished quietly (#{String.replace(outcome, "_", " ")})."
            )

          _ ->
            put_flash(socket, :error, "Proactive Scout run failed.")
        end
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_async({:chat_reply_fanout, {tid, _mid, _model_key} = key}, result, socket) do
    {entry, remaining} = Map.pop(socket.assigns.pending_model_fanout || %{}, key)
    socket = assign(socket, :pending_model_fanout, remaining)

    remaining_for_thread =
      remaining
      |> Map.values()
      |> Enum.filter(&(&1.thread_id == tid))

    socket =
      case remaining_for_thread do
        [] ->
          clear_chat_thinking(socket, tid)

        still_running ->
          aliases = Enum.map_join(still_running, ", ", &"@#{&1.alias}")
          assign(socket, :chat_thinking, %{thread_id: tid, label: "Asking #{aliases}…"})
      end

    socket =
      case result do
        {:ok, {:ok, _msg}} ->
          if match?(%Thread{id: ^tid}, socket.assigns.active_thread),
            do: load_thread_details(socket, tid),
            else: socket

        _ ->
          if match?(%Thread{id: ^tid}, socket.assigns.active_thread) do
            label = if entry, do: "@#{entry.alias}", else: "model"
            put_flash(socket, :error, "Reply from #{label} failed. Other tagged models continue.")
          else
            socket
          end
      end

    {:noreply, socket}
  end

  def handle_async({:chat_reply, tid, _}, {:ok, {:ok, _}}, socket) do
    {:noreply, clear_chat_thinking(socket, tid)}
  end

  def handle_async({kind, tid, _}, _, socket) when kind in [:route_chat, :chat_reply] do
    socket = clear_chat_thinking(socket, tid)

    if match?(%Thread{id: ^tid}, socket.assigns.active_thread) do
      {:noreply,
       put_flash(
         socket,
         :error,
         "No reply was generated. Check workspace model access and try again."
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_async({:shared_attachment, id}, {:ok, {:ok, _}}, socket) do
    if match?(%{id: ^id}, socket.assigns.active_thread) do
      {:noreply,
       socket
       |> assign(:shared_attachments, Attachments.list(id))
       |> put_flash(:info, "File shared")}
    else
      {:noreply, socket}
    end
  end

  def handle_async({:shared_attachment, _}, _, socket),
    do: {:noreply, put_flash(socket, :error, "Could not share the attachment")}

  def handle_async(:shared_fly_run, {:ok, {:ok, _}}, socket),
    do: {:noreply, put_flash(socket, :info, "Cloud run started")}

  def handle_async(:shared_fly_run, _, socket),
    do:
      {:noreply,
       put_flash(
         socket,
         :error,
         "Could not start a cloud run. Check workspace sync and Fly access."
       )}

  def handle_async({:shared_trace, topic}, {:ok, {:ok, frames}}, socket) do
    if topic == socket.assigns.shared_run_topic,
      do: {:noreply, append_shared_trace(socket, frames)},
      else: {:noreply, socket}
  end

  def handle_async({:shared_trace, _}, _, socket), do: {:noreply, socket}

  def handle_async(:pathguided_sign_out, result, socket) do
    socket = assign(socket, :cloud_busy, false)

    case result do
      {:ok, :ok} ->
        {:noreply, socket}

      {:ok, {:error, :revocation_unavailable}} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Signed out on this device. PathGuided could not revoke the session while offline."
         )}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not sign out of PathGuided")}
    end
  end

  def handle_async(:pathguided_refresh, result, socket) do
    socket = assign(socket, :cloud_busy, false)

    case result do
      {:ok, {:ok, account}} -> {:noreply, assign(socket, :cloud_account, account)}
      _ -> {:noreply, put_flash(socket, :error, "Could not refresh PathGuided workspaces")}
    end
  end

  def handle_async(name, {:ok, result}, socket)
      when name in [:github_user, :credential_statuses] do
    socket = assign(socket, name, result)

    case socket.assigns.accounts_scan do
      pending when is_list(pending) ->
        case List.delete(pending, name) do
          [] ->
            {:noreply,
             socket
             |> assign(:accounts_scan, :done)
             |> put_flash(:info, "Rescanned local CLIs and credentials")}

          remaining ->
            {:noreply, assign(socket, :accounts_scan, remaining)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_async(name, {:exit, _reason}, socket)
      when name in [:github_user, :credential_statuses] do
    {:noreply,
     socket
     |> assign(:accounts_scan, :idle)
     |> put_flash(:error, "Could not check local accounts. Try Rescan CLIs.")}
  end

  def handle_async({:search, workspace_id, token}, result, socket) do
    current? =
      token == socket.assigns.search_token and
        socket.assigns.view_mode == :search and
        socket.assigns.active_workspace != nil and
        socket.assigns.active_workspace.id == workspace_id

    if current? do
      socket = assign(socket, :search_active_key, nil)

      case result do
        {:ok, {:ok, %{mode: mode, results: results} = response}} ->
          socket =
            socket
            |> assign(:repository_notice, response[:notice])
            |> assign(:search_mode, mode)
            |> assign(:search_results, SearchComponents.display_order(results))
            |> assign(:search_selected_index, 0)
            |> assign(:search_action_menu_open, false)
            |> assign(:search_loading, false)
            |> assign(:search_loading_visible, false)
            |> assign(:search_error, nil)

          if socket.assigns.search_pending_rerun and is_nil(socket.assigns.search_preview) do
            socket = assign(socket, :search_pending_rerun, false)
            {:noreply, start_search_auto_rerun(socket)}
          else
            {:noreply, socket}
          end

        {:ok, {:error, _reason}} ->
          {:noreply, search_failed(socket)}

        {:ok, _other} ->
          {:noreply, search_failed(socket)}

        {:exit, _reason} ->
          {:noreply, search_failed(socket)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_async({:sync_workspace_prs, _workspace_id}, _result, socket) do
    socket = refresh_workspace_threads(socket)

    socket =
      if socket.assigns.active_thread do
        load_thread_details(socket, socket.assigns.active_thread.id)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_async({:synthesize_handoff, token}, result, socket) do
    if token == socket.assigns.handoff_synthesis_token and socket.assigns.handoff_modal_open do
      case result do
        {:ok, {:ok, %{summary: summary}}} ->
          socket =
            if socket.assigns.handoff_summary_dirty? do
              assign(socket, :handoff_pending_summary, summary)
            else
              update(socket, :handoff_form, &Map.put(&1, "summary", summary))
            end

          {:noreply, assign(socket, :handoff_synthesis_status, :ready)}

        {:ok, {:fallback, %{reason: reason}}} ->
          {:noreply,
           socket
           |> assign(:handoff_synthesis_status, :fallback)
           |> assign(:handoff_synthesis_fallback_reason, reason)
           |> assign(:handoff_pending_summary, nil)}

        _ ->
          {:noreply,
           socket
           |> assign(:handoff_synthesis_status, :fallback)
           |> assign(
             :handoff_synthesis_fallback_reason,
             "AI synthesis unavailable right now."
           )
           |> assign(:handoff_pending_summary, nil)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_async({:draft_pr_copy, token}, result, socket) do
    if token == socket.assigns.pr_draft_token and socket.assigns.pr_form_open do
      socket = assign(socket, :drafting_pr_copy?, false)

      case result do
        {:ok, {:ok, %{title: title, body: body}, original}} ->
          pr_form =
            Map.merge(socket.assigns.pr_form, %{"title" => title, "body" => body}, fn field,
                                                                                      current,
                                                                                      draft ->
              if current == original[field], do: draft, else: current
            end)

          {:noreply, assign(socket, :pr_form, pr_form)}

        {:ok, {:error, reason}} ->
          {:noreply, put_flash(socket, :error, format_pr_draft_error(reason))}

        _ ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Could not draft PR copy right now. You can edit and submit manually."
           )}
      end
    else
      {:noreply, socket}
    end
  end

  defp start_handoff_synthesis(socket, thread, workspace, target_type, selected_artifacts) do
    token = socket.assigns.handoff_synthesis_token + 1

    opts =
      [
        target_type: target_type,
        selected_artifacts: selected_artifacts,
        workspace: workspace
      ] ++ credentials_opts()

    socket
    |> assign(:handoff_synthesis_token, token)
    |> assign(:handoff_synthesis_status, :loading)
    |> assign(:handoff_synthesis_fallback_reason, nil)
    |> start_async({:synthesize_handoff, token}, fn ->
      UtilityModel.synthesize_handoff(thread, opts)
    end)
  end

  defp reset_handoff_modal(socket) do
    socket
    |> assign(:handoff_modal_open, false)
    |> assign(:handoff_error, nil)
    |> assign(:handoff_summary_dirty?, false)
    |> assign(:handoff_utility_workspace, nil)
    |> reset_handoff_synthesis()
  end

  defp reset_handoff_synthesis(socket) do
    socket
    |> assign(:handoff_synthesis_status, :idle)
    |> assign(:handoff_synthesis_fallback_reason, nil)
    |> assign(:handoff_pending_summary, nil)
    |> assign(:handoff_synthesis_token, socket.assigns.handoff_synthesis_token + 1)
  end

  defp reset_pr_draft(socket) do
    socket
    |> assign(:drafting_pr_copy?, false)
    |> assign(:pr_draft_token, socket.assigns.pr_draft_token + 1)
  end

  defp utility_model_label(nil), do: Helpers.model_display_name(Models.default_utility_model())

  defp utility_model_label(workspace) do
    workspace
    |> Workspaces.effective_utility_model()
    |> Helpers.model_display_name()
  end

  defp format_pr_draft_error({:missing_api_key, provider}) do
    name = Credentials.provider_info(provider).name
    "Could not draft PR copy: connect #{name} in Accounts & Credentials, or edit manually."
  end

  defp format_pr_draft_error({:http_error, status, detail}) when is_binary(detail) do
    "Could not draft PR copy (HTTP #{status}: #{detail}). You can edit manually."
  end

  defp format_pr_draft_error({:request_failed, detail}) when is_binary(detail) do
    "Could not draft PR copy (#{detail}). You can edit manually."
  end

  defp format_pr_draft_error(:empty_response) do
    "Utility model returned an empty PR draft. You can edit and submit manually."
  end

  defp format_pr_draft_error(:invalid_response) do
    "Utility model returned an unreadable PR draft. You can edit and submit manually."
  end

  defp format_pr_draft_error(_reason) do
    "Could not draft PR copy right now. You can edit and submit manually."
  end

  defp maybe_sync_workspace_prs(socket, workspace, threads) do
    has_syncable_pr? =
      Enum.any?(threads, fn t ->
        t.status != "merged" and
          ((is_binary(t.pr_url) and t.pr_url != "") or not is_nil(t.pr_number))
      end)

    already_synced? = MapSet.member?(socket.assigns.synced_pr_workspace_ids, workspace.id)

    if connected?(socket) and has_syncable_pr? and not already_synced? do
      socket
      |> assign(
        :synced_pr_workspace_ids,
        MapSet.put(socket.assigns.synced_pr_workspace_ids, workspace.id)
      )
      |> start_async({:sync_workspace_prs, workspace.id}, fn ->
        call_sync_workspace_prs(workspace.id, [])
      end)
    else
      socket
    end
  end

  defp call_sync_pr_status(thread, opts) do
    mod = runtime_mod()

    if function_exported?(mod, :sync_pr_status, 2) do
      mod.sync_pr_status(thread, opts)
    else
      FactoryHarnessUi.Runtime.sync_pr_status(thread, opts)
    end
  end

  defp call_sync_workspace_prs(workspace_id, opts) do
    mod = runtime_mod()

    if function_exported?(mod, :sync_workspace_prs, 2) do
      mod.sync_workspace_prs(workspace_id, opts)
    else
      FactoryHarnessUi.Runtime.sync_workspace_prs(workspace_id, opts)
    end
  end

  defp compute_live_working_ids(threads) do
    mod = runtime_mod()

    threads
    |> Enum.filter(fn t ->
      t.status == "working" and
        (mod.run_active?(t.id) or
           (function_exported?(mod, :planner_active?, 1) and mod.planner_active?(t.id)))
    end)
    |> MapSet.new(& &1.id)
  end

  defp reply_profile_image_mutation(socket, params, action) do
    raw_map? = is_map(params)
    params = if raw_map?, do: params, else: %{}
    owner = socket.assigns[:profile_id]

    cond do
      socket.assigns.view_mode != :accounts or not ProfileImages.valid_id?(owner) or
          target_selector_present?(params) ->
        {:reply, %{ok: false, code: "forbidden"}, socket}

      action == :save ->
        if Map.keys(params) == ["profile_pixels"] do
          case ProfileImages.put(owner, params["profile_pixels"]) do
            {:ok, version} ->
              {:reply, %{ok: true, version: version},
               apply_profile_version(socket, owner, version)}

            {:error, reason} ->
              {:reply, %{ok: false, code: Atom.to_string(reason)}, socket}
          end
        else
          {:reply, %{ok: false, code: "invalid_image"}, socket}
        end

      true ->
        if raw_map? and Map.keys(params) == [] do
          case ProfileImages.remove(owner) do
            {:ok, version} ->
              {:reply, %{ok: true, version: version},
               apply_profile_version(socket, owner, version)}

            {:error, reason} ->
              {:reply, %{ok: false, code: Atom.to_string(reason)}, socket}
          end
        else
          {:reply, %{ok: false, code: "invalid_image"}, socket}
        end
    end
  end

  defp target_selector_present?(params) do
    Enum.any?(
      [
        "profile_id",
        "author_profile_id",
        "target_id",
        :profile_id,
        :author_profile_id,
        :target_id
      ],
      &Map.has_key?(params, &1)
    )
  end

  defp apply_profile_version(socket, owner, version) do
    versions = socket.assigns[:profile_image_versions] || %{}

    versions =
      if is_nil(version), do: Map.delete(versions, owner), else: Map.put(versions, owner, version)

    assign(socket, :profile_image_versions, versions)
  end

  # --- Profile image reads / subscription (never carries pixels) ---

  defp subscribe_profile_images(socket) do
    cond do
      socket.assigns[:profile_image_subscribed] == true ->
        socket

      connected?(socket) ->
        case ProfileImages.subscribe() do
          :ok -> assign(socket, :profile_image_subscribed, true)
          _ -> assign(socket, :profile_image_subscribed, false)
        end

      true ->
        socket
    end
  end

  defp refresh_profile_images(socket) do
    viewer = socket.assigns[:profile_id]
    messages = socket.assigns[:messages] || []

    author_ids =
      messages
      |> Enum.flat_map(fn m ->
        id = Map.get(m, :author_profile_id)
        if Map.get(m, :role) == "user" and ProfileImages.valid_id?(id), do: [id], else: []
      end)

    ids =
      ([viewer] ++ author_ids)
      |> Enum.filter(&ProfileImages.valid_id?/1)
      |> Enum.uniq()

    case ProfileImages.versions(ids) do
      {:ok, versions} ->
        socket
        |> assign(:profile_image_versions, versions)
        |> assign(:profile_image_viewer_error, false)

      _ ->
        viewer_error =
          if ProfileImages.valid_id?(viewer),
            do: true,
            else: socket.assigns[:profile_image_viewer_error] || false

        socket
        |> assign(:profile_image_versions, %{})
        |> assign(:profile_image_viewer_error, viewer_error)
    end
  end

  defp refresh_profile_image_owner(socket, owner) do
    case ProfileImages.versions([owner]) do
      {:ok, versions} ->
        current = socket.assigns[:profile_image_versions] || %{}

        current =
          case Map.fetch(versions, owner) do
            {:ok, version} -> Map.put(current, owner, version)
            :error -> Map.delete(current, owner)
          end

        socket
        |> assign(:profile_image_versions, current)
        |> assign(
          :profile_image_viewer_error,
          if(owner == socket.assigns[:profile_id],
            do: false,
            else: socket.assigns[:profile_image_viewer_error]
          )
        )

      _ ->
        current = Map.delete(socket.assigns[:profile_image_versions] || %{}, owner)

        socket
        |> assign(:profile_image_versions, current)
        |> assign(
          :profile_image_viewer_error,
          if(owner == socket.assigns[:profile_id],
            do: true,
            else: socket.assigns[:profile_image_viewer_error] || false
          )
        )
    end
  end

  defp subscribe_model_catalog(%{assigns: %{model_catalog_subscribed: true}} = socket),
    do: socket

  defp subscribe_model_catalog(socket) do
    _ = ModelCatalog.subscribe()
    assign(socket, :model_catalog_subscribed, true)
  rescue
    _ -> socket
  end

  defp subscribe_model_preferences(socket) do
    _ = ModelPreferences.subscribe()
    socket
  rescue
    _ -> socket
  end

  defp custom_planner_value("pi:openrouter/" <> id), do: openrouter_planner_value(id)

  defp custom_planner_value("pi:" <> id = value) do
    if PlannerSelection.valid?(value) and not Models.decision_model?(id),
      do: {:ok, value},
      else: {:error, "Enter a valid Pi planner model ID."}
  end

  defp custom_planner_value(id), do: openrouter_planner_value(id)

  defp openrouter_planner_value(id) do
    with {:ok, value} <- PlannerSelection.planner_workhorse_value(id) do
      if Models.harness_supported?(value),
        do: {:ok, value},
        else: {:error, "This model is unavailable for the Pi planner."}
    end
  end

  defp role_from_param("conversation"), do: :conversation
  defp role_from_param("planner"), do: :planner
  defp role_from_param("builder"), do: :builder
  defp role_from_param("reviewer"), do: :reviewer
  defp role_from_param("utility"), do: :utility
  defp role_from_param("decision"), do: :decision
  defp role_from_param("vision"), do: :vision
  defp role_from_param("judgement"), do: :judgement
  defp role_from_param(:conversation), do: :conversation
  defp role_from_param(:planner), do: :planner
  defp role_from_param(:builder), do: :builder
  defp role_from_param(:reviewer), do: :reviewer
  defp role_from_param(:utility), do: :utility
  defp role_from_param(:decision), do: :decision
  defp role_from_param(:vision), do: :vision
  defp role_from_param(:judgement), do: :judgement
  defp role_from_param(_), do: nil

  defp reset_model_control(socket) do
    socket
    |> assign(:open_role, nil)
    |> assign(:composer_roles_open?, false)
    |> assign(:control_search, "")
    |> assign(:clamp_notice, nil)
    |> then(fn s ->
      if s.assigns.planner_other_location in ["composer", "drawer", "control", "models"] do
        close_planner_other(s)
      else
        s
      end
    end)
  end

  defp close_model_control(socket) do
    socket = assign(socket, :open_role, nil) |> assign(:control_search, "")

    if socket.assigns.planner_other_location == "control" do
      close_planner_other(socket)
    else
      socket
    end
  end

  defp save_thread_models(socket, attrs) do
    thread = socket.assigns.active_thread

    if is_nil(thread) do
      {:error, socket}
    else
      previous = %{
        planner: thread.planner_reasoning,
        builder: thread.builder_reasoning,
        reviewer: thread.reviewer_reasoning
      }

      case Threads.update_thread_models(thread, attrs) do
        {:ok, updated_thread} ->
          updated_ws = Workspaces.get_workspace!(updated_thread.workspace_id)
          workspaces = Workspaces.list_workspaces()

          notice =
            Enum.find_value([:planner, :builder, :reviewer], fn role ->
              old = Map.get(previous, role)
              new = Map.get(updated_thread, Reasoning.reasoning_field(role))

              if old != new do
                %{role: role, from: old, to: new}
              end
            end)

          socket =
            socket
            |> assign(:active_thread, updated_thread)
            |> assign(:active_workspace, updated_ws)
            |> assign(:workspaces, workspaces)
            |> assign(:clamp_notice, notice)
            |> put_flash(:info, "Updated channel models")

          {:ok, socket}

        {:error, changeset} ->
          socket =
            put_flash(
              socket,
              :error,
              "Could not update models: #{format_changeset_errors(changeset)}"
            )

          {:error, socket}
      end
    end
  end

  defp changed_default_attrs(workspace, role, params) do
    model_field = role_default_model_field(role)
    level_field = role_default_level_field(role)

    current_model =
      case role do
        :utility -> Workspaces.effective_utility_model(workspace)
        :conversation -> Workspaces.effective_conversation_model(workspace)
        :decision -> Workspaces.effective_decision_model(workspace)
        :vision -> Workspaces.effective_vision_model(workspace)
        :judgement -> Workspaces.effective_judgement_model(workspace)
        _ -> Map.get(workspace, model_field)
      end

    current_level = if level_field, do: Map.get(workspace, level_field), else: nil

    attrs = %{}

    attrs =
      case params["model"] do
        model when is_binary(model) ->
          if model != (current_model || ""), do: Map.put(attrs, "model", model), else: attrs

        _ ->
          attrs
      end

    attrs =
      case params["reasoning"] do
        level when is_binary(level) ->
          normalized = if String.trim(level) == "", do: "", else: level

          if normalized != (current_level || "") and Map.has_key?(params, "reasoning"),
            do: Map.put(attrs, "reasoning", normalized),
            else: attrs

        _ ->
          attrs
      end

    attrs
  end

  defp role_default_model_field(:conversation), do: :default_conversation
  defp role_default_model_field(:planner), do: :default_planner
  defp role_default_model_field(:builder), do: :default_builder
  defp role_default_model_field(:reviewer), do: :default_reviewer
  defp role_default_model_field(:utility), do: :default_utility
  defp role_default_model_field(:decision), do: :default_decision
  defp role_default_model_field(:vision), do: :default_vision
  defp role_default_model_field(:judgement), do: :default_judgement

  defp role_default_level_field(:conversation), do: :default_conversation_reasoning
  defp role_default_level_field(:planner), do: :default_planner_reasoning
  defp role_default_level_field(:builder), do: :default_builder_reasoning
  defp role_default_level_field(:reviewer), do: :default_reviewer_reasoning
  defp role_default_level_field(:utility), do: :default_utility_reasoning
  defp role_default_level_field(_), do: nil

  defp new_thread_attrs(ws, title, params, planner) do
    thread_type =
      case params["thread_type"] do
        t when t in ["spec", "research", "design"] -> t
        _ -> "spec"
      end

    %{
      "thread_type" => thread_type,
      "title" => title,
      "repo_path" => params["repo_path"] || List.first(ws.repo_paths),
      "planner" => planner,
      "builder" => params["builder"] || ws.default_builder,
      "reviewer" => params["reviewer"] || ws.default_reviewer,
      "design_package_path" =>
        if(thread_type == "design", do: params["design_package_path"], else: nil)
    }
  end

  defp reset_quick_start(socket) do
    assign(socket,
      quick_start_type: "spec",
      quick_start_prompt: "",
      quick_start_repo: nil,
      quick_start_error: nil
    )
  end

  defp derive_quick_start_title(prompt, type) do
    first_line =
      prompt
      |> String.split(~r/\r?\n/, trim: true)
      |> List.first("")
      |> String.replace(~r/^[#*\-\s>]+/, "")
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    cleaned =
      first_line
      |> String.split(~r/[.!?]\s+/, parts: 2)
      |> List.first("")
      |> String.replace(~r/[.!?]+$/, "")
      |> String.slice(0, 60)
      |> String.trim()

    if cleaned == "" do
      "New #{type} thread"
    else
      cleaned
    end
  end

  defp create_thread_from_attrs(socket, ws, attrs, prompt, mode, params) do
    id = socket.assigns.customizing_proposal

    if id && is_nil(Proposal.pending(socket.assigns.active_thread, id)) do
      {:noreply, assign(socket, :new_thread_error, format_changeset_errors(:invalid_proposal))}
    else
      prepare_destination(socket, ws, attrs, prompt, mode, params)
    end
  end

  defp prepare_destination(socket, ws, attrs, prompt, mode, params) do
    case DesignStudio.prepare(ws, attrs, prompt, params) do
      {:ok, prepared, direction} ->
        create_prepared_thread(socket, ws, prepared, direction, mode, params)

      {:error, message} ->
        {:noreply, assign(socket, new_thread_form: params, new_thread_error: message)}
    end
  end

  defp create_prepared_thread(socket, ws, attrs, prompt, mode, params) do
    attrs =
      case socket.assigns.pending_new_thread_epic_id do
        epic_id when is_integer(epic_id) -> Map.put(attrs, "epic_id", epic_id)
        _ -> attrs
      end

    case create_destination(socket, ws, attrs, &Threads.create_thread/2) do
      {:ok, thread} ->
        socket = assign(socket, pending_new_thread_epic_id: nil, customizing_proposal: nil)

        effective_mode =
          case Helpers.thread_type(thread) do
            "research" -> :research
            "design" -> :design
            _ -> mode
          end

        socket =
          if prompt != "" do
            {:ok, _msg} =
              Threads.create_message(thread, %{
                role: "user",
                author: current_user_author(socket),
                author_profile_id: socket.assigns.profile_id,
                kind: "chat",
                body: prompt
              })

            case runtime_mod().run_planner(thread, prompt, mode: effective_mode) do
              {:ok, _pid} ->
                socket

              {:error, reason} ->
                put_flash(
                  socket,
                  :error,
                  "Thread created, but planner could not start: #{format_runtime_error(reason)}"
                )
            end
          else
            socket
          end

        {:noreply,
         socket
         |> assign(:view_mode, :thread)
         |> assign(:new_thread_error, nil)
         |> close_planner_other()
         |> push_patch(to: ~p"/workspaces/#{ws.id}/threads/#{thread.id}")}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:new_thread_form, params)
         |> assign(:new_thread_error, format_changeset_errors(changeset))}
    end
  end

  defp planner_other_location(socket) do
    if socket.assigns.show_compact_models and not is_nil(socket.assigns.sidebar_mode) do
      "drawer"
    else
      "composer"
    end
  end

  defp close_planner_other(socket) do
    socket
    |> assign(:planner_other_open?, false)
    |> assign(:planner_other_value, "")
    |> assign(:planner_other_error, nil)
    |> assign(:planner_other_location, nil)
    |> assign(:planner_other_previous, nil)
  end

  defp open_planner_other(socket, location, previous) do
    previous =
      if socket.assigns.planner_other_open? and
           socket.assigns.planner_other_location == location and
           socket.assigns.planner_other_previous do
        socket.assigns.planner_other_previous
      else
        previous
      end

    socket
    |> assign(:planner_other_open?, true)
    |> assign(:planner_other_location, location)
    |> assign(:planner_other_previous, previous)
    |> assign(:planner_other_error, nil)
  end

  defp credentials_opts do
    Application.get_env(:factory_harness_ui, :credentials_opts, [])
  end

  defp local_env_opts do
    Application.get_env(:factory_harness_ui, :local_env_opts, [])
  end

  defp parse_provider(value) do
    case Enum.find(Credentials.providers(), &(value == &1 or value == Atom.to_string(&1))) do
      nil -> :error
      provider -> {:ok, provider}
    end
  end

  defp parse_int(val) when is_integer(val), do: val

  defp parse_int(val) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {num, ""} -> num
      _ -> nil
    end
  end

  defp parse_int(_), do: nil

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)

  defp format_changeset_errors(:invalid_proposal), do: "This proposal is no longer available."

  defp format_changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc ->
        String.replace(acc, "%{#{k}}", to_string(v))
      end)
    end)
    |> Enum.map_join("; ", fn {field, errs} ->
      "#{Phoenix.Naming.humanize(field)} #{Enum.join(errs, ", ")}"
    end)
  end

  defp parse_epic_tab("lineage", _fallback), do: :lineage
  defp parse_epic_tab("list", _fallback), do: :list
  defp parse_epic_tab("status", _fallback), do: :status
  defp parse_epic_tab(_other, fallback), do: fallback

  defp parse_verification_drawer_tab("evidence", _fallback), do: :evidence
  defp parse_verification_drawer_tab("structured", _fallback), do: :structured
  defp parse_verification_drawer_tab("pr", _fallback), do: :pr
  defp parse_verification_drawer_tab("json", _fallback), do: :json
  defp parse_verification_drawer_tab(_, fallback), do: fallback

  defp first_gate_id(verification) do
    gates =
      (verification.verdict_json && verification.verdict_json["gates"]) ||
        (verification.plan_json && verification.plan_json["gates"]) || []

    case gates do
      [%{"id" => id} | _] -> id
      _ -> nil
    end
  end

  defp refresh_epics_state(socket, workspace_id) do
    epics = Epics.list_epics(workspace_id)
    epic_rollups = Epics.list_epics_with_rollups(workspace_id)

    socket =
      socket
      |> assign(:epics, epics)
      |> assign(:epic_rollups, epic_rollups)

    case {socket.assigns.view_mode, socket.assigns.active_epic_view} do
      {:epic, %{epic: current_epic}} ->
        unassigned = Epics.list_unassigned_threads(workspace_id)

        case Epics.get_epic(current_epic.id) do
          nil ->
            socket
            |> assign(:active_epic_view, nil)
            |> assign(:unassigned_threads, unassigned)

          reloaded ->
            socket
            |> assign(:active_epic_view, Epics.build_epic_view(reloaded))
            |> assign(:unassigned_threads, unassigned)
        end

      _ ->
        socket
    end
  end

  defp reset_spawn_epic_modal(socket) do
    socket
    |> assign(:spawn_epic_modal_open, false)
    |> assign(:spawn_epic_form, %{})
    |> assign(:spawn_epic_error, nil)
  end

  defp create_picker_epic(socket, ws, thread, query) do
    case Epics.create_and_attach_epic(ws, thread, %{"title" => query}) do
      {:ok, %{epic: epic}} ->
        {:noreply,
         socket
         |> assign(:epic_picker_open?, false)
         |> assign(:epic_picker_query, "")
         |> load_thread_details(thread.id)
         |> refresh_epics_state(ws.id)
         |> put_flash(:info, "Created and attached epic: #{epic.slug}")}

      {:error, changeset} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Could not create epic: #{format_changeset_errors(changeset)}"
         )}
    end
  end

  defp build_starter_epic_specs(_thread, %{valid?: true, screens: screens})
       when is_list(screens) and screens != [] do
    screens
    |> Enum.take(4)
    |> Enum.map(fn screen ->
      %{
        "selected" => true,
        "title" => screen.title || screen.id,
        "summary" => "",
        "screen_file" => Path.basename(screen.html_rel || "")
      }
    end)
  end

  defp build_starter_epic_specs(thread, _design_package) do
    [
      %{
        "selected" => true,
        "title" => "#{thread.title} part 1",
        "summary" => "",
        "screen_file" => ""
      },
      %{
        "selected" => true,
        "title" => "#{thread.title} part 2",
        "summary" => "",
        "screen_file" => ""
      }
    ]
  end

  defp merge_spawn_epic_rows(prev_rows, specs_param) when is_map(specs_param) do
    prev_rows
    |> Enum.with_index()
    |> Enum.map(fn {prev, idx} ->
      case Map.get(specs_param, Integer.to_string(idx)) do
        nil ->
          prev

        row_params when is_map(row_params) ->
          selected =
            case Map.fetch(row_params, "selected") do
              {:ok, val} -> val in [true, "true", "on", "1"]
              :error -> false
            end

          %{
            "selected" => selected,
            "title" => Map.get(row_params, "title", prev["title"] || ""),
            "summary" => Map.get(row_params, "summary", prev["summary"] || ""),
            "screen_file" => prev["screen_file"] || ""
          }
      end
    end)
  end

  defp merge_spawn_epic_rows(prev_rows, _other), do: prev_rows

  defp maybe_assign_repositories_state(
         socket,
         %Workspace{} = workspace,
         :repositories,
         prev_view_mode,
         prev_workspace_id,
         params
       ) do
    statuses = Workspaces.list_repo_statuses(workspace)

    requested_replace =
      case params["replace"] do
        path when is_binary(path) ->
          if path in (workspace.repo_paths || []), do: path, else: nil

        _ ->
          nil
      end

    if prev_view_mode != :repositories or prev_workspace_id != workspace.id do
      socket
      |> assign(:repo_statuses, statuses)
      |> assign(:repo_feedback, nil)
      |> assign(:replacing_repo_path, requested_replace)
      |> assign(:replace_repo_form, %{"new_path" => "", "retarget_threads" => "true"})
      |> assign(:replace_repo_error, nil)
      |> assign(:confirming_remove_path, nil)
      |> assign(:add_repo_input, "")
      |> assign(:add_repo_error, nil)
    else
      socket
      |> assign(:repo_statuses, statuses)
      |> then(fn s ->
        if requested_replace, do: assign(s, :replacing_repo_path, requested_replace), else: s
      end)
    end
  end

  defp maybe_assign_repositories_state(
         socket,
         _workspace,
         _view_mode,
         _prev_mode,
         _prev_ws_id,
         _params
       ),
       do: socket

  defp do_remove_workspace_repo(socket, %Workspace{} = workspace, path) do
    case Workspaces.remove_repo_path(workspace, path) do
      {:ok, updated_ws} ->
        socket
        |> assign(:active_workspace, updated_ws)
        |> assign(:workspaces, Workspaces.list_workspaces())
        |> assign(:repo_statuses, Workspaces.list_repo_statuses(updated_ws))
        |> assign(:confirming_remove_path, nil)
        |> assign(:replacing_repo_path, nil)
        |> assign(:replace_repo_error, nil)
        |> assign(:repo_feedback, %{
          tone: :success,
          message: "Removed #{Helpers.repo_basename(path)} from #{updated_ws.name}."
        })

      {:error, reason} ->
        socket
        |> assign(:confirming_remove_path, nil)
        |> assign(:repo_feedback, %{
          tone: :error,
          message: format_repo_error(reason)
        })
    end
  end

  defp assign_thread_repo_state(socket, %Thread{} = thread, %Workspace{} = workspace) do
    status = compute_thread_repo_status(thread, workspace)
    repo_paths = workspace.repo_paths || []

    same_thread? =
      match?(%Thread{id: id} when id == thread.id, socket.assigns[:active_thread])

    target =
      cond do
        is_nil(status) ->
          nil

        same_thread? and socket.assigns[:thread_repo_target] in repo_paths ->
          socket.assigns[:thread_repo_target]

        true ->
          Enum.find(repo_paths, &File.dir?/1) || List.first(repo_paths)
      end

    socket
    |> assign(:thread_repo_status, status)
    |> assign(:thread_repo_target, target)
    |> then(fn s ->
      if is_nil(status) or not same_thread?, do: assign(s, :thread_repo_error, nil), else: s
    end)
  end

  defp assign_thread_repo_state(socket, _thread, _workspace) do
    socket
    |> assign(:thread_repo_status, nil)
    |> assign(:thread_repo_target, nil)
    |> assign(:thread_repo_error, nil)
  end

  defp compute_thread_repo_status(%Thread{thread_type: "general"}, _workspace), do: nil

  defp compute_thread_repo_status(%Thread{repo_path: repo_path}, %Workspace{} = workspace)
       when is_binary(repo_path) and repo_path != "" do
    repo_paths = workspace.repo_paths || []
    unbound? = repo_path not in repo_paths
    missing? = not File.dir?(repo_path)

    cond do
      unbound? and missing? -> :missing_and_unbound
      unbound? -> :unbound
      missing? -> :missing_on_disk
      true -> nil
    end
  end

  defp compute_thread_repo_status(_, _), do: nil

  defp format_repo_error(:blank_path), do: "Enter a local directory path."
  defp format_repo_error(:not_a_directory), do: "That directory does not exist on disk."

  defp format_repo_error(:already_linked),
    do: "That repository is already linked to this workspace."

  defp format_repo_error(:not_found), do: "That repository is no longer bound to this workspace."

  defp format_repo_error(:last_repository),
    do: "Cannot remove the last repository from a workspace."

  defp format_repo_error(:repo_not_in_workspace),
    do: "Selected repository is not bound to this workspace."

  defp format_repo_error(:run_active),
    do: "Wait for active runs to finish before retargeting threads."

  defp format_repo_error(:linked_workspace),
    do: "Repository paths are read-only while this workspace is linked to PathGuided."

  defp format_repo_error(:cannot_retarget_general),
    do: "The #general channel is not bound to a single repository."

  defp format_repo_error(%Ecto.Changeset{} = changeset), do: format_changeset_errors(changeset)
  defp format_repo_error(other), do: "Could not update repository: #{inspect(other)}"
end
