defmodule FactoryHarnessUiWeb.DocumentSocket do
  @moduledoc false
  use Phoenix.Socket

  channel "local_doc:*", FactoryHarnessUiWeb.DocumentChannel

  @impl true
  def connect(_params, socket, %{peer_data: %{address: {127, 0, 0, 1}}}), do: {:ok, socket}
  def connect(_, _, _), do: :error

  @impl true
  def id(_), do: nil
end
