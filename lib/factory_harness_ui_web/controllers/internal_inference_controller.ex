defmodule FactoryHarnessUiWeb.InternalInferenceController do
  @moduledoc """
  Loopback-only credential-injecting inference proxy for `factory-harness`.

  `factory-harness` authenticates with a per-run opaque lease token (`fhl_...`)
  via `FACTORY_OPENROUTER_URL=http://127.0.0.1:<port>/internal/inference/v1`.
  This controller validates the lease, resolves the real provider credential on
  the host via `FactoryHarnessUi.Credentials`, injects the real `Authorization`
  header strictly on the outbound upstream request, and streams SSE responses
  back chunk-by-chunk.

  Security invariants:
  - Raw API keys never enter `factory-harness` or sandboxed child processes.
  - Only `/models/*path` (GET) and `/chat/completions` (POST) are proxied.
  - Lease tokens and real API keys are never logged or returned in error bodies.
  """

  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.{Credentials, Secret}
  alias FactoryHarnessUi.Runtime.InferenceLease

  @default_upstream_url "https://openrouter.ai/api/v1"
  @connect_timeout_ms 15_000
  @stream_idle_timeout_ms 300_000
  @models_timeout_ms 30_000

  @doc "Proxies `GET /internal/inference/v1/models/*path` (model endpoint discovery)."
  def models(conn, %{"path" => path_segments}) when is_list(path_segments) do
    with {:ok, lease} <- authorize_lease(conn),
         :ok <- validate_model_path(path_segments),
         {:ok, secret} <- resolve_provider_secret(lease) do
      upstream_url =
        upstream_base(lease) <> "/models/" <> Enum.map_join(path_segments, "/", &URI.encode_www_form/1)

      headers = upstream_headers(secret)

      case http_get(upstream_url, headers) do
        {:ok, status, resp_headers, body} ->
          conn
          |> copy_safe_headers(resp_headers)
          |> put_resp_content_type(content_type_of(resp_headers, "application/json"))
          |> send_resp(status, body)

        {:error, reason} ->
          send_proxy_error(conn, 502, "Upstream inference provider unreachable (#{reason}).")
      end
    else
      {:error, :unauthorized} ->
        send_proxy_error(conn, 401, "Invalid or missing inference lease token.")

      {:error, :expired} ->
        send_proxy_error(conn, 401, "Inference lease token expired.")

      {:error, :invalid_path} ->
        send_proxy_error(conn, 400, "Invalid model path.")

      {:error, :missing_credential} ->
        send_proxy_error(conn, 503, "Host inference credential is not configured.")
    end
  end

  @doc "Proxies `POST /internal/inference/v1/chat/completions` with live SSE streaming."
  def chat_completions(conn, params) do
    with {:ok, lease} <- authorize_lease(conn),
         :ok <- enforce_model_policy(lease, params["model"]),
         {:ok, secret} <- resolve_provider_secret(lease) do
      upstream_url = upstream_base(lease) <> "/chat/completions"
      payload = Jason.encode!(params)
      headers = upstream_headers(secret)

      stream_post(conn, upstream_url, headers, payload)
    else
      {:error, :unauthorized} ->
        send_proxy_error(conn, 401, "Invalid or missing inference lease token.")

      {:error, :expired} ->
        send_proxy_error(conn, 401, "Inference lease token expired.")

      {:error, :model_not_allowed} ->
        send_proxy_error(conn, 403, "Requested model is not authorized for this run lease.")

      {:error, :missing_credential} ->
        send_proxy_error(conn, 503, "Host inference credential is not configured.")
    end
  end

  # --- Authorization & policy ---

  defp authorize_lease(conn) do
    with :ok <- verify_loopback_non_browser(conn),
         [header | _] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(String.trim(header), ~r/\s+/, parts: 2),
         true <- String.downcase(scheme) == "bearer" do
      InferenceLease.verify(token)
    else
      {:error, :forbidden_origin} -> {:error, :unauthorized}
      _ -> {:error, :unauthorized}
    end
  end

  defp verify_loopback_non_browser(conn) do
    loopback? = conn.remote_ip in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]
    has_origin? = get_req_header(conn, "origin") != []

    if loopback? and not has_origin? do
      :ok
    else
      {:error, :forbidden_origin}
    end
  end

  defp validate_model_path([]), do: {:error, :invalid_path}

  defp validate_model_path(segments) do
    valid? =
      Enum.all?(segments, fn seg ->
        is_binary(seg) and seg != "" and seg not in [".", ".."] and
          not String.contains?(seg, ["\\", "\n", "\r", <<0>>])
      end)

    if valid?, do: :ok, else: {:error, :invalid_path}
  end

  defp enforce_model_policy(lease, model) do
    if InferenceLease.model_allowed?(lease, model) do
      :ok
    else
      {:error, :model_not_allowed}
    end
  end

  defp resolve_provider_secret(%{provider: provider, cred_opts: cred_opts}) do
    case Credentials.get_secret(provider, cred_opts) do
      {:ok, %Secret{} = secret, _source} -> {:ok, secret}
      :error -> {:error, :missing_credential}
    end
  end

  defp upstream_base(%{upstream_url: url}) when is_binary(url) and url != "" do
    String.trim_trailing(url, "/")
  end

  defp upstream_base(_) do
    Application.get_env(:factory_harness_ui, :inference_upstream_url, @default_upstream_url)
    |> String.trim_trailing("/")
  end

  defp upstream_headers(%Secret{} = secret) do
    [
      {~c"authorization", String.to_charlist("Bearer " <> Secret.expose(secret))},
      {~c"accept", ~c"text/event-stream, application/json"}
    ]
  end

  # --- HTTP transport (supports test stub + real :httpc streaming) ---

  defp http_get(url, headers) do
    case Application.get_env(:factory_harness_ui, :inference_proxy_http_get) do
      fun when is_function(fun, 2) ->
        fun.(url, headers)

      _ ->
        http_opts = build_http_opts(url, @models_timeout_ms)

        case :httpc.request(:get, {String.to_charlist(url), headers}, http_opts, body_format: :binary) do
          {:ok, {{_, status, _}, resp_headers, body}} ->
            {:ok, status, resp_headers, body}

          {:error, reason} ->
            {:error, sanitize_transport_error(reason)}
        end
    end
  end

  defp stream_post(conn, url, headers, payload) do
    case Application.get_env(:factory_harness_ui, :inference_proxy_http_stream) do
      fun when is_function(fun, 4) ->
        fun.(conn, url, headers, payload)

      _ ->
        http_opts = build_http_opts(url, @stream_idle_timeout_ms)
        req = {String.to_charlist(url), headers, ~c"application/json", payload}

        case :httpc.request(
               :post,
               req,
               http_opts,
               sync: false,
               stream: :self,
               body_format: :binary
             ) do
          {:ok, request_id} ->
            pump_stream(conn, request_id, nil)

          {:error, reason} ->
            send_proxy_error(conn, 502, "Upstream inference provider unreachable (#{sanitize_transport_error(reason)}).")
        end
    end
  end

  defp pump_stream(conn, request_id, started_conn) do
    receive do
      {:http, {^request_id, :stream_start, resp_headers}} ->
        chunked_conn =
          conn
          |> copy_safe_headers(resp_headers)
          |> put_resp_content_type(content_type_of(resp_headers, "text/event-stream"))
          |> send_chunked(200)

        pump_stream(conn, request_id, chunked_conn)

      {:http, {^request_id, :stream, chunk}} ->
        active_conn =
          started_conn ||
            (conn
             |> put_resp_content_type("text/event-stream")
             |> send_chunked(200))

        case Plug.Conn.chunk(active_conn, chunk) do
          {:ok, next_conn} ->
            pump_stream(conn, request_id, next_conn)

          {:error, _closed} ->
            _ = :httpc.cancel_request(request_id)
            active_conn
        end

      {:http, {^request_id, :stream_end, _resp_headers}} ->
        started_conn || send_resp(conn, 200, "")

      {:http, {^request_id, {{_, status, _}, resp_headers, body}}} ->
        # Non-200 responses from :httpc arrive as a single complete response message
        conn
        |> copy_safe_headers(resp_headers)
        |> put_resp_content_type(content_type_of(resp_headers, "application/json"))
        |> send_resp(status, body)

      {:http, {^request_id, {:error, reason}}} ->
        if started_conn do
          started_conn
        else
          send_proxy_error(
            conn,
            502,
            "Upstream inference stream failed (#{sanitize_transport_error(reason)})."
          )
        end
    after
      @stream_idle_timeout_ms ->
        _ = :httpc.cancel_request(request_id)

        if started_conn do
          started_conn
        else
          send_proxy_error(conn, 504, "Upstream inference provider timed out.")
        end
    end
  end

  defp build_http_opts(url, timeout_ms) do
    base = [timeout: timeout_ms, connect_timeout: @connect_timeout_ms, autoredirect: false]

    if String.starts_with?(url, "https://") do
      ssl = [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]

      Keyword.put(base, :ssl, ssl)
    else
      base
    end
  end

  defp copy_safe_headers(conn, resp_headers) when is_list(resp_headers) do
    Enum.reduce(resp_headers, conn, fn {k, v}, acc ->
      key = k |> to_string() |> String.downcase()

      if key in ["retry-after", "x-ratelimit-remaining", "x-ratelimit-reset"] do
        put_resp_header(acc, key, to_string(v))
      else
        acc
      end
    end)
  end

  defp copy_safe_headers(conn, _), do: conn

  defp content_type_of(resp_headers, fallback) when is_list(resp_headers) do
    case Enum.find(resp_headers, fn {k, _} -> k |> to_string() |> String.downcase() == "content-type" end) do
      {_, value} ->
        value
        |> to_string()
        |> String.split(";", parts: 2)
        |> List.first()
        |> String.trim()

      nil ->
        fallback
    end
  end

  defp content_type_of(_, fallback), do: fallback

  defp send_proxy_error(conn, status, message) do
    conn
    |> put_status(status)
    |> json(%{error: %{code: status, message: message}})
  end

  defp sanitize_transport_error({:failed_connect, _}), do: "connection_failed"
  defp sanitize_transport_error(:timeout), do: "timeout"
  defp sanitize_transport_error(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp sanitize_transport_error(_), do: "transport_error"
end
