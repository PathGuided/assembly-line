defmodule FactoryHarnessUi.Sync.Upload do
  @moduledoc false
  use Ecto.Schema

  @primary_key false
  schema "sync_uploads" do
    field :workspace_id, :integer, primary_key: true
    field :key_epoch, :integer
    field :object_key, :string
    field :ciphertext, :binary
    field :through_id, :integer
  end
end
