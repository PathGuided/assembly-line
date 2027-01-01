defmodule FactoryHarnessUi.FrozenData.Settings do
  @moduledoc """
  Per-workspace Frozen Data root configuration and optional default fixture ref.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.FrozenData.Canonical
  alias FactoryHarnessUi.Workspaces.Workspace

  schema "workspace_frozen_data_settings" do
    field :root_path, :string
    field :default_dataset_ref, :string

    belongs_to :workspace, Workspace

    timestamps(type: :utc_datetime)
  end

  def changeset(settings, attrs) do
    settings
    |> cast(attrs, [:workspace_id, :root_path, :default_dataset_ref])
    |> validate_required([:workspace_id])
    |> validate_ref(:default_dataset_ref)
    |> unique_constraint(:workspace_id)
  end

  defp validate_ref(cs, field) do
    validate_change(cs, field, fn _, value ->
      if is_nil(value) or value == "" or match?({:ok, _}, Canonical.parse_ref(value)) do
        []
      else
        [{field, "must be a valid frozen:<dataset-id>@<16-hex> reference"}]
      end
    end)
  end
end
