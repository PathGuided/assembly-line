defmodule FactoryHarnessUi.Epics.Epic do
  @moduledoc """
  Lightweight epic label grouping related Research, Design, and Spec threads
  within a workspace alongside an optional 1-line delivery goal.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "epics" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :slug, :string
    field :title, :string
    field :goal, :string

    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace
    belongs_to :source_thread, FactoryHarnessUi.Threads.Thread
    has_many :threads, FactoryHarnessUi.Threads.Thread

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(epic, attrs) do
    epic
    |> cast(attrs, [:workspace_id, :slug, :title, :goal, :source_thread_id])
    |> normalize_text_fields()
    |> validate_required([:workspace_id, :slug, :title])
    |> validate_length(:title, min: 1, max: 140)
    |> validate_length(:goal, max: 500)
    |> validate_format(:slug, ~r/^[a-z0-9][a-z0-9-]*$/,
      message: "must contain lowercase letters, numbers, and hyphens"
    )
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:source_thread_id)
    |> unique_constraint([:workspace_id, :slug])
  end

  defp normalize_text_fields(changeset) do
    changeset
    |> trim_field(:title)
    |> trim_optional_field(:goal)
  end

  defp trim_field(changeset, field) do
    case get_change(changeset, field) do
      val when is_binary(val) -> put_change(changeset, field, String.trim(val))
      _ -> changeset
    end
  end

  defp trim_optional_field(changeset, field) do
    case get_change(changeset, field) do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        put_change(changeset, field, if(trimmed == "", do: nil, else: trimmed))

      _ ->
        changeset
    end
  end
end
