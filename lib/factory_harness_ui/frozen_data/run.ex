defmodule FactoryHarnessUi.FrozenData.Run do
  @moduledoc """
  Tracks an ephemeral seeded database lease (`sqlite_clone` or rootless `podman`
  PostgreSQL container) booted from an immutable Frozen Data revision.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.Workspaces.Workspace

  @statuses ~w(starting ready stopping stopped failed)
  @engines ~w(sqlite_clone podman)
  @owner_kinds ~w(manual verification qa spec_run verify)

  schema "frozen_data_runs" do
    field :dataset_id, :string
    field :revision, :string
    field :format, :string
    field :engine, :string
    field :container_id, :string
    field :work_dir, :string
    field :host_port, :integer
    field :database_url_redacted, :string
    field :owner_kind, :string, default: "manual"
    field :owner_id, :string
    field :status, :string, default: "starting"
    field :started_at, :utc_datetime
    field :expires_at, :utc_datetime
    field :stopped_at, :utc_datetime
    field :error_message, :string

    belongs_to :workspace, Workspace

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def engines, do: @engines
  def owner_kinds, do: @owner_kinds

  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :workspace_id,
      :dataset_id,
      :revision,
      :format,
      :engine,
      :container_id,
      :work_dir,
      :host_port,
      :database_url_redacted,
      :owner_kind,
      :owner_id,
      :status,
      :started_at,
      :expires_at,
      :stopped_at,
      :error_message
    ])
    |> validate_required([:workspace_id, :dataset_id, :revision, :format, :engine, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:engine, @engines)
    |> validate_inclusion(:owner_kind, @owner_kinds)
  end
end
