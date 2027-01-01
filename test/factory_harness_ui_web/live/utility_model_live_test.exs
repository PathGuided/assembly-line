defmodule FactoryHarnessUiWeb.UtilityModelLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{Credentials, Models, SpecFiles, Threads, Workspaces}

  defmodule StubRuntime do
    use Agent

    def start_link(owner) do
      Agent.start_link(fn -> %{owner: owner, diff: ""} end, name: __MODULE__)
    end

    def run_active?(_thread_id), do: false
    def planner_active?(_thread_id), do: false
    def checkout_info(_thread, _run \\ nil), do: nil
    def sync_pr_status(_thread), do: {:ok, :unchanged}
    def format_error(reason), do: inspect(reason)

    def set_diff(diff), do: Agent.update(__MODULE__, &%{&1 | diff: diff})

    def draft_summary(run), do: diff_summary(run)

    def diff_summary(_run) do
      path = Agent.get(__MODULE__, & &1.diff)
      files = if path == "", do: [], else: [%{path: path, additions: 1, deletions: 0}]
      {:ok, %{files: files, raw: "+private patch content"}}
    end

    def open_pr(_thread, run, opts) do
      send(Agent.get(__MODULE__, & &1.owner), {:open_pr, run.id, opts})
      {:ok, %{url: "https://example.test/pull/1", number: 1}}
    end
  end

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "fh_ui_utility_live_#{System.unique_integer([:positive])}")

    repo_dir = Path.join(tmp_root, "repo")
    File.mkdir_p!(repo_dir)
    on_exit(fn -> File.rm_rf!(tmp_root) end)

    cred_opts = [
      credential_store: {:local_file, Path.join(tmp_root, "credentials.json")},
      pi_auth_path: Path.join(tmp_root, "missing-auth.json"),
      pi_models_path: Path.join(tmp_root, "missing-models.json"),
      get_env: fn _ -> nil end
    ]

    owner = self()

    http_fun = fn _url, _headers, payload, _opts ->
      send(owner, {:completion, self(), payload})

      receive do
        {:reply, content} ->
          choice = %{"finish_reason" => "stop", "message" => %{"content" => content}}
          {:ok, 200, %{"choices" => [choice]}}
      after
        5_000 -> {:error, :timeout}
      end
    end

    for {key, value} <- [
          runtime_module: StubRuntime,
          state_dir: Path.join(tmp_root, "state"),
          credentials_opts: cred_opts,
          utility_http_fun: http_fun
        ] do
      previous = Application.fetch_env(:factory_harness_ui, key)

      on_exit(fn ->
        case previous do
          :error -> Application.delete_env(:factory_harness_ui, key)
          {:ok, old} -> Application.put_env(:factory_harness_ui, key, old)
        end
      end)

      Application.put_env(:factory_harness_ui, key, value)
    end

    {:ok, workspace} =
      Workspaces.create_workspace(%{name: "Harbor Utility", repo_paths: [repo_dir]})

    %{workspace: workspace, cred_opts: cred_opts}
  end

  defp put_openrouter_key!(cred_opts) do
    assert {:ok, _} = Credentials.put_key(:openrouter, "test-utility-key", cred_opts)
  end

  defp user_prompt(payload) do
    Enum.find(payload["messages"], &(&1["role"] == "user"))["content"]
  end

  defp complete(view, pid, content) do
    send(pid, {:reply, content})
    render_async(view, 1_000)
  end

  # mix test --only utility_workspace test/factory_harness_ui_web/live/utility_model_live_test.exs
  @tag :utility_workspace
  test "saves utility model and reasoning only to the workspace in the URL", %{
    conn: conn,
    workspace: first
  } do
    {:ok, second} =
      Workspaces.create_workspace(%{name: "Second workspace", repo_paths: first.repo_paths})

    {:ok, view, _} = live(conn, ~p"/models?workspace_id=#{second.id}")
    model = "deepseek/deepseek-v4.1-flash-1214"

    view |> element("#models-system-roles-toggle") |> render_click()
    view |> element("#models-role-change-utility") |> render_click()

    view
    |> element("#models-picker-drawer button[phx-click='pick_role_model'][phx-value-model='#{model}']")
    |> render_click()

    view |> element("#models-role-reasoning-utility-low") |> render_click()

    updated = Workspaces.get_workspace!(second.id)
    assert updated.default_utility == model
    assert updated.default_utility_reasoning == "low"
    unchanged = Workspaces.get_workspace!(first.id)
    assert unchanged.default_utility == first.default_utility
    assert unchanged.default_utility_reasoning == first.default_utility_reasoning
  end

  describe "linked handoff" do
    setup %{conn: conn, workspace: ws} do
      {:ok, source} =
        Threads.create_thread(ws, %{thread_type: "research", title: "Webhook audit"})

      {:ok, _} =
        Threads.create_message(source, %{
          role: "user",
          author: "You",
          kind: "chat",
          body: "Investigate webhook retry storms."
        })

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{source.id}")
      %{view: view, source: source}
    end

    # mix test --only utility_selection test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_selection
    test "waits for an explicit request and sends only selected notes", ctx do
      %{view: view, source: source} = ctx
      put_openrouter_key!(ctx.cred_opts)
      {:ok, _} = SpecFiles.write_file(source, "findings.md", "Add exponential backoff.")
      {:ok, _} = SpecFiles.write_file(source, "scratch.md", "Private scratch notes.")

      open_handoff(view)
      select_findings(view)
      render_async(view, 1_000)
      refute_received {:completion, _, _}

      generate(view)
      assert_receive {:completion, pid, payload}, 1_000
      assert payload["model"] == Models.default_utility_model()
      prompt = user_prompt(payload)
      assert prompt =~ "Add exponential backoff."
      refute prompt =~ "Private scratch notes."
      complete(view, pid, "Use exponential backoff.")

      generate(view)
      assert_receive {:completion, next_pid, _}, 1_000
      complete(view, next_pid, "Cap backoff at five retries.")
      linked = submit_handoff(view, source)
      assert Threads.handoff_brief(linked) =~ "Cap backoff at five retries."
      assert {:error, :enoent} = SpecFiles.read_file(linked, "scratch.md")
    end

    # mix test --only utility_snapshot test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_snapshot
    test "a model change in another tab does not reroute an open handoff", ctx do
      put_openrouter_key!(ctx.cred_opts)
      open_handoff(ctx.view)

      {:ok, _} =
        Workspaces.set_role_default(ctx.workspace, :utility, %{model: "mistralai/mistral-5-nano"})

      render(ctx.view)
      generate(ctx.view)
      assert_receive {:completion, pid, payload}, 1_000
      assert payload["model"] == Models.default_utility_model()
      complete(ctx.view, pid, "First draft.")
      render_click(ctx.view, "close_handoff_modal", %{})
      open_handoff(ctx.view)
      generate(ctx.view)
      assert_receive {:completion, pid, payload}, 1_000
      assert payload["model"] == "mistralai/mistral-5-nano"
      complete(ctx.view, pid, "New draft.")
    end

    # mix test --only utility_inflight test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_inflight
    test "ignores an in-flight reply after a note is deselected", ctx do
      %{view: view, source: source} = ctx
      pid = request_with_notes(ctx)
      select_findings(view)
      complete(view, pid, "Use the excluded scratch note.")

      brief = view |> submit_handoff(source) |> Threads.handoff_brief()
      refute brief =~ "Use the excluded scratch note."
      assert brief =~ "Investigate webhook retry storms."
    end

    # mix test --only utility_generated test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_generated
    test "removes a generated brief when its source note is deselected", ctx do
      %{view: view, source: source} = ctx
      pid = request_with_notes(ctx)
      complete(view, pid, "Use the excluded scratch note.")
      select_findings(view)
      # A second change may arrive before the client receives the reset.
      render_change(view, "handoff_form_change", %{
        "_target" => ["handoff", "selected_artifacts"],
        "handoff" => %{
          "title" => "New spec",
          "selected_artifacts" => [],
          "summary" => "Use the excluded scratch note."
        }
      })

      brief = view |> submit_handoff(source) |> Threads.handoff_brief()
      refute brief =~ "Use the excluded scratch note."
      assert brief =~ "Investigate webhook retry storms."
    end

    # mix test --only utility_pending test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_pending
    test "a stale Apply event cannot restore a deselected note over manual edits", ctx do
      %{view: view, source: source} = ctx
      pid = request_with_notes(ctx)
      edit_handoff(view, summary: "Keep my edited brief.")
      complete(view, pid, "Use the excluded scratch note.")
      select_findings(view)
      render_click(view, "apply_handoff_synthesis", %{})

      brief = view |> submit_handoff(source) |> Threads.handoff_brief()
      assert brief =~ "Keep my edited brief."
      refute brief =~ "Use the excluded scratch note."
    end

    # mix test --only utility_title test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_title
    test "title-only changes preserve the new title and accept the generated brief", ctx do
      %{view: view, source: source} = ctx
      put_openrouter_key!(ctx.cred_opts)
      open_handoff(view)
      generate(view)
      assert_receive {:completion, pid, _}, 1_000
      edit_handoff(view, title: "Bounded retries")
      complete(view, pid, "Cap retries at five.")

      linked = submit_handoff(view, source)
      assert linked.title == "Bounded retries"
      assert Threads.handoff_brief(linked) == "Cap retries at five."
    end

    # mix test --only utility_apply test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_apply
    test "explicit Apply replaces a brief edited during synthesis", ctx do
      %{view: view, source: source} = ctx
      put_openrouter_key!(ctx.cred_opts)
      open_handoff(view)
      generate(view)
      assert_receive {:completion, pid, _}, 1_000
      edit_handoff(view, summary: "My edited brief.")
      complete(view, pid, "Use jittered retries.")

      view |> element("[phx-click='apply_handoff_synthesis']") |> render_click()
      linked = submit_handoff(view, source)
      assert Threads.handoff_brief(linked) == "Use jittered retries."
    end

    # mix test --only utility_retry test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_retry
    test "retry after missing credentials preserves the manual brief until Apply", ctx do
      %{view: view, source: source} = ctx
      open_handoff(view)
      generate(view)
      render_async(view, 1_000)
      refute_received {:completion, _, _}

      edit_handoff(view, summary: "My edited brief.")
      put_openrouter_key!(ctx.cred_opts)
      generate(view)
      assert_receive {:completion, pid, _}, 1_000
      complete(view, pid, "Use jittered retries.")

      linked = submit_handoff(view, source)
      assert Threads.handoff_brief(linked) == "My edited brief."
    end
  end

  defp open_handoff(view), do: view |> element("#research-create-spec-btn") |> render_click()

  defp generate(view) do
    view |> element("[phx-click='regenerate_handoff_summary']") |> render_click()
  end

  defp request_with_notes(%{source: source, view: view, cred_opts: opts}) do
    put_openrouter_key!(opts)
    {:ok, _} = SpecFiles.write_file(source, "findings.md", "Add exponential backoff.")
    {:ok, _} = SpecFiles.write_file(source, "scratch.md", "Private scratch notes.")
    open_handoff(view)
    generate(view)
    assert_receive {:completion, pid, payload}, 1_000
    assert user_prompt(payload) =~ "Private scratch notes."
    pid
  end

  defp select_findings(view), do: edit_handoff(view, selected_artifacts: ["note:findings.md"])

  defp edit_handoff(view, changes) do
    view |> form("#handoff-modal-form", handoff: changes) |> render_change()
  end

  defp submit_handoff(view, source) do
    view |> form("#handoff-modal-form") |> render_submit()
    [linked] = Threads.list_spawned_threads(source.id)
    linked
  end

  describe "PR copy" do
    setup %{conn: conn, workspace: ws} do
      start_supervised!({StubRuntime, self()})
      {:ok, thread} = Threads.create_thread(ws, %{title: "Rate limit headers", status: "review"})
      {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Rate limit headers\n")

      {:ok, run} =
        Threads.create_run(thread, %{
          status: "finished",
          result_json: %{"outcome" => "finished", "report" => "Added rate limit headers."}
        })

      {:ok, _} =
        Threads.create_message(thread, %{
          role: "system",
          author: "Builder",
          kind: "result",
          body: "Run finished cleanly.",
          metadata: %{"run_id" => run.id, "outcome" => "finished"}
        })

      {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")
      %{view: view, run_id: run.id}
    end

    # mix test --only utility_diff test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_diff
    test "drafts from the current checkout even when the same run has a cached diff", ctx do
      view = ctx.view
      put_openrouter_key!(ctx.cred_opts)
      StubRuntime.set_diff("old_file.ex")
      render_click(view, "open_diff", %{})
      StubRuntime.set_diff("current_file.ex")

      open_pr_form(view)
      draft_pr(view)
      assert_receive {:completion, pid, payload}, 1_000
      prompt = user_prompt(payload)
      assert prompt =~ "current_file.ex"
      refute prompt =~ "old_file.ex"
      refute prompt =~ "private patch content"
      complete(view, pid, Jason.encode!(%{title: "Add rate limits", body: "Inform clients."}))

      opts = submit_pr(view, ctx.run_id)
      assert opts[:title] == "Add rate limits"
      assert opts[:body] == "Inform clients."
    end

    # mix test --only utility_pr_edits test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_pr_edits
    test "manual title and body edits survive a late PR draft", ctx do
      view = ctx.view
      put_openrouter_key!(ctx.cred_opts)
      open_pr_form(view)
      draft_pr(view)
      assert_receive {:completion, pid, _}, 1_000

      view
      |> form("#open-pr-form", pr: [title: "Manual title", body: "Manual body"])
      |> render_change()

      complete(view, pid, Jason.encode!(%{title: "Model title", body: "Model body"}))
      opts = submit_pr(view, ctx.run_id)
      assert opts[:title] == "Manual title"
      assert opts[:body] == "Manual body"
    end

    # mix test --only utility_pr_title test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_pr_title
    test "draft fills the untouched body when only the title changes", ctx do
      view = ctx.view
      put_openrouter_key!(ctx.cred_opts)
      open_pr_form(view)
      draft_pr(view)
      assert_receive {:completion, pid, _}, 1_000
      view |> form("#open-pr-form", pr: [title: "Manual title"]) |> render_change()

      complete(view, pid, Jason.encode!(%{title: "Model title", body: "Model body"}))
      opts = submit_pr(view, ctx.run_id)
      assert opts[:title] == "Manual title"
      assert opts[:body] == "Model body"
    end

    # mix test --only utility_pr_failure test/factory_harness_ui_web/live/utility_model_live_test.exs
    @tag :utility_pr_failure
    test "missing credentials leave the PR form usable for manual submission", ctx do
      view = ctx.view
      open_pr_form(view)
      draft_pr(view)
      render_async(view, 1_000)
      refute_received {:completion, _, _}

      view
      |> form("#open-pr-form", pr: [title: "Manual title", body: "Manual body"])
      |> render_change()

      opts = submit_pr(view, ctx.run_id)
      assert opts[:title] == "Manual title"
      assert opts[:body] == "Manual body"
    end
  end

  defp open_pr_form(view), do: view |> element("[phx-click='start_open_pr']") |> render_click()
  defp draft_pr(view), do: view |> element("#draft-pr-copy-btn") |> render_click()

  defp submit_pr(view, run_id) do
    view |> form("#open-pr-form") |> render_submit()
    assert_received {:open_pr, ^run_id, opts}
    opts
  end
end
