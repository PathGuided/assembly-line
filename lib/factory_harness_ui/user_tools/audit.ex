defmodule FactoryHarnessUi.UserTools.Audit do
  @moduledoc """
  Local-only audit ledger for user tool invocations (`tool_invocations`).

  Records tool slug, tier, capability class (`read_only` / `write`), caller,
  status, duration, and byte size — NEVER plaintext secrets or raw credentials.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias FactoryHarnessUi.Repo
  alias FactoryHarnessUi.Threads.Thread
  alias FactoryHarnessUi.Workspaces.Workspace

  schema "tool_invocations" do
    field :tool_slug, :string
    field :tier, :string
    field :side_effects, :string
    field :caller, :string, default: "dry_run"
    field :status, :string
    field :duration_ms, :integer, default: 0
    field :response_bytes, :integer, default: 0
    field :error_reason, :string

    belongs_to :workspace, Workspace
    belongs_to :thread, Thread

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [
      :workspace_id,
      :thread_id,
      :tool_slug,
      :tier,
      :side_effects,
      :caller,
      :status,
      :duration_ms,
      :response_bytes,
      :error_reason
    ])
    |> validate_required([:workspace_id, :tool_slug, :tier, :side_effects, :caller, :status])
    |> foreign_key_constraint(:workspace_id)
  end

  @doc "Records one tool invocation audit entry."
  @spec record(map()) :: {:ok, %__MODULE__{}} | {:error, Ecto.Changeset.t()}
  def record(attrs) when is_map(attrs) do
    attrs =
      Map.update(attrs, :error_reason, nil, fn
        nil -> nil
        val -> val |> to_string() |> String.slice(0, 200)
      end)

    %__MODULE__{}
    |> changeset(attrs)
    |> Repo.insert()
  end

  @doc "Lists recent invocations for a workspace (optionally filtered by `:tool_slug`)."
  @spec list_recent(integer(), keyword()) :: [%__MODULE__{}]
  def list_recent(workspace_id, opts \\ []) when is_integer(workspace_id) do
    limit = Keyword.get(opts, :limit, 25)
    tool_slug = Keyword.get(opts, :tool_slug)

    query =
      from i in __MODULE__,
        where: i.workspace_id == ^workspace_id,
        order_by: [desc: i.inserted_at, desc: i.id],
        limit: ^limit

    query =
      if is_binary(tool_slug) and tool_slug != "",
        do: where(query, [i], i.tool_slug == ^tool_slug),
        else: query

    Repo.all(query)
  end
end
