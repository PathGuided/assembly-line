defmodule FactoryHarnessUi.Workspaces.Workspace do
  use Ecto.Schema
  import Ecto.Changeset

  @default_planner "claude:opus"
  @default_builder "tencent/hy4.1-flash"
  @default_reviewer "meta/muse-ember-1.1"
  @default_budget_usd 5.0

  schema "workspaces" do
    field :cloud_workspace_id, :string
    field :cloud_user_id, :string
    field :cloud_role, :string
    field :sync_mode, :string, default: "local"
    field :last_workspace_seq, :integer, default: 0
    field :repo_bindings, :map, default: %{}
    field :org_policy, :map, default: %{}

    field :name, :string
    field :repo_paths, {:array, :string}, default: []
    field :default_conversation, :string
    field :default_conversation_reasoning, :string
    field :default_planner, :string, default: @default_planner
    field :default_builder, :string, default: @default_builder
    field :default_reviewer, :string, default: @default_reviewer
    field :default_utility, :string
    field :default_decision, :string
    field :default_vision, :string
    field :default_judgement, :string
    field :default_planner_reasoning, :string
    field :default_builder_reasoning, :string
    field :default_reviewer_reasoning, :string
    field :default_utility_reasoning, :string
    field :default_budget_usd, :float, default: @default_budget_usd

    belongs_to :default_design_system, FactoryHarnessUi.Design.DesignSystem
    field :repo_design_system_map, :map, default: %{}
    field :container_meta, :map, default: %{}
    field :vault_id, :string, autogenerate: {Ecto.UUID, :generate, []}
    field :sandbox_policy, :map, default: %{}

    has_many :threads, FactoryHarnessUi.Threads.Thread

    timestamps(type: :utc_datetime)
  end

  def default_models do
    %{
      planner: @default_planner,
      builder: @default_builder,
      reviewer: @default_reviewer
    }
  end

  @doc false
  def changeset(workspace, attrs) do
    workspace
    |> cast(attrs, [
      :name,
      :repo_paths,
      :default_conversation,
      :default_conversation_reasoning,
      :default_planner,
      :default_builder,
      :default_reviewer,
      :default_utility,
      :default_decision,
      :default_vision,
      :default_judgement,
      :default_planner_reasoning,
      :default_builder_reasoning,
      :default_reviewer_reasoning,
      :default_utility_reasoning,
      :default_budget_usd,
      :sandbox_policy
    ])
    |> validate_gateway_models([:default_utility, :default_decision, :default_vision, :default_judgement])
    |> validate_conversation_model()
    |> normalize_repo_paths()
    |> validate_required([
      :name,
      :repo_paths,
      :default_planner,
      :default_builder,
      :default_reviewer,
      :default_budget_usd
    ])
    |> validate_length(:name, min: 1, max: 120)
    |> validate_repo_paths()
    |> validate_number(:default_budget_usd, greater_than: 0)
    |> validate_planner_value(:default_planner)
    |> validate_reasoning_levels()
  end

  @doc false
  def model_defaults_changeset(workspace, attrs) do
    workspace
    |> cast(attrs, [
      :default_conversation,
      :default_conversation_reasoning,
      :default_planner,
      :default_builder,
      :default_reviewer,
      :default_utility,
      :default_decision,
      :default_vision,
      :default_judgement,
      :default_planner_reasoning,
      :default_builder_reasoning,
      :default_reviewer_reasoning,
      :default_utility_reasoning
    ])
    |> validate_gateway_models([:default_utility, :default_decision, :default_vision, :default_judgement])
    |> validate_conversation_model()
    |> validate_required([:default_planner, :default_builder, :default_reviewer])
    |> validate_planner_value(:default_planner)
    |> validate_reasoning_levels()
  end

  defp validate_gateway_models(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, cs ->
      cs
      |> update_change(field, fn
        nil ->
          nil

        value ->
          case String.trim(to_string(value)) do
            "" -> nil
            model -> model
          end
      end)
      |> validate_change(field, fn ^field, model ->
        if FactoryHarnessUi.UtilityModel.supported_model?(model),
          do: [],
          else: [{field, "is not supported"}]
      end)
    end)
  end

  defp validate_conversation_model(changeset) do
    changeset
    |> update_change(:default_conversation, fn
      nil ->
        nil

      value ->
        case String.trim(to_string(value)) do
          "" -> nil
          model -> model
        end
    end)
    |> validate_change(:default_conversation, fn :default_conversation, model ->
      if not FactoryHarnessUi.Models.decision_model?(model) and
           (FactoryHarnessUi.UtilityModel.supported_model?(model) or
              FactoryHarnessUi.PlannerSelection.validate(model) == :ok),
         do: [],
         else: [{:default_conversation, "is not supported"}]
    end)
  end

  defp validate_reasoning_levels(changeset) do
    Enum.reduce(
      [
        :default_conversation_reasoning,
        :default_planner_reasoning,
        :default_builder_reasoning,
        :default_reviewer_reasoning,
        :default_utility_reasoning
      ],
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

  defp validate_planner_value(changeset, field) do
    case get_field(changeset, field) do
      nil ->
        changeset

      value ->
        case FactoryHarnessUi.PlannerSelection.validate(value) do
          :ok -> changeset
          {:error, message} -> add_error(changeset, field, message)
        end
    end
  end

  defp normalize_repo_paths(changeset) do
    case get_field(changeset, :repo_paths) do
      paths when is_list(paths) ->
        cleaned =
          paths
          |> Enum.map(&String.trim(to_string(&1)))
          |> Enum.reject(&(&1 == ""))
          |> Enum.uniq()

        put_change(changeset, :repo_paths, cleaned)

      _ ->
        changeset
    end
  end

  defp validate_repo_paths(changeset) do
    case get_field(changeset, :repo_paths) do
      paths when is_list(paths) and paths != [] ->
        changeset

      _ ->
        add_error(changeset, :repo_paths, "must include at least one local repository path")
    end
  end
end
