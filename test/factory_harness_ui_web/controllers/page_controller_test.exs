defmodule FactoryHarnessUiWeb.PageControllerTest do
  use FactoryHarnessUiWeb.ConnCase

  test "GET / renders Factory Harness onboarding empty state", %{conn: conn} do
    conn = get(conn, ~p"/")
    body = html_response(conn, 200)
    assert body =~ "Factory Harness"
    assert body =~ "Create your first workspace"
  end
end
