defmodule FactoryHarnessUi.CloudAuth do
  @moduledoc "Desktop browser sign-in and secure, device-scoped PathGuided sessions."
  use GenServer

  alias FactoryHarnessUi.Credentials

  @credential :pathguided_desktop
  @topic "pathguided:account"
  @pending_ttl 600
  @callback_path "/auth/callback"

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, @topic)
  def account, do: GenServer.call(__MODULE__, :account)
  def identity, do: GenServer.call(__MODULE__, :identity)

  def begin_sign_in, do: GenServer.call(__MODULE__, :begin)
  def complete(code, state), do: GenServer.call(__MODULE__, {:complete, code, state}, 30_000)
  def sign_out, do: GenServer.call(__MODULE__, :sign_out, 15_000)
  def access, do: GenServer.call(__MODULE__, :access, 30_000)
  def reload, do: GenServer.call(__MODULE__, :reload, 30_000)

  def request(method, path, token \\ nil, body \\ nil) do
    target = base_url() <> path
    headers = if token, do: [{"authorization", "Bearer " <> token}], else: []

    case http(method, target, headers, if(body, do: Jason.encode!(body))) do
      {:ok, code, contents} when code in 200..299 ->
        if contents == "", do: {:ok, %{}}, else: Jason.decode(contents)

      {:ok, code, _} ->
        {:error, {:http, code}}

      {:error, _} ->
        {:error, :offline}
    end
  end

  def http(method, url, headers, body \\ nil) do
    transport = Application.get_env(:factory_harness_ui, :cloud_http, &httpc/4)
    transport.(method, url, headers, body)
  end

  def base_url do
    Application.get_env(:factory_harness_ui, :pathguided_url, "https://pathguided.com")
  end

  @impl true
  def init(_) do
    {:ok, %{saved: read_session(), access: nil, pending: nil}}
  end

  @impl true
  def handle_call(:account, _from, state), do: {:reply, profile(state), state}

  def handle_call(:identity, _from, state) do
    identity =
      if state.saved do
        %{"account" => %{"user" => user}, "device_id" => device} = state.saved
        %{user: user, device_id: device}
      end

    {:reply, identity, state}
  end

  def handle_call(:begin, _from, state) do
    nonce = secret()
    verifier = secret()
    challenge = verifier |> then(&:crypto.hash(:sha256, &1)) |> Base.url_encode64(padding: false)
    port = FactoryHarnessUiWeb.Endpoint.config(:http) |> Keyword.fetch!(:port)
    callback = "http://127.0.0.1:#{port}#{@callback_path}"

    query =
      URI.encode_query(%{
        redirect_uri: callback,
        state: nonce,
        code_challenge: challenge,
        code_challenge_method: "S256",
        device_name: device_name()
      })

    pending = %{
      nonce: nonce,
      verifier: verifier,
      callback: callback,
      expires: now() + @pending_ttl
    }

    {:reply, {:ok, base_url() <> "/auth/desktop?" <> query}, %{state | pending: pending}}
  end

  def handle_call({:complete, code, nonce}, _from, state) do
    case state.pending do
      %{nonce: expected, expires: expires} = pending when is_binary(nonce) ->
        if expires > now() and Plug.Crypto.secure_compare(nonce, expected) do
          complete_sign_in(%{state | pending: nil}, code, pending)
        else
          {:reply, {:error, :invalid_sign_in}, state}
        end

      _ ->
        {:reply, {:error, :invalid_sign_in}, state}
    end
  end

  def handle_call(:access, _from, state) do
    {result, state} = access_session(state)
    {:reply, result, state}
  end

  def handle_call(:reload, _from, state) do
    case access_session(state) do
      {{:ok, %{token: token}}, state} ->
        case request(:get, "/api/v1/desktop/bootstrap", token) do
          {:ok, account} ->
            case save_session(%{state.saved | "account" => account}) do
              :ok ->
                state = put_in(state.saved["account"], account)
                notify(state)
                {:reply, {:ok, account}, state}

              error ->
                {:reply, error, state}
            end

          error ->
            {:reply, error, state}
        end

      {error, state} ->
        {:reply, error, state}
    end
  end

  def handle_call(:sign_out, _from, state) do
    case Credentials.delete_key(@credential) do
      :ok ->
        result = revoke(state.saved)
        signed_out = %{state | saved: nil, access: nil, pending: nil}
        notify(signed_out)
        {:reply, result, signed_out}

      error ->
        {:reply, error, state}
    end
  end

  defp complete_sign_in(state, code, pending) do
    body = %{
      grant_type: "authorization_code",
      code: code,
      code_verifier: pending.verifier,
      redirect_uri: pending.callback
    }

    with {:ok, tokens} <- request(:post, "/api/v1/desktop/token", nil, body),
         {:ok, account} <- request(:get, "/api/v1/desktop/bootstrap", tokens["access_token"]),
         saved = %{
           "account" => account,
           "refresh_token" => tokens["refresh_token"],
           "device_id" => tokens["device_id"],
           "origin" => base_url()
         },
         :ok <- save_session(saved) do
      if state.saved && state.saved["device_id"] != saved["device_id"], do: revoke(state.saved)

      state = %{
        state
        | saved: saved,
          access: access_token(tokens, saved["account"]["user"]["id"])
      }

      notify(state)
      {:reply, :ok, state}
    else
      error -> {:reply, error, state}
    end
  end

  defp access_session(%{saved: nil} = state), do: {{:error, :signed_out}, state}

  defp access_session(%{access: %{expires_at: expires} = access} = state)
       when is_integer(expires) do
    if expires > now() + 30, do: {{:ok, access}, state}, else: refresh(state)
  end

  defp access_session(state), do: refresh(state)

  defp refresh(state) do
    body = %{grant_type: "refresh_token", refresh_token: state.saved["refresh_token"]}

    case request(:post, "/api/v1/desktop/token", nil, body) do
      {:ok, tokens} ->
        saved = %{state.saved | "refresh_token" => tokens["refresh_token"]}

        case save_session(saved) do
          :ok ->
            access = access_token(tokens, saved["account"]["user"]["id"])
            {{:ok, access}, %{state | saved: saved, access: access}}

          error ->
            {error, %{state | saved: saved, access: nil}}
        end

      {:error, {:http, code}} when code in [400, 401, 403] ->
        Credentials.delete_key(@credential)
        state = %{state | saved: nil, access: nil}
        notify(state)
        {{:error, :signed_out}, state}

      error ->
        {error, state}
    end
  end

  defp revoke(nil), do: :ok

  defp revoke(%{"refresh_token" => refresh_token}) do
    case request(:post, "/api/v1/desktop/revoke", nil, %{refresh_token: refresh_token}) do
      {:ok, _} -> :ok
      {:error, _} -> {:error, :revocation_unavailable}
    end
  end

  defp read_session do
    with {:ok, contents, _} <- Credentials.get_stored_key(@credential),
         {:ok, %{"account" => %{"user" => %{"id" => _}}, "origin" => origin} = saved} <-
           Jason.decode(contents),
         true <- origin == base_url() do
      saved
    else
      _ -> nil
    end
  end

  defp save_session(saved) do
    case Credentials.put_key(@credential, Jason.encode!(saved)) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp access_token(tokens, user_id) do
    %{
      token: tokens["access_token"],
      user_id: user_id,
      expires_at: now() + tokens["expires_in"],
      device_id: tokens["device_id"]
    }
  end

  defp profile(%{saved: nil}), do: nil
  defp profile(%{saved: saved}), do: saved["account"]

  defp notify(state) do
    Phoenix.PubSub.broadcast(
      FactoryHarnessUi.PubSub,
      @topic,
      {:pathguided_account, profile(state)}
    )
  end

  defp httpc(method, url, headers, body) do
    headers =
      Enum.map(headers, fn {name, value} ->
        {String.to_charlist(name), String.to_charlist(value)}
      end)

    url = String.to_charlist(url)

    request =
      if is_binary(body) do
        {content_type, headers} =
          case List.keytake(headers, ~c"content-type", 0) do
            {{_, type}, rest} -> {type, rest}
            nil -> {~c"application/json", headers}
          end

        {url, headers, content_type, body}
      else
        {url, headers}
      end

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           method,
           request,
           [ssl: ssl, timeout: 8_000, connect_timeout: 4_000, autoredirect: false],
           body_format: :binary
         ) do
      {:ok, {{_, status, _}, _headers, response}} -> {:ok, status, response}
      {:error, _reason} -> {:error, :offline}
    end
  end

  defp device_name do
    case :inet.gethostname() do
      {:ok, name} -> name |> to_string() |> String.slice(0, 25)
      _ -> "Factory Harness"
    end
  end

  defp secret, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp now, do: System.system_time(:second)
end
