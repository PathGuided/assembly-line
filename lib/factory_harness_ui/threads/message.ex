defmodule FactoryHarnessUi.Threads.Message do
  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(user planner builder reviewer system)
  @kinds ~w(chat spec_card progress decision result pr error verification action_proposal)

  schema "messages" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :actor_user_id, :string
    field :actor_avatar_url, :string
    field :author_profile_id, :string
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
    if persisted?(message) do
      # Attribution is immutable: updates ignore author_profile_id entirely,
      # including nil, another ID or invalid input, and retain the stored value.
      message
      |> cast(attrs, [
        :thread_id,
        :role,
        :author,
        :kind,
        :body,
        :metadata,
        :edited_at,
        :deleted_at
      ])
      |> validate_required([:thread_id, :role, :author, :kind])
      |> validate_inclusion(:role, @roles)
      |> validate_inclusion(:kind, @kinds)
      |> foreign_key_constraint(:thread_id)
    else
      insert_changeset(message, attrs)
    end
  end

  defp insert_changeset(message, attrs) do
    {supplied?, supplied} = supplied_attribution(attrs)
    role = attribution_role(attrs)

    {cast_attrs, attribution_error?} =
      cond do
        not supplied? or is_nil(supplied) ->
          {attrs, false}

        canonical_profile_id?(supplied) and role == "user" ->
          {attrs, false}

        true ->
          {drop_attribution(attrs), true}
      end

    changeset =
      message
      |> cast(cast_attrs, [
        :thread_id,
        :role,
        :author,
        :kind,
        :body,
        :metadata,
        :edited_at,
        :deleted_at,
        :author_profile_id
      ])
      |> validate_required([:thread_id, :role, :author, :kind])
      |> validate_inclusion(:role, @roles)
      |> validate_inclusion(:kind, @kinds)
      |> foreign_key_constraint(:thread_id)

    if attribution_error? do
      add_error(changeset, :author_profile_id, "is invalid")
    else
      changeset
    end
  end

  defp persisted?(message) do
    not is_nil(Map.get(message, :id)) or
      match?(%Ecto.Schema.Metadata{state: :loaded}, Map.get(message, :__meta__))
  end

  defp supplied_attribution(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "author_profile_id") ->
        {true, attrs["author_profile_id"]}

      Map.has_key?(attrs, :author_profile_id) ->
        {true, attrs[:author_profile_id]}

      true ->
        {false, nil}
    end
  end

  defp supplied_attribution(_attrs), do: {false, nil}

  defp drop_attribution(attrs) when is_map(attrs) do
    attrs
    |> Map.delete("author_profile_id")
    |> Map.delete(:author_profile_id)
  end

  defp attribution_role(attrs) when is_map(attrs) do
    value = attrs["role"] || attrs[:role]

    cond do
      is_binary(value) -> value
      is_atom(value) and not is_nil(value) -> Atom.to_string(value)
      true -> nil
    end
  end

  defp attribution_role(_attrs), do: nil

  defp canonical_profile_id?(value) when is_binary(value) do
    Regex.match?(
      ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/,
      value
    )
  end

  defp canonical_profile_id?(_value), do: false
end
