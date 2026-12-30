defmodule FactoryHarnessUi.Sync.Reaction do
  @moduledoc false
  use Ecto.Schema

  schema "message_reactions" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :message_sync_id, :string
    field :actor_user_id, :string
    field :actor_name, :string
    field :emoji, :string
    timestamps(type: :utc_datetime)
  end
end
