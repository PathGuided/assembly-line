defmodule FactoryHarnessUi.ModelsTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Models

  test "standard/0 returns the 5 pinned workhorse models in canonical order" do
    models = Models.standard()
    assert length(models) == 5

    assert Enum.map(models, & &1.id) == [
             "tencent/hy4.1-flash",
             "deepseek/deepseek-v4.1-flash-1214",
             "mistralai/mistral-5-nano",
             "meta/muse-ember-1.1",
             "subq/subq-savant-1.5"
           ]

    assert Enum.map(models, & &1.provider_pin) == [
             "tencent/fp8",
             "pareto-inference/fp8",
             "mistral/contributor",
             "meta",
             nil
           ]

    assert Enum.map(models, & &1.badge) == ["HY", "DS", "M5", "ME", "SQ"]

    assert Enum.map(models, & &1.route) == [
             :openrouter,
             :openrouter,
             :openrouter,
             :openrouter,
             :subq
           ]
  end

  test "find/1 and provider_pin/1 match both model IDs and Pi selectors" do
    assert %{id: "tencent/hy4.1-flash", provider_pin: "tencent/fp8"} =
             Models.find("tencent/hy4.1-flash")

    assert %{id: "tencent/hy4.1-flash", provider_pin: "tencent/fp8"} =
             Models.find("openrouter-tencent/tencent/hy4.1-flash")

    assert Models.provider_pin("deepseek/deepseek-v4.1-flash-1214") == "pareto-inference/fp8"

    assert Models.provider_pin("openrouter-pareto/deepseek/deepseek-v4.1-flash-1214") ==
             "pareto-inference/fp8"

    assert Models.provider_pin("mistralai/mistral-5-nano") == "mistral/contributor"
    assert Models.provider_pin("meta/muse-ember-1.1") == "meta"
    assert Models.provider_pin("subq/subq-savant-1.5") == nil
    assert Models.provider_pin("custom/unpinned-model") == nil
    assert Models.find(nil) == nil
    assert Models.find("   ") == nil
  end

  test "select_options/1 returns all 5 standard models and preserves custom saved values" do
    default_options = Models.select_options()

    assert default_options == [
             {"HY4.1 Flash", "tencent/hy4.1-flash"},
             {"DeepSeek V4.1 Flash", "deepseek/deepseek-v4.1-flash-1214"},
             {"Mistral 5 Nano", "mistralai/mistral-5-nano"},
             {"Muse Ember 1.1", "meta/muse-ember-1.1"},
             {"SubQ Savant 1.5", "subq/subq-savant-1.5"}
           ]

    # Existing standard value is not duplicated
    assert Models.select_options("meta/muse-ember-1.1") == default_options
    assert Models.select_options("") == default_options
    assert Models.select_options(nil) == default_options

    # Custom saved model is preserved at the end
    assert Models.select_options("acme/custom-coder-2") ==
             default_options ++ [{"custom-coder-2", "acme/custom-coder-2"}]
  end

  test "display_name/1 and short_badge/1 format standard, planner, and custom models" do
    assert Models.display_name("tencent/hy4.1-flash") == "HY4.1 Flash"

    assert Models.display_name("openrouter-pareto/deepseek/deepseek-v4.1-flash-1214") ==
             "DeepSeek V4.1 Flash"

    assert Models.display_name("mistralai/mistral-5-nano") == "Mistral 5 Nano"
    assert Models.display_name("meta/muse-ember-1.1") == "Muse Ember 1.1"
    assert Models.display_name("subq/subq-savant-1.5") == "SubQ Savant 1.5"
    assert Models.display_name("custom/my-model") == "my-model"
    assert Models.display_name(nil) == "—"

    assert Models.short_badge("tencent/hy4.1-flash") == "HY"
    assert Models.short_badge("deepseek/deepseek-v4.1-flash-1214") == "DS"
    assert Models.short_badge("mistralai/mistral-5-nano") == "M5"
    assert Models.short_badge("meta/muse-ember-1.1") == "ME"
    assert Models.short_badge("subq/subq-savant-1.5") == "SQ"
    assert Models.short_badge("claude") == "CC"
    assert Models.short_badge("codex") == "CX"
    assert Models.short_badge("agy") == "AG"
    assert Models.short_badge("custom/alpha-beta") == "AB"
  end
end
