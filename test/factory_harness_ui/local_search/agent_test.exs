defmodule FactoryHarnessUi.LocalSearch.AgentTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.LocalSearch.{Agent, Runtime, Server, Settings}
  alias FactoryHarnessUi.{Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.{PlannerRunner, RunServer}

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    selected = Path.join(root, "selected")
    excluded = Path.join(root, "excluded")
    File.mkdir_p!(selected)
    File.mkdir_p!(excluded)
    {:ok, ws} = Workspaces.create_workspace(%{name: "Local", repo_paths: [selected, excluded]})

    # Provide a ready runtime without triggering the installer or any downloads.
    Process.register(self(), Settings)
    :ets.new(Settings, [:named_table, :protected])
    key = "#{ws.id}-#{DateTime.to_unix(ws.inserted_at)}"
    prefs = %{"enabled" => true, "paused" => false, "workspaces" => %{key => [selected]}}
    :ets.insert(Settings, {:preferences, prefs})
    :ets.new(Server, [:named_table, :protected])

    :ets.insert(Server, [
      {:status, :ready},
      {:url, "http://127.0.0.1:4100"},
      {:gateway, "writer-secret"},
      {:embedding, "embedding-secret"}
    ])

    previous = :persistent_term.get(Runtime, nil)
    :persistent_term.put(Runtime, root)

    on_exit(fn ->
      if previous,
        do: :persistent_term.put(Runtime, previous),
        else: :persistent_term.erase(Runtime)
    end)

    File.mkdir_p!(Path.dirname(Runtime.cli()))
    File.touch!(Runtime.cli())
    File.touch!(Runtime.bun())
    File.chmod!(Runtime.bun(), 0o700)
    %{ws: ws, selected: selected, excluded: excluded}
  end

  # mix test test/factory_harness_ui/local_search/agent_test.exs --only planner_scope
  @tag :planner_scope
  test "only the selected checkout gets a workspace reader and it stays out of argv", ctx do
    thread = %{workspace_id: ctx.ws.id, repo_path: ctx.selected}
    reader = Server.reader_env(ctx.ws)["PATHGUIDED_SEARCH_TOKEN"]

    for harness <- ~w(claude codex agy pi) do
      step = Agent.prepare(thread, harness, "Find a function")
      env = Map.new(step.env)
      assert env[~c"PATHGUIDED_SEARCH_TOKEN"] == to_charlist(reader)
      assert env[~c"FACTORY_SEARCH_REPO"] == ~c"selected"
      assert env[~c"FACTORY_SEARCH_BUN"] == to_charlist(Runtime.bun())
      assert env[~c"FACTORY_SEARCH_CLI"] == to_charlist(Runtime.cli())
      refute Enum.any?(Map.values(env), &(&1 in [~c"writer-secret", ~c"embedding-secret"]))
      refute String.contains?(Enum.join([step.prompt | step.args]), reader)

      assert %{args: [], secrets: []} =
               Agent.prepare(%{thread | repo_path: ctx.excluded}, harness, "Plan")
    end

    :ets.insert(Server, {:status, :starting})
    assert %{args: [], secrets: []} = Agent.prepare(thread, "pi", "Plan")
  end

  # mix test test/factory_harness_ui/local_search/agent_test.exs --only pi_search_secrets
  @tag :pi_search_secrets
  test "Pi gets search without a shell and neither credential reaches the transcript", ctx do
    home = ctx.tmp_dir
    executable = Path.join(home, ".local/bin/pi")
    File.mkdir_p!(Path.dirname(executable))

    File.write!(executable, """
    #!/bin/sh
    test -n "$OPENROUTER_API_KEY" && test -n "$PATHGUIDED_SEARCH_TOKEN" || exit 1
    while [ "$#" -gt 0 ] && [ "$1" != "--tools" ]; do shift; done
    case ",$2," in *,bash,*) exit 2 ;; *,local_search,*) ;; *) exit 3 ;; esac
    printf 'used %s and %s' "$OPENROUTER_API_KEY" "$PATHGUIDED_SEARCH_TOKEN"
    """)

    File.chmod!(executable, 0o700)

    {:ok, thread} =
      Threads.create_thread(ctx.ws, %{
        title: "Search",
        repo_path: ctx.selected,
        thread_type: "research",
        planner: "pi",
        spec_dir: Path.join(home, "spec")
      })

    Threads.subscribe_thread(thread.id)

    {:ok, _} =
      PlannerRunner.run(thread, "Look for code",
        home: home,
        find_executable: fn _ -> nil end,
        openrouter_key: "provider-secret"
      )

    assert_receive {:planner_status, _, :completed}, 2_000
    messages = Threads.list_messages(thread.id)
    assert Enum.any?(messages, &(&1.body == "used [REDACTED] and [REDACTED]"))

    transcript = Enum.map_join(messages, &(&1.body <> Jason.encode!(&1.metadata)))

    refute String.contains?(transcript, [
             "provider-secret",
             Server.reader_env(ctx.ws)["PATHGUIDED_SEARCH_TOKEN"]
           ])
  end

  # mix test test/factory_harness_ui/local_search/agent_test.exs --only builder_search
  @tag :builder_search
  test "run and resume scope the reader to the original repo and scrub both credentials", ctx do
    {_, 0} = System.cmd("git", ["init", "-q", "-b", "main", ctx.selected])

    {:ok, thread} =
      Threads.create_thread(ctx.ws, %{
        title: "Build",
        repo_path: ctx.selected,
        spec_dir: Path.join(ctx.tmp_dir, "spec"),
        builder: "tencent/hy4.1-flash"
      })

    {:ok, _} =
      FactoryHarnessUi.SpecFiles.write_file(thread, "spec.md", "# Build\n\nChange a file.")

    bin = Path.join(ctx.tmp_dir, "harness")

    File.write!(bin, """
    #!/bin/sh
    if [ "$2" = --help ]; then
      echo "--model --budget --local-search --detached"
      exit 0
    fi
    case " $* " in
      *" --local-search "*) ;;
      *) test -z "$PATHGUIDED_SEARCH_TOKEN$FACTORY_SEARCH_REPO" && echo "reader disabled" >&2; exit 1 ;;
    esac
    test "$FACTORY_SEARCH_REPO" = selected || exit 1
    test -f "$FACTORY_SEARCH_CLI" && test -x "$FACTORY_SEARCH_BUN" || exit 1
    test -z "$SEARCH_AUTH_SECRET$SEARCH_LOCAL_EMBEDDING_TOKEN$FACTORY_SEARCH_TOOL" || exit 1
    echo "$1 $OPENROUTER_API_KEY $PATHGUIDED_SEARCH_TOKEN" >&2
    exit 1
    """)

    File.chmod!(bin, 0o700)

    opts = [
      harness_bin: bin,
      credential_store: {:local_file, Path.join(ctx.tmp_dir, "credentials")},
      state_dir: ctx.tmp_dir,
      home: ctx.tmp_dir,
      get_env: fn _ -> "" end,
      env: [{"OPENROUTER_API_KEY", "fake-provider"}, {"SEARCH_AUTH_SECRET", "writer"}],
      poll_interval_ms: 25,
      startup_grace_ms: 100
    ]

    assert {:ok, run} = RunServer.start_run(thread, opts)
    await_run(thread)
    assert File.read!(RunServer.stderr_log_path(run.run_dir)) =~ "run [REDACTED] [REDACTED]"

    original = Server.reader_env(ctx.ws)["PATHGUIDED_SEARCH_TOKEN"]
    :ets.insert(Server, {:gateway, "another-writer-secret"})
    rotated = Server.reader_env(ctx.ws)["PATHGUIDED_SEARCH_TOKEN"]

    assert {:ok, _} =
             RunServer.resume_run(
               %{thread | repo_path: ctx.excluded},
               Threads.get_run!(run.id),
               [detached: false] ++ opts
             )

    await_run(thread)
    resumed = Threads.get_run!(run.id)
    assert resumed.error_message =~ "resume [REDACTED] [REDACTED]"

    refute String.contains?(:erlang.term_to_binary({resumed, Threads.list_messages(thread.id)}), [
             original,
             rotated,
             "fake-provider"
           ])

    # The compatibility fallback for unrecognized help must never grant a reader.
    assert {:ok, _} = RunServer.resume_run(thread, resumed, [supported_flags: :all] ++ opts)
    await_run(thread)
    assert Threads.get_run!(run.id).error_message =~ "reader disabled"
    assert %{args: [], secrets: []} = Agent.builder(%{thread | repo_path: ctx.excluded}, true)
  end

  defp await_run(thread) do
    for {pid, _} <- Registry.lookup(FactoryHarnessUi.RunRegistry, {:run, thread.id}) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 3_000
    end
  end
end
