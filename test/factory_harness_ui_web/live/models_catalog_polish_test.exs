defmodule FactoryHarnessUiWeb.ModelsCatalogPolishTest do
  use FactoryHarnessUiWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{ModelPreferences, Workspaces}
  alias FactoryHarnessUiWeb.ThreadLive.ModelComponents

  defp agy_catalog do
    %{
      pi_installed: true,
      harnesses: %{
        "claude" => %{
          installed: true,
          models: [
            %{id: "opus", label: "Opus 5.6", default: true}
          ]
        },
        "codex" => %{
          installed: true,
          models: [
            %{id: "gpt-6.3-astra", label: "GPT-6.3-Astra", default: true}
          ]
        },
        "agy" => %{
          installed: true,
          models: [
            %{id: "gemini-4-neon-high", label: "Gemini Neon (High)", default: false},
            %{id: "gemini-4-neon-xhigh", label: "Gemini Neon (XHigh)", default: false},
            %{id: "gemini-4-neon-medium", label: "Gemini Neon (Medium)", default: false},
            %{id: "gemini-4-neon-low", label: "Gemini Neon (Low)", default: false},
            %{id: "gemini-pro-orchestrator-neon", label: "Orchestrator (Neon)", default: false}
          ]
        }
      },
      remote: %{},
      registered_providers: %{}
    }
  end

  test "groups level variants into one row, includes Antigravity in provider filters, and prefers agy variants with browser empty value" do
    rows = ModelComponents.workspace_models_list(agy_catalog(), [], [])

    chips = ModelComponents.build_provider_chips(rows)
    assert {"claude", "Claude Code (1)"} in chips
    assert {"codex", "Codex (1)"} in chips
    assert {"agy", "Antigravity (2)"} in chips
    assert Enum.any?(chips, fn {id, _} -> id == "openrouter" end)
    assert Enum.any?(chips, fn {id, _} -> id == "opencode_go" end)

    agy_only =
      rows
      |> ModelComponents.filter_rows("", "agy")
      |> ModelComponents.group_catalog_rows()

    assert length(agy_only) == 2

    neon = Enum.find(agy_only, &(&1.label == "Gemini Neon"))
    assert neon.grouped? == true
    assert Enum.map(neon.variants, & &1.level_label) == ["Low", "Med", "High", "XHigh"]

    assert Enum.map(neon.variants, & &1.value) == [
             "agy:gemini-4-neon-low",
             "agy:gemini-4-neon-medium",
             "agy:gemini-4-neon-high",
             "agy:gemini-4-neon-xhigh"
           ]

    assert neon.reasoning_range == "Low–XHigh"

    orchestrator = Enum.find(agy_only, &(&1.label == "Orchestrator (Neon)"))
    assert orchestrator.grouped? == false
  end

  test "LiveView prefers Antigravity Gemini Neon (High) even when browser button sends empty value param",
       %{conn: conn} do
    {:ok, ws} =
      Workspaces.create_workspace(%{name: "Models Polish WS", repo_paths: ["/tmp/models-polish"]})

    {:ok, view, _html} = live(conn, ~p"/models?workspace_id=#{ws.id}")
    render_async(view)

    send(view.pid, {:model_catalog_updated, agy_catalog()})
    view |> element("#models-tab-catalog") |> render_click()

    # Provider filter bar includes Antigravity
    assert has_element?(view, "#models-filter-bar button[phx-value-filter='agy']")
    view |> element("#models-filter-bar button[phx-value-filter='agy']") |> render_click()

    # Grouped row exposes variant buttons using phx-value-model (not phx-value-value)
    assert has_element?(
             view,
             "button[data-variant-key='agy:gemini-4-neon-high'][phx-value-model='agy:gemini-4-neon-high']"
           )

    refute has_element?(view, "button[phx-click='toggle_preferred_model'][phx-value-value]")

    # Simulate exact Phoenix LiveView browser click payload on <button> (which sets value: "")
    render_click(view, "toggle_preferred_model", %{
      "model" => "agy:gemini-4-neon-high",
      "value" => ""
    })

    assert "agy:gemini-4-neon-high" in ModelPreferences.list()
    refute render(view) =~ "That model cannot be made preferred"

    # Toggle off cleanly
    render_click(view, "toggle_preferred_model", %{
      "model" => "agy:gemini-4-neon-high",
      "value" => ""
    })

    refute "agy:gemini-4-neon-high" in ModelPreferences.list()
  end
end
