defmodule FactoryHarnessUi.RuntimeContractTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Runtime
  alias FactoryHarnessUi.Threads.{Run, Thread}

  test "supervision tree starts PubSub, RunRegistry, and RunSupervisor" do
    assert is_pid(Process.whereis(FactoryHarnessUi.PubSub))
    assert is_pid(Process.whereis(FactoryHarnessUi.RunRegistry))
    assert is_pid(Process.whereis(FactoryHarnessUi.RunSupervisor))
  end

  test "runtime facade exposes implemented contract functions with safe validation" do
    thread = %Thread{id: 999_999, workspace_id: 999_999}
    run = %Run{id: 999_999, thread_id: 999_999}

    assert Runtime.run_active?(999_999) == false
    assert Runtime.planner_active?(999_999) == false
    assert {:error, :invalid_thread} = Runtime.run_planner(thread, "Draft spec")
    assert {:error, :not_running} = Runtime.cancel_planner(999_999)
    assert {:error, :invalid_thread} = Runtime.start_run(thread, [])
    assert {:error, :not_running} = Runtime.send_command(999_999, %{"type" => "abort"})
    assert {:error, :checkout_not_found} = Runtime.diff_summary(run)
    assert {:error, :checkout_not_found} = Runtime.open_pr(thread, run, [])
  end
end
