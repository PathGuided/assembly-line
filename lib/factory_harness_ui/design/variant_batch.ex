defmodule FactoryHarnessUi.Design.VariantBatch do
  use Ecto.Schema

  schema "design_variant_batches" do
    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace
    belongs_to :thread, FactoryHarnessUi.Threads.Thread
    field :package_key, :string
    field :screen_rel, :string
    field :base_sha256, :string
    field :directions, {:array, :string}
    field :custom_direction, :string
    field :explore_boldly, :boolean
    field :requested_count, :integer
    has_many :variants, FactoryHarnessUi.Design.ScreenVariant, foreign_key: :batch_id
    timestamps(type: :utc_datetime)
  end
end
