defmodule FactoryHarnessUiWeb.PageControllerTest do
  use FactoryHarnessUiWeb.ConnCase

  test "GET / renders PathGuided Assembly Line (PAL) onboarding empty state", %{conn: conn} do
    conn = get(conn, ~p"/")
    body = html_response(conn, 200)
    assert body =~ "PathGuided Assembly Line"
    assert body =~ "(PAL)"
    assert body =~ "Create your first workspace"
  end
end
