defmodule FactoryHarnessUi.UserTools.Gateway do
  @moduledoc """
  Loopback Tool Gateway token & capability broker (ETS-backed, mirroring
  `InferenceLease`).

  Issues ephemeral per-run tokens (`fht_<random>`) storing ONLY the SHA-256
  digest in ETS alongside:
  - `workspace_id`
  - `mode` (`:read_only` for chat/planning/proactive scouts vs `:all`)
  - `max_calls` per-turn invocation budget
  - `thread_id`, `caller`, and `expires_at`

  Used uniformly by `InternalToolsController` (`/internal/tools/v1/...`),
  MCP (`claude` / `codex`), Pi (`--extension`), and Antigravity (`agy`).
  """

  use GenServer

  alias FactoryHarnessUi.{Secret, UserTools, Workspaces}
  alias FactoryHarnessUi.UserTools.Runner

  @table :factory_harness_ui_tool_gateway_tokens
  @token_prefix "fht_"
  @default_ttl_seconds 3_600
  @default_max_calls 16
  @sweep_interval_ms 60_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Issues an ephemeral capability token scoped to `workspace` and `mode`
  (`:read_only` by default).
  """
  @spec issue_token(Workspaces.Workspace.t() | integer(), keyword()) ::
          {:ok, %{token: String.t(), token_hash: String.t(), expires_at: DateTime.t()}}
  def issue_token(workspace_or_id, opts \\ []) do
    ensure_table()

    workspace_id =
      case workspace_or_id do
        %Workspaces.Workspace{id: id} -> id
        id when is_integer(id) -> id
      end

    ttl = Keyword.get(opts, :ttl_seconds, @default_ttl_seconds)
    expires_at = DateTime.utc_now() |> DateTime.add(ttl, :second) |> DateTime.truncate(:second)
    token = @token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    token_hash = Secret.sha256_hex(token)

    meta = %{
      workspace_id: workspace_id,
      mode: Keyword.get(opts, :mode, :read_only),
      thread_id: Keyword.get(opts, :thread_id),
      caller: Keyword.get(opts, :caller, "gateway"),
      max_calls: Keyword.get(opts, :max_calls, @default_max_calls),
      call_count: 0,
      tool_counts: %{},
      expires_at: expires_at,
      runner_opts: Keyword.get(opts, :runner_opts, [])
    }

    :ets.insert(@table, {token_hash, meta})
    {:ok, %{token: token, token_hash: token_hash, expires_at: expires_at}}
  end

  @doc "Immediately revokes a capability token."
  @spec revoke_token(String.t()) :: :ok
  def revoke_token(token) when is_binary(token) do
    GenServer.call(__MODULE__, {:revoke, Secret.sha256_hex(token)})
  end

  def revoke_token(_), do: :ok

  @doc "Verifies a bearer token and returns its permitted tool list."
  @spec list_tools_for_token(String.t()) :: {:ok, [map()]} | {:error, :unauthorized | :expired}
  def list_tools_for_token(token) when is_binary(token) do
    with {:ok, _hash, meta} <- verify_token(token),
         %{} = ws <- Workspaces.get_workspace(meta.workspace_id) do
      tools =
        ws
        |> UserTools.list_tools(enabled_only: true, mode: meta.mode)
        |> Enum.filter(& &1.ready?)
        |> Enum.map(fn t ->
          %{
            slug: t.slug,
            name: t.manifest.name,
            description: t.manifest.description,
            tier: t.manifest.tier,
            side_effects: t.manifest.side_effects,
            input_schema: t.manifest.input_schema
          }
        end)

      {:ok, tools}
    else
      nil -> {:error, :unauthorized}
      {:error, _} = err -> err
    end
  end

  def list_tools_for_token(_), do: {:error, :unauthorized}

  @doc "Invokes a permitted tool via a capability token, enforcing mode and call caps."
  @spec invoke_for_token(String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def invoke_for_token(token, slug, args \\ %{}, opts \\ [])

  def invoke_for_token(token, slug, args, opts)
      when is_binary(token) and is_binary(slug) and is_map(args) do
    with {:ok, hash, meta} <- verify_token(token),
         %{} = ws <- Workspaces.get_workspace(meta.workspace_id) do
      exec_opts =
        meta.runner_opts
        |> Keyword.merge(opts)
        |> Keyword.put(:reserve_call, fn manifest ->
          GenServer.call(
            __MODULE__,
            {:reserve, hash, manifest.slug, manifest.limits.max_calls_per_turn}
          )
        end)
        |> Keyword.put(:allow_write, meta.mode == :all)
        |> Keyword.put(:caller, meta.caller)
        |> Keyword.put(:thread_id, meta.thread_id)

      Runner.execute(ws, slug, args, exec_opts)
    else
      nil -> {:error, :unauthorized}
      {:error, _} = err -> err
    end
  end

  def invoke_for_token(_, _, _, _), do: {:error, :unauthorized}

  # --- GenServer ---

  @impl true
  def init(_opts) do
    ensure_table()
    schedule_sweep()
    {:ok, %{}}
  end

  # Only the reservation and revocation are serialized. Tool I/O stays in the caller.
  @impl true
  def handle_call({:revoke, hash}, _from, state) do
    :ets.delete(@table, hash)
    {:reply, :ok, state}
  end

  def handle_call({:reserve, hash, slug, limit}, _from, state) do
    result =
      with {:ok, ^hash, meta} <- lookup(hash) do
        count = Map.get(meta.tool_counts, slug, 0)

        if meta.call_count >= meta.max_calls or count >= limit do
          {:error, :call_limit_exceeded}
        else
          counts = Map.put(meta.tool_counts, slug, count + 1)

          :ets.insert(
            @table,
            {hash, %{meta | call_count: meta.call_count + 1, tool_counts: counts}}
          )

          :ok
        end
      end

    {:reply, result, state}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep_expired()
    schedule_sweep()
    {:noreply, state}
  end

  # --- Internals ---

  defp verify_token(token) when is_binary(token) do
    ensure_table()

    if String.starts_with?(token, @token_prefix) do
      lookup(Secret.sha256_hex(token))
    else
      {:error, :unauthorized}
    end
  end

  defp lookup(hash) do
    case :ets.lookup(@table, hash) do
      [{^hash, meta}] ->
        if DateTime.compare(meta.expires_at, DateTime.utc_now()) == :gt,
          do: {:ok, hash, meta},
          else: {:error, :expired}

      _ ->
        {:error, :unauthorized}
    end
  end

  defp sweep_expired do
    now = DateTime.utc_now()

    :ets.tab2list(@table)
    |> Enum.each(fn {hash, meta} ->
      if DateTime.compare(meta.expires_at, now) != :gt do
        :ets.delete(@table, hash)
      end
    end)
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_interval_ms)

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      try do
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end
end
