defmodule FactoryHarnessUi.Threads.Thread do
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draft planning working waiting_decision review blocked pr_open merged closed)
  @thread_types ~w(spec research design general)

  schema "threads" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :repo_alias, :string
    field :spec_rel_path, :string
    field :slug, :string
    field :title, :string
    field :thread_type, :string, default: "spec"
    field :pinned, :boolean, default: false
    field :repo_path, :string
    field :spec_dir, :string
    field :design_package_path, :string
    field :conversation_model, :string
    field :conversation_reasoning, :string
    field :planner, :string, default: "claude:opus"
    field :builder, :string, default: "tencent/hy4.1-flash"
    field :reviewer, :string, default: "meta/muse-ember-1.1"
    field :planner_reasoning, :string
    field :builder_reasoning, :string
    field :reviewer_reasoning, :string
    field :status, :string, default: "draft"
    field :archived_at, :utc_datetime
    field :last_read_at, :utc_datetime
    field :alert_cleared_at, :utc_datetime
    field :alert_revision, :string, default: "0"
    field :pr_url, :string
    field :pr_number, :integer

    belongs_to :workspace, FactoryHarnessUi.Workspaces.Workspace
    belongs_to :design_system, FactoryHarnessUi.Design.DesignSystem
    belongs_to :epic, FactoryHarnessUi.Epics.Epic
    belongs_to :source_thread, __MODULE__
    has_many :spawned_threads, __MODULE__, foreign_key: :source_thread_id
    has_many :messages, FactoryHarnessUi.Threads.Message
    has_many :runs, FactoryHarnessUi.Threads.Run

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def thread_types, do: @thread_types

  @doc false
  def changeset(thread, attrs) do
    thread
    |> cast(attrs, [
      :workspace_id,
      :epic_id,
      :slug,
      :title,
      :thread_type,
      :pinned,
      :repo_path,
      :spec_dir,
      :source_thread_id,
      :design_package_path,
      :design_system_id,
      :conversation_model,
      :conversation_reasoning,
      :planner,
      :builder,
      :reviewer,
      :planner_reasoning,
      :builder_reasoning,
      :reviewer_reasoning,
      :status,
      :archived_at,
      :last_read_at,
      :pr_url,
      :pr_number
    ])
    |> normalize_design_package_path()
    |> validate_required([
      :workspace_id,
      :slug,
      :title,
      :thread_type,
      :spec_dir,
      :planner,
      :builder,
      :reviewer,
      :status
    ])
    |> validate_repo_path_unless_general()
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:thread_type, @thread_types)
    |> validate_format(:slug, ~r/^[a-z0-9][a-z0-9-]*$/,
      message: "must contain lowercase letters, numbers, and hyphens"
    )
    |> validate_not_self_source()
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:epic_id)
    |> foreign_key_constraint(:design_system_id)
    |> prepare_changes(&validate_workspace(&1, :epic_id, FactoryHarnessUi.Epics.Epic))
    |> prepare_changes(
      &validate_workspace(&1, :design_system_id, FactoryHarnessUi.Design.DesignSystem)
    )
    |> foreign_key_constraint(:source_thread_id)
    |> unique_constraint([:workspace_id, :slug])
    |> validate_planner_value()
    |> validate_reasoning_levels()
  end

  defp validate_workspace(changeset, field, schema) do
    id = get_field(changeset, field)

    if id && (changed?(changeset, field) or changed?(changeset, :workspace_id)) do
      workspace_id = get_field(changeset, :workspace_id)

      case changeset.repo.get(schema, id) do
        %{workspace_id: ^workspace_id} -> changeset
        _ -> add_error(changeset, field, "must belong to the thread's workspace")
      end
    else
      changeset
    end
  end

  defp normalize_design_package_path(changeset) do
    case get_change(changeset, :design_package_path) do
      nil ->
        changeset

      value when is_binary(value) ->
        trimmed = String.trim(value)
        put_change(changeset, :design_package_path, if(trimmed == "", do: nil, else: trimmed))

      _ ->
        changeset
    end
  end

  defp validate_repo_path_unless_general(changeset) do
    if get_field(changeset, :thread_type) == "general" do
      if is_nil(get_field(changeset, :repo_path)),
        do: put_change(changeset, :repo_path, ""),
        else: changeset
    else
      validate_required(changeset, [:repo_path])
    end
  end

  defp validate_not_self_source(changeset) do
    id = get_field(changeset, :id)
    source_id = get_field(changeset, :source_thread_id)

    if is_integer(id) and id == source_id do
      add_error(changeset, :source_thread_id, "cannot reference itself")
    else
      changeset
    end
  end

  defp validate_reasoning_levels(changeset) do
    Enum.reduce(
      [:conversation_reasoning, :planner_reasoning, :builder_reasoning, :reviewer_reasoning],
      changeset,
      fn field, cs ->
        case get_change(cs, field) do
          nil ->
            cs

          value ->
            case FactoryHarnessUi.Reasoning.parse_level(value) do
              {:ok, level} -> put_change(cs, field, level)
              :error -> add_error(cs, field, "is invalid")
            end
        end
      end
    )
  end

  defp validate_planner_value(changeset) do
    case get_field(changeset, :planner) do
      nil ->
        changeset

      value ->
        case FactoryHarnessUi.PlannerSelection.validate(value) do
          :ok -> changeset
          {:error, message} -> add_error(changeset, :planner, message)
        end
    end
  end
end
