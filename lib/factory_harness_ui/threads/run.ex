defmodule FactoryHarnessUi.Threads.Run do
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(starting working waiting_decision finished blocked error cancelled)

  schema "runs" do
    field :sync_id, :string, autogenerate: {FactoryHarnessUi.Sync.Id, :generate, []}
    field :executor, :string, default: "local"
    field :owner_user_id, :string
    field :owner_device_id, :string
    field :owner_name, :string
    field :allow_team_control, :boolean, default: false
    field :trace_manifest, :map
    field :repo_path, :string
    field :checkout_dir, :string
    field :run_dir, :string
    field :builder_model, :string
    field :reviewer_model, :string
    field :builder_reasoning, :string
    field :reviewer_reasoning, :string
    field :budget_usd, :float, default: 5.0
    field :status, :string, default: "starting"
    field :cost_usd, :float, default: 0.0
    field :decision_json, :map
    field :result_json, :map
    field :steps_json, {:array, :map}
    field :error_message, :string
    field :last_event_seq, :integer, default: 0
    field :inference_lease_hash, :string
    field :inference_lease_expires_at, :utc_datetime
    field :sandbox_mode, :string
    field :egress_proxy_port, :integer

    belongs_to :thread, FactoryHarnessUi.Threads.Thread

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc false
  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :sync_id,
      :allow_team_control,
      :trace_manifest,
      :thread_id,
      :repo_path,
      :checkout_dir,
      :run_dir,
      :builder_model,
      :reviewer_model,
      :builder_reasoning,
      :reviewer_reasoning,
      :budget_usd,
      :status,
      :cost_usd,
      :decision_json,
      :result_json,
      :steps_json,
      :error_message,
      :last_event_seq,
      :inference_lease_hash,
      :inference_lease_expires_at,
      :sandbox_mode,
      :egress_proxy_port
    ])
    |> validate_required([:thread_id, :repo_path, :builder_model, :budget_usd, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:budget_usd, greater_than: 0)
    |> validate_number(:cost_usd, greater_than_or_equal_to: 0)
    |> validate_number(:last_event_seq, greater_than_or_equal_to: 0)
    |> validate_reasoning_levels()
    |> foreign_key_constraint(:thread_id)
  end

  defp validate_reasoning_levels(changeset) do
    Enum.reduce([:builder_reasoning, :reviewer_reasoning], changeset, fn field, cs ->
      case get_change(cs, field) do
        nil ->
          cs

        value ->
          case FactoryHarnessUi.Reasoning.parse_level(value) do
            {:ok, level} -> put_change(cs, field, level)
            :error -> add_error(cs, field, "is invalid")
          end
      end
    end)
  end
end
