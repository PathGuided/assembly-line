defmodule FactoryHarnessUi.Runtime.InferenceLease do
  @moduledoc """
  Per-run opaque lease registry for the local Inference Proxy.

  Instead of handing raw inference API keys (such as `OPENROUTER_API_KEY`) into
  `factory-harness` child processes, `RunServer` mints a short-lived opaque lease
  token (`fhl_<random>`) scoped to one run and one provider. Only the SHA-256
  digest of the token is stored in ETS and persisted on the `Run` row (so
  `:detached` runs survive server restarts without persisting raw credentials).

  Revocation is immediate on run completion, cancellation, error, or expiry.
  """

  use GenServer

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{Models, Repo, Secret, Threads}
  alias FactoryHarnessUi.Threads.Run

  @table :factory_harness_ui_inference_leases
  @token_prefix "fhl_"
  @default_ttl_seconds 8 * 3600
  @sweep_interval_ms 60_000

  @type lease_meta :: %{
          run_id: integer() | nil,
          workspace_id: integer() | nil,
          provider: atom(),
          allowed_models: [String.t()],
          expires_at: DateTime.t(),
          cred_opts: keyword(),
          upstream_url: String.t() | nil
        }

  @type issued_lease :: %{
          token: String.t(),
          token_hash: String.t(),
          expires_at: DateTime.t()
        }

  # --- Public API ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Issues a new opaque per-run lease token and stores only its SHA-256 hash in ETS.

  Options:
  - `:run_id` (integer)
  - `:workspace_id` (integer)
  - `:provider` (atom, default `:openrouter`)
  - `:allowed_models` (list of strings, default `[]` meaning any model allowed)
  - `:ttl_seconds` (positive integer, default 8 hours)
  - `:cred_opts` (keyword list passed to `Credentials.get_secret/2`)
  - `:upstream_url` (optional upstream base URL override for tests)
  """
  @spec issue(keyword()) :: {:ok, issued_lease()}
  def issue(opts \\ []) do
    ensure_table()

    ttl = Keyword.get(opts, :ttl_seconds, @default_ttl_seconds)
    expires_at = DateTime.utc_now() |> DateTime.add(ttl, :second) |> DateTime.truncate(:second)

    token = @token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    token_hash = Secret.sha256_hex(token)

    meta = %{
      run_id: Keyword.get(opts, :run_id),
      workspace_id: Keyword.get(opts, :workspace_id),
      provider: Keyword.get(opts, :provider, :openrouter),
      allowed_models: normalize_models(Keyword.get(opts, :allowed_models, [])),
      expires_at: expires_at,
      cred_opts: Keyword.get(opts, :cred_opts, []),
      upstream_url: Keyword.get(opts, :upstream_url)
    }

    :ets.insert(@table, {token_hash, meta})
    {:ok, %{token: token, token_hash: token_hash, expires_at: expires_at}}
  end

  @doc """
  Rehydrates a persisted lease hash (from `runs.inference_lease_hash`) back into
  ETS after a server restart so live `:detached` runs continue authenticating.
  """
  @spec rehydrate(Run.t(), keyword()) :: :ok | :skip
  def rehydrate(run, opts \\ [])

  def rehydrate(%Run{inference_lease_hash: hash, inference_lease_expires_at: expires_at} = run, opts)
      when is_binary(hash) and hash != "" do
    ensure_table()

    now = DateTime.utc_now()

    if match?(%DateTime{}, expires_at) and DateTime.compare(expires_at, now) == :gt do
      run = Repo.preload(run, :thread)

      allowed_models =
        [run.builder_model, run.reviewer_model]
        |> normalize_models()
        |> Enum.map(&Models.harness_id/1)
        |> Enum.uniq()

      meta = %{
        run_id: run.id,
        workspace_id: run.thread && run.thread.workspace_id,
        provider: Keyword.get(opts, :provider, :openrouter),
        allowed_models: allowed_models,
        expires_at: expires_at,
        cred_opts: Keyword.get(opts, :cred_opts, []),
        upstream_url: Keyword.get(opts, :upstream_url)
      }

      :ets.insert(@table, {hash, meta})
      :ok
    else
      :skip
    end
  end

  def rehydrate(_, _), do: :skip

  @doc """
  Verifies a Bearer lease token in constant time against active leases.
  Falls back to checking active DB runs if the server restarted before explicit
  rehydration completed.
  """
  @spec verify(String.t() | nil) :: {:ok, lease_meta()} | {:error, :unauthorized | :expired}
  def verify(token) when is_binary(token) do
    trimmed = String.trim(token)

    if String.starts_with?(trimmed, @token_prefix) and byte_size(trimmed) >= 24 do
      ensure_table()
      hash = Secret.sha256_hex(trimmed)

      case :ets.lookup(@table, hash) do
        [{^hash, meta}] ->
          validate_expiry(hash, meta)

        [] ->
          verify_from_db(hash)
      end
    else
      {:error, :unauthorized}
    end
  end

  def verify(_), do: {:error, :unauthorized}

  @doc "Checks whether a requested model ID is permitted under the lease."
  @spec model_allowed?(lease_meta(), String.t() | nil) :: boolean()
  def model_allowed?(%{allowed_models: []}, _model), do: true
  def model_allowed?(%{allowed_models: allowed}, model) when is_binary(model) do
    normalized = String.trim(model)
    normalized != "" and normalized in allowed
  end

  def model_allowed?(_, _), do: false

  @doc "Revokes all active leases for `run_id` in ETS (and optionally clears DB fields)."
  @spec revoke_run(integer() | nil, keyword()) :: :ok
  def revoke_run(run_id, opts \\ [])

  def revoke_run(nil, _opts), do: :ok

  def revoke_run(run_id, opts) when is_integer(run_id) do
    if :ets.whereis(@table) != :undefined do
      :ets.tab2list(@table)
      |> Enum.each(fn
        {hash, %{run_id: ^run_id}} -> :ets.delete(@table, hash)
        _ -> :ok
      end)
    end

    if Keyword.get(opts, :clear_db, true) do
      clear_db_lease(run_id)
    end

    :ok
  end

  @doc "Revokes one lease directly by raw token or SHA-256 hash."
  @spec revoke_token(String.t()) :: :ok
  def revoke_token(token_or_hash) when is_binary(token_or_hash) do
    if :ets.whereis(@table) != :undefined do
      hash =
        if String.starts_with?(token_or_hash, @token_prefix),
          do: Secret.sha256_hex(token_or_hash),
          else: token_or_hash

      :ets.delete(@table, hash)
    end

    :ok
  end

  @doc "Returns count of active leases in ETS (metadata only, for diagnostics/tests)."
  @spec active_count() :: non_neg_integer()
  def active_count do
    case :ets.whereis(@table) do
      :undefined -> 0
      tid -> :ets.info(tid, :size)
    end
  end

  @doc "Clears all ETS entries (intended for tests)."
  @spec clear_all() :: :ok
  def clear_all do
    if :ets.whereis(@table) != :undefined do
      :ets.delete_all_objects(@table)
    end

    :ok
  end

  @doc "Returns whether `token` looks like an opaque lease token."
  @spec lease_token?(term()) :: boolean()
  def lease_token?(token) when is_binary(token), do: String.starts_with?(token, @token_prefix)
  def lease_token?(_), do: false

  # --- GenServer callbacks ---

  @impl true
  def init(_opts) do
    ensure_table()
    schedule_sweep()
    {:ok, %{}}
  end

  @impl true
  def handle_info(:sweep_expired, state) do
    sweep_expired()
    schedule_sweep()
    {:noreply, state}
  end

  # --- Internals ---

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
        rescue
          ArgumentError -> @table
        end

      tid ->
        tid
    end
  end

  defp validate_expiry(hash, %{expires_at: expires_at} = meta) do
    if DateTime.compare(expires_at, DateTime.utc_now()) == :gt do
      {:ok, meta}
    else
      :ets.delete(@table, hash)
      {:error, :expired}
    end
  end

  defp verify_from_db(hash) do
    run =
      from(r in Run,
        where:
          r.inference_lease_hash == ^hash and
            r.status in ["starting", "working", "waiting_decision"],
        preload: [:thread],
        limit: 1
      )
      |> Repo.one()

    case run do
      %Run{} = found ->
        case rehydrate(found) do
          :ok ->
            case :ets.lookup(@table, hash) do
              [{^hash, meta}] -> validate_expiry(hash, meta)
              [] -> {:error, :unauthorized}
            end

          :skip ->
            {:error, :expired}
        end

      nil ->
        {:error, :unauthorized}
    end
  rescue
    _ -> {:error, :unauthorized}
  end

  defp clear_db_lease(run_id) do
    case Threads.get_run(run_id) do
      %Run{} = run ->
        _ =
          Threads.update_run(run, %{
            inference_lease_hash: nil,
            inference_lease_expires_at: nil
          })

        :ok

      nil ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp sweep_expired do
    if :ets.whereis(@table) != :undefined do
      now = DateTime.utc_now()

      :ets.tab2list(@table)
      |> Enum.each(fn
        {hash, %{expires_at: expires_at}} ->
          if DateTime.compare(expires_at, now) != :gt do
            :ets.delete(@table, hash)
          end

        _ ->
          :ok
      end)
    end
  end

  defp schedule_sweep do
    Process.send_after(self(), :sweep_expired, @sweep_interval_ms)
  end

  defp normalize_models(models) when is_list(models) do
    models
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp normalize_models(_), do: []
end
