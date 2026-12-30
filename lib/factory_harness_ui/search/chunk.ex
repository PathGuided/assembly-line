defmodule FactoryHarnessUi.Search.Chunk do
  use Ecto.Schema

  schema "search_chunks" do
    field :source_type, :string
    field :source_key, :string, default: ""
    field :position, :integer
    field :content, :string
    field :source_hash, :string
    field :source_updated_at, :utc_datetime
    field :embedding, :binary
    field :embedding_model, :string

    belongs_to :thread, FactoryHarnessUi.Threads.Thread
  end
end
