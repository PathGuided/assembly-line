defmodule FactoryHarnessUi.LocalSearch.Server do
  @moduledoc "Owns the loopback search process and per-boot credentials."
  use GenServer
  require Logger
  alias FactoryHarnessUi.LocalSearch.{Identity, Runtime, Settings}
  alias FactoryHarnessUi.RuntimeConfig

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def status, do: lookup(:status) || :disabled
  def endpoint, do: lookup(:endpoint)
  def auth_secret, do: lookup(:secret)

  def client_env do
    %{"PATHGUIDED_SEARCH_URL" => lookup(:url), "PATHGUIDED_SEARCH_TOKEN" => lookup(:gateway)}
  end

  def reader_env(workspace) do
    id = Identity.workspace_id(workspace)

    %{
      "PATHGUIDED_SEARCH_URL" => lookup(:url),
      "PATHGUIDED_SEARCH_TOKEN" => reader_token(id),
      "PATHGUIDED_SEARCH_LOCAL_WORKSPACE" => id
    }
  end

  def shell_env(id) do
    :ready = status()
    workspace = FactoryHarnessUi.Workspaces.get_workspace!(id)
    for {key, value} <- reader_env(workspace), do: IO.puts("export #{key}='#{value}'")
    :ok
  end

  def authorized?(%{remote_ip: {127, 0, 0, 1}} = conn, key) do
    with ["Bearer " <> supplied] <- Plug.Conn.get_req_header(conn, "authorization"),
         expected when is_binary(expected) <- token(key) do
      Plug.Crypto.secure_compare(supplied, expected)
    else
      _ -> false
    end
  end

  def authorized?(_, _), do: false
  defp token({:reader, id}), do: reader_token(id)
  defp token(key) when key in [:gateway, :embedding], do: lookup(key)

  defp reader_token(id) do
    if secret = lookup(:gateway),
      do: :crypto.mac(:hmac, :sha256, secret, id) |> Base.url_encode64(padding: false)
  end

  defp lookup(key) do
    :ets.lookup_element(__MODULE__, key, 2)
  rescue
    ArgumentError -> nil
  end

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    {:ok, _} = Application.ensure_all_started(:inets)
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])

    for key <- [:secret, :gateway, :embedding] do
      :ets.insert(
        __MODULE__,
        {key, Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)}
      )
    end

    :ets.insert(
      __MODULE__,
      {:url, "http://127.0.0.1:#{FactoryHarnessUiWeb.Endpoint.config(:http)[:port]}"}
    )

    send(self(), :launch)
    {:ok, nil}
  end

  @impl true
  def handle_info(:launch, nil) do
    :ets.insert(__MODULE__, {:status, :starting})
    port = launch()
    Process.send_after(self(), {:health, port, 0}, 100)
    {:noreply, port}
  rescue
    _ -> retry()
  end

  def handle_info({:health, port, attempt}, port) do
    cond do
      healthy?() ->
        :ets.insert(__MODULE__, {:status, :ready})
        Settings.notify_change()
        {:noreply, port}

      attempt >= 60 ->
        stop_child(port)
        retry()

      true ->
        Process.send_after(self(), {:health, port, attempt + 1}, 250)
        {:noreply, port}
    end
  end

  def handle_info({port, {:exit_status, _}}, port), do: retry()
  def handle_info({:EXIT, port, _}, port), do: retry()
  def handle_info(_, port), do: {:noreply, port}

  defp retry do
    Logger.warning("Local search unavailable. Retry installation in Search settings.")

    :ets.insert(__MODULE__, {:status, :unavailable})
    Settings.notify_change()
    Process.send_after(self(), :launch, 5000)
    {:noreply, nil}
  end

  defp launch do
    dir = Runtime.directory()
    root = Application.fetch_env!(:factory_harness_ui, :state_dir)
    data = RuntimeConfig.ensure_state_dir!(Path.join(root, "local-search/data"))
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, number} = :inet.port(socket)
    :gen_tcp.close(socket)
    :ets.insert(__MODULE__, {:endpoint, "http://127.0.0.1:#{number}"})

    env = %{
      "SEARCH_HOST" => "127.0.0.1",
      "SEARCH_PORT" => to_string(number),
      "SEARCH_DATA_ROOT" => data,
      "SEARCH_SUPERVISED" => "1",
      "SEARCH_AUTH_SECRET" => auth_secret(),
      "SEARCH_EMBEDDING_PROFILE" => "local-bge-small",
      "SEARCH_LOCAL_EMBEDDING_URL" => lookup(:url) <> "/internal/embeddings",
      "SEARCH_LOCAL_EMBEDDING_TOKEN" => lookup(:embedding),
      "SEARCH_DRAIN_TIMEOUT_MS" => "3000"
    }

    Port.open({:spawn_executable, Runtime.bun()}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      cd: dir,
      env: port_env(env),
      args: ["--no-install", "--no-env-file", "src/main.ts"]
    ])
  end

  def port_env(env) do
    unset =
      for key <- Map.keys(System.get_env()),
          key not in ~w(PATH HOME TMPDIR LANG),
          not Map.has_key?(env, key),
          do: {to_charlist(key), false}

    set = for {key, value} <- env, do: {to_charlist(key), to_charlist(value)}

    set ++ unset
  end

  defp healthy? do
    request = {String.to_charlist(endpoint() <> "/health"), []}

    case :httpc.request(:get, request, [timeout: 500, autoredirect: false], []) do
      {:ok, {{_, 200, _}, headers, _}} -> {~c"x-search-embedding-dimensions", ~c"384"} in headers
      _ -> false
    end
  end

  @impl true
  def terminate(_, port), do: stop_child(port)

  defp stop_child(port) when is_port(port) do
    if {:os_pid, pid} = Port.info(port, :os_pid) do
      System.cmd("kill", ["-TERM", Integer.to_string(pid)], stderr_to_stdout: true)

      receive do
        {^port, {:exit_status, _}} -> :ok
      after
        4000 -> if Port.info(port), do: Port.close(port)
      end
    end
  end

  defp stop_child(_), do: :ok
end
