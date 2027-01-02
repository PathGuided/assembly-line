defmodule FactoryHarnessUi.ReasoningTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Reasoning

  defp catalog(codex_models, default_model \\ nil) do
    %{
      harnesses: %{
        "claude" => %{installed: true, models: [], default_model: nil},
        "codex" => %{installed: true, models: codex_models, default_model: default_model},
        "agy" => %{installed: true, models: [], default_model: nil}
      },
      pi_installed: true
    }
  end

  test "known levels are ordered lowest first" do
    assert Reasoning.levels() == ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
  end

  test "clamp examples" do
    assert Reasoning.clamp("max", {:selectable, ["low", "medium", "high"]}) == "high"
    assert Reasoning.clamp("low", {:selectable, ["medium", "high"]}) == "medium"
    assert Reasoning.clamp("medium", {:selectable, ["low", "high"]}) == "low"
    assert Reasoning.clamp("high", {:fixed, "medium"}) == nil
    assert Reasoning.clamp("high", :unknown) == "high"
    assert Reasoning.clamp(nil, {:selectable, ["low"]}) == nil
  end

  test "planner on claude has fixed selectable levels" do
    assert Reasoning.support(:planner, "claude:opus", %{}) ==
             {:selectable, ["low", "medium", "high", "xhigh", "max"]}
  end

  test "planner on codex depends on catalog levels" do
    two = catalog([%{id: "gpt-x", label: "GPT X", reasoning_levels: ["low", "high", "bogus"]}])
    one = catalog([%{id: "gpt-x", label: "GPT X", reasoning_levels: ["medium"]}])
    none = catalog([%{id: "gpt-x", label: "GPT X", reasoning_levels: []}])

    assert Reasoning.support(:planner, "codex:gpt-x", two) == {:selectable, ["low", "high"]}
    assert Reasoning.support(:planner, "codex:gpt-x", one) == {:fixed, "medium"}
    assert Reasoning.support(:planner, "codex:gpt-x", none) == :unknown
    assert Reasoning.support(:planner, "codex:missing", two) == :unknown
  end

  test "bare codex uses default_model when present" do
    found =
      catalog(
        [%{id: "gpt-x", label: "GPT X", reasoning_levels: ["low", "medium"]}],
        %{id: "gpt-x", label: "GPT X"}
      )

    missing = catalog([], %{id: "gpt-x", label: "GPT X"})

    assert Reasoning.support(:planner, "codex", found) == {:selectable, ["low", "medium"]}
    assert Reasoning.support(:planner, "codex", missing) == :unknown
  end

  test "planner on agy has selectable effort levels" do
    assert Reasoning.support(:planner, "agy:gemini-2.5-high", %{}) ==
             {:selectable, ["none", "low", "medium", "high", "xhigh", "max"]}

    assert Reasoning.support(:planner, "agy:gemini-2.5-pro", %{}) ==
             {:selectable, ["none", "low", "medium", "high", "xhigh", "max"]}
  end

  test "builder and reviewer use Models.standard reasoning levels" do
    assert Reasoning.support(:builder, "meta/muse-ember-1.1", %{}) ==
             {:selectable, ["minimal", "low", "medium", "high", "max"]}

    assert Reasoning.support(:reviewer, "subq/subq-savant-1.5", %{}) ==
             {:selectable, ["minimal", "low", "medium", "high", "max"]}
  end

  test "planner on pi has selectable thinking levels and unknown builder model stays unknown" do
    assert Reasoning.support(:planner, "pi:openrouter/acme/model", %{}) ==
             {:selectable, ["none", "minimal", "low", "medium", "high", "xhigh", "max"]}

    assert Reasoning.support(:builder, "acme/model", %{}) == :unknown
  end
end
