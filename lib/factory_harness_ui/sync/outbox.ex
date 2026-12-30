defmodule FactoryHarnessUi.Sync.Outbox do
  @moduledoc false
  use Ecto.Schema

  schema "sync_outbox" do
    field :event_id, :string
    field :hlc, :string
    field :kind, :string
    field :entity_sync_id, :string
    field :payload_json, :map
    field :status, :string, default: "pending"
    field :attempts, :integer, default: 0
    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
