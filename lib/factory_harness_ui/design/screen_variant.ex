defmodule FactoryHarnessUi.Design.ScreenVariant do
  use Ecto.Schema

  schema "design_screen_variants" do
    belongs_to :batch, FactoryHarnessUi.Design.VariantBatch
    field :slot, :string
    field :status, :string
    field :html_gzip, :binary
    field :sha256, :string
    field :added_lines, :integer
    field :removed_lines, :integer
    field :error, :string
    timestamps(type: :utc_datetime)
  end
end
