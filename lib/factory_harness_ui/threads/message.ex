defmodule FactoryHarnessUi.Threads.Message do
  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(user planner builder reviewer system)
  @kinds ~w(chat spec_card progress decision result pr error verification action_proposal)

  schema "messages" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :actor_user_id, :string
    field :actor_avatar_url, :string
    field :role, :string
    field :author, :string
    field :kind, :string, default: "chat"
    field :body, :string, default: ""
    field :metadata, :map, default: %{}
    field :edited_at, :utc_datetime
    field :deleted_at, :utc_datetime
    field :local_seq, :integer, read_after_writes: true

    belongs_to :thread, FactoryHarnessUi.Threads.Thread

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles
  def kinds, do: @kinds

  @doc false
  def changeset(message, attrs) do
    message
    |> cast(attrs, [:thread_id, :role, :author, :kind, :body, :metadata, :edited_at, :deleted_at])
    |> validate_required([:thread_id, :role, :author, :kind])
    |> validate_inclusion(:role, @roles)
    |> validate_inclusion(:kind, @kinds)
    |> foreign_key_constraint(:thread_id)
  end
end
