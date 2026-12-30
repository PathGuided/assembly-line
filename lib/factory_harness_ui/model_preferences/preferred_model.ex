defmodule FactoryHarnessUi.ModelPreferences.PreferredModel do
  use Ecto.Schema
  import Ecto.Changeset

  schema "preferred_models" do
    field :model_key, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(preferred_model, attrs) do
    preferred_model
    |> cast(attrs, [:model_key])
    |> validate_required([:model_key])
    |> unique_constraint(:model_key)
  end
end
