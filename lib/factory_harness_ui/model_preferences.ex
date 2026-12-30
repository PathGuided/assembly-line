defmodule FactoryHarnessUi.ModelPreferences do
  @moduledoc """
  Shared preferred (starred) models and canonical model keys.
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.ModelPreferences.PreferredModel
  alias FactoryHarnessUi.{Models, PlannerSelection, Repo}

  @pubsub FactoryHarnessUi.PubSub
  @topic "model_preferences"

  def subscribe do
    Phoenix.PubSub.subscribe(@pubsub, @topic)
  end

  def list do
    PreferredModel
    |> order_by([p], asc: p.id)
    |> select([p], p.model_key)
    |> Repo.all()
  end

  def key(value) do
    cond do
      not is_binary(value) ->
        {:error, :invalid_model}

      value == PlannerSelection.other_workhorse_sentinel() ->
        {:error, :invalid_model}

      String.trim(value) == "" ->
        {:error, :invalid_model}

      true ->
        case PlannerSelection.parse(value) do
          {:error, _} ->
            {:error, :invalid_model}

          {:ok, %{harness: harness}} when harness in ["claude", "codex", "agy"] ->
            case PlannerSelection.validate(value) do
              :ok -> {:ok, value}
              _ -> {:error, :invalid_model}
            end

          {:ok, _selection} ->
            workhorse_key(value)
        end
    end
  end

  defp workhorse_key(value) do
    stripped =
      value
      |> String.replace_prefix("pi:", "")
      |> String.replace_prefix("openrouter/", "")

    canonical = Models.harness_id(stripped)

    case PlannerSelection.workhorse_value(canonical) do
      {:ok, _stored} ->
        if is_binary(canonical), do: {:ok, canonical}, else: {:error, :invalid_model}

      {:error, _} ->
        {:error, :invalid_model}
    end
  end

  def star(value) do
    with {:ok, model_key} <- key(value) do
      case Repo.get_by(PreferredModel, model_key: model_key) do
        %PreferredModel{} ->
          {:ok, model_key}

        nil ->
          case %PreferredModel{}
               |> PreferredModel.changeset(%{model_key: model_key})
               |> Repo.insert() do
            {:ok, _row} ->
              broadcast()
              {:ok, model_key}

            {:error, changeset} ->
              case Repo.get_by(PreferredModel, model_key: model_key) do
                %PreferredModel{} -> {:ok, model_key}
                nil -> {:error, changeset}
              end
          end
      end
    end
  end

  def unstar(value) do
    with {:ok, model_key} <- key(value) do
      {count, _} =
        PreferredModel
        |> where([p], p.model_key == ^model_key)
        |> Repo.delete_all()

      if count > 0, do: broadcast()
      {:ok, model_key}
    end
  end

  defp broadcast do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:model_preferences_updated, list()})
  end

  @doc "Converts a starred key to a planner choice, skipping direct-only models."
  def planner_value(model_key) when is_binary(model_key) do
    cond do
      cli_key?(model_key) -> model_key
      Models.harness_supported?(model_key) -> "pi:openrouter/" <> model_key
      true -> nil
    end
  end

  def cli_key?(model_key) when is_binary(model_key) do
    case PlannerSelection.parse(model_key) do
      {:ok, %{harness: harness}} when harness in ["claude", "codex", "agy"] -> true
      _ -> false
    end
  end

  def cli_key?(_), do: false
end
