defmodule FactoryHarnessUiWeb.PageController do
  use FactoryHarnessUiWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
