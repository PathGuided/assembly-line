defmodule FactoryHarnessUi.ModelPreferencesTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.ModelPreferences
  alias FactoryHarnessUiWeb.ThreadLive.ModelComponents

  test "canonical keys" do
    assert ModelPreferences.key("claude:opus") == {:ok, "claude:opus"}

    assert ModelPreferences.key("pi:openrouter/meta/muse-ember-1.1") ==
             {:ok, "meta/muse-ember-1.1"}

    assert ModelPreferences.key("openrouter-meta/meta/muse-ember-1.1") ==
             {:ok, "meta/muse-ember-1.1"}

    assert ModelPreferences.key("meta/muse-ember-1.1") == {:ok, "meta/muse-ember-1.1"}
    assert ModelPreferences.key("acme/model:free") == {:ok, "acme/model:free"}

    assert ModelPreferences.key("__other_workhorse__") == {:error, :invalid_model}
    assert ModelPreferences.key("pi") == {:error, :invalid_model}
    assert ModelPreferences.key("") == {:error, :invalid_model}
    assert ModelPreferences.key(nil) == {:error, :invalid_model}
    assert ModelPreferences.key(123) == {:error, :invalid_model}
  end

  test "star, repeat, unstar, repeat" do
    ModelPreferences.subscribe()
    assert ModelPreferences.list() == []

    assert {:ok, "claude:opus"} = ModelPreferences.star("claude:opus")
    assert_receive {:model_preferences_updated, ["claude:opus"]}
    assert ModelPreferences.list() == ["claude:opus"]

    assert {:ok, "claude:opus"} = ModelPreferences.star("claude:opus")
    refute_receive {:model_preferences_updated, _}, 50
    assert ModelPreferences.list() == ["claude:opus"]

    assert {:ok, "claude:opus"} = ModelPreferences.unstar("claude:opus")
    assert_receive {:model_preferences_updated, []}
    assert ModelPreferences.list() == []

    assert {:ok, "claude:opus"} = ModelPreferences.unstar("claude:opus")
    refute_receive {:model_preferences_updated, _}, 50
    assert ModelPreferences.list() == []
  end

  test "a direct-only star never becomes an OpenRouter planner option" do
    key = "subq/subq-savant-1.5"
    assert {:ok, ^key} = ModelPreferences.star(key)
    catalog = %{FactoryHarnessUi.ModelCatalog.default_snapshot() | pi_installed: true}

    for view <- ["preferred", "all"] do
      options =
        ModelComponents.control_options(
          :planner,
          view,
          "claude",
          catalog,
          ModelPreferences.list(),
          %{},
          ""
        )

      refute Enum.any?(options, &(&1.value == "pi:openrouter/" <> key))
    end

    assert ModelPreferences.planner_value(key) == nil
    assert ModelPreferences.planner_value("acme/custom") == "pi:openrouter/acme/custom"
  end

  test "a missing planner CLI stays unavailable even if starred" do
    catalog = %{harnesses: %{"codex" => %{installed: false, models: []}}}

    assert %{available?: false, reason: :not_installed} =
             ModelComponents.availability(:planner, "codex:gpt-5", catalog)

    assert ModelComponents.default_control_view(:planner, ["codex:gpt-5"], catalog) == "all"
  end

  test "invalid star stores nothing" do
    assert {:error, :invalid_model} = ModelPreferences.star("__other_workhorse__")
    assert ModelPreferences.list() == []
  end
end
