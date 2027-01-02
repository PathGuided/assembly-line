defmodule FactoryHarnessUi.ResearchTopics.SourceFetch do
  @moduledoc """
  One bounded, public-only source read for Workspace Research Topic snapshots.

  Ported from `RestoryBackend.ResearchDetail.SourceFetch`. Deliberately not a
  general HTTP client: validates an absolute HTTP/HTTPS URL, resolves A and
  AAAA exactly once, rejects the destination unless every returned address is
  publicly routable, and performs one `GET` against a validated numeric IP
  address while binding `Host` and TLS SNI/certificate verification to the
  original hostname. Redirects, proxies, cookies, credentials, retries, and
  non-identity content encodings are refused.

  Before escaping the body into decimal HTML numeric character references (so
  untrusted web content can never inject live HTML, Markdown, links, or images
  into saved notes), best-effort extracts an optional original `published_at`
  date from HTML metadata so importing older articles never reads as breaking
  news.
  """

  @max_url_bytes 2_048
  @max_headers_bytes 16_384
  @max_body_bytes 524_288
  @max_deadline_ms 5_000
  @accepted_media ~w(text/html text/plain text/markdown)
  @socket_errors [
    :invalid_url,
    :blocked_destination,
    :dns_unavailable,
    :timeout,
    :redirect_refused,
    :http_failed,
    :unsupported_media,
    :response_too_large,
    :invalid_content
  ]

  @type snapshot :: %{
          content: String.t(),
          media_type: String.t(),
          normalized_url: String.t(),
          url_sha256: String.t(),
          provenance: %{
            origin: String.t(),
            path: String.t(),
            captured_at: DateTime.t(),
            published_at: String.t() | nil
          }
        }

  @spec fetch(binary(), keyword()) :: {:ok, snapshot()} | {:error, atom()}
  def fetch(url, opts \\ [])

  def fetch(url, opts) when is_binary(url) and is_list(opts) do
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:millisecond) end)
    deadline = clock.() + deadline_ms(opts)

    with {:ok, target} <- parse_url(url),
         {:ok, addresses} <- resolve(target, deadline, clock, opts),
         {:ok, address} <- select_address(addresses),
         {:ok, response} <- request(target, address, deadline, clock, opts),
         {:ok, validated} <- validate_response(response, opts) do
      {:ok, snapshot(target, validated)}
    end
  end

  def fetch(_url, _opts), do: {:error, :invalid_url}

  # -- URL policy ------------------------------------------------------------

  defp parse_url(url) do
    with true <- byte_size(url) <= @max_url_bytes,
         true <- String.valid?(url),
         false <- String.match?(url, ~r/[\s\x00-\x1F\x7F]/),
         %URI{scheme: scheme} = uri when scheme in ["http", "https"] <- URI.parse(url),
         nil <- uri.userinfo,
         nil <- uri.fragment,
         true <- default_port?(uri),
         {:ok, host_kind} <- host_kind(uri),
         :ok <- host_policy(uri.host, host_kind) do
      path = uri_path(uri)
      query = uri.query

      {:ok,
       %{
         scheme: String.to_atom(scheme),
         host: uri.host,
         host_kind: host_kind,
         port: uri.port,
         path: path,
         target: if(is_binary(query) and query != "", do: path <> "?" <> query, else: path),
         origin: scheme <> "://" <> host_literal(uri.host, host_kind),
         host_header: host_literal(uri.host, host_kind),
         normalized_url: scheme <> "://" <> host_literal(uri.host, host_kind) <> path
       }}
    else
      {:error, :blocked_destination} -> {:error, :blocked_destination}
      _other -> {:error, :invalid_url}
    end
  end

  defp default_port?(%URI{scheme: "http", port: 80}), do: true
  defp default_port?(%URI{scheme: "https", port: 443}), do: true
  defp default_port?(_uri), do: false

  defp host_kind(%URI{host: host} = uri) when is_binary(host) do
    cond do
      not String.valid?(host) ->
        {:error, :invalid_url}

      String.contains?(host, ":") ->
        if String.starts_with?(uri.authority || "", "[") do
          case :inet.parse_ipv6_address(String.to_charlist(host)) do
            {:ok, tuple} -> {:ok, {:literal, tuple}}
            {:error, _} -> {:error, :invalid_url}
          end
        else
          {:error, :invalid_url}
        end

      String.match?(host, ~r/\A[0-9.]+\z/) ->
        case :inet.parse_ipv4_address(String.to_charlist(host)) do
          {:ok, tuple} -> {:ok, {:literal, tuple}}
          {:error, _} -> {:error, :invalid_url}
        end

      String.match?(host, ~r/\A(?:0x[0-9a-f]+|\d+)(?:\.(?:0x[0-9a-f]+|\d+))+\z/i) ->
        {:error, :invalid_url}

      true ->
        {:ok, :hostname}
    end
  end

  defp host_kind(_uri), do: {:error, :invalid_url}

  defp host_policy(host, {:literal, _tuple}) when is_binary(host), do: :ok

  defp host_policy(host, :hostname) when is_binary(host) do
    host = String.downcase(host)

    cond do
      byte_size(host) > 253 ->
        {:error, :invalid_url}

      host == "localhost" ->
        {:error, :blocked_destination}

      not String.contains?(host, ".") ->
        {:error, :blocked_destination}

      Enum.any?(
        [".local", ".localhost", ".internal", ".home.arpa", ".test", ".invalid", ".example"],
        &String.ends_with?(host, &1)
      ) ->
        {:error, :blocked_destination}

      Enum.all?(String.split(host, "."), &valid_label?/1) ->
        :ok

      true ->
        {:error, :invalid_url}
    end
  end

  defp host_policy(_host, _kind), do: {:error, :invalid_url}

  defp valid_label?(label) do
    byte_size(label) in 1..63 and
      String.match?(label, ~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/)
  end

  defp host_literal(host, {:literal, tuple}) when tuple_size(tuple) == 8, do: "[" <> host <> "]"
  defp host_literal(host, _kind), do: host

  defp uri_path(%URI{path: path}) when is_binary(path) and path != "", do: path
  defp uri_path(_uri), do: "/"

  # -- DNS and destination policy -------------------------------------------

  defp resolve(%{host_kind: {:literal, tuple}}, _deadline, _clock, _opts), do: {:ok, [tuple]}

  defp resolve(%{host: host}, deadline, clock, opts) do
    resolver = Keyword.get(opts, :resolve, &default_resolve/2)
    remaining = max(deadline - clock.(), 0)

    if remaining <= 0 do
      {:error, :timeout}
    else
      task = Task.async(fn -> resolver.(host, remaining) end)

      case Task.yield(task, remaining) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:ok, [_ | _] = addresses}} -> {:ok, addresses}
        {:ok, {:error, :timeout}} -> {:error, :timeout}
        {:ok, _other} -> {:error, :dns_unavailable}
        _other -> {:error, :timeout}
      end
    end
  end

  defp default_resolve(host, _timeout) do
    charlist = String.to_charlist(host)
    {v4, v4_error} = family(:inet, charlist)
    {v6, v6_error} = family(:inet6, charlist)
    addresses = v4 ++ v6

    cond do
      addresses != [] ->
        {:ok, addresses}

      v4_error not in [nil, :nxdomain] or v6_error not in [nil, :nxdomain] ->
        {:error, :dns_unavailable}

      true ->
        {:error, :nxdomain}
    end
  end

  defp family(family, charlist) do
    case :inet.getaddrs(charlist, family) do
      {:ok, addresses} -> {addresses, nil}
      {:error, reason} -> {[], reason}
    end
  end

  defp select_address(addresses) do
    addresses = Enum.uniq(addresses)

    if Enum.all?(addresses, &public_ip?/1),
      do: {:ok, List.first(addresses)},
      else: {:error, :blocked_destination}
  end

  defp public_ip?({a, b, c, d})
       when a in 0..255 and b in 0..255 and c in 0..255 and d in 0..255 do
    public_v4?(a, b, c, d)
  end

  defp public_ip?({_, _, _, _, _, _, _, _} = address), do: public_v6?(address)
  defp public_ip?(_other), do: false

  defp public_v4?(0, _, _, _), do: false
  defp public_v4?(10, _, _, _), do: false
  defp public_v4?(100, b, _, _) when b in 64..127, do: false
  defp public_v4?(127, _, _, _), do: false
  defp public_v4?(169, 254, _, _), do: false
  defp public_v4?(172, b, _, _) when b in 16..31, do: false
  defp public_v4?(192, 0, 0, _), do: false
  defp public_v4?(192, 0, 2, _), do: false
  defp public_v4?(192, 31, 196, _), do: false
  defp public_v4?(192, 52, 193, _), do: false
  defp public_v4?(192, 88, 99, _), do: false
  defp public_v4?(192, 168, _, _), do: false
  defp public_v4?(192, 175, 48, _), do: false
  defp public_v4?(198, b, _, _) when b in 18..19, do: false
  defp public_v4?(198, 51, 100, _), do: false
  defp public_v4?(203, 0, 113, _), do: false
  defp public_v4?(a, _, _, _) when a in 224..239, do: false
  defp public_v4?(a, _, _, _) when a in 240..255, do: false
  defp public_v4?(_a, _b, _c, _d), do: true

  defp public_v6?({0, 0, 0, 0, 0, 0, 0, 0}), do: false
  defp public_v6?({0, 0, 0, 0, 0, 0, 0, 1}), do: false
  defp public_v6?({0, 0, 0, 0, 0, 0xFFFF, _, _}), do: false
  defp public_v6?({0x0064, 0xFF9B, 0, 0, 0, 0, _, _}), do: false
  defp public_v6?({0x0100, 0, 0, 0, _, _, _, _}), do: false
  defp public_v6?({0x2001, b, _, _, _, _, _, _}) when b in 0x0000..0x01FF, do: false
  defp public_v6?({0x2001, 0x0DB8, _, _, _, _, _, _}), do: false
  defp public_v6?({0x2002, _, _, _, _, _, _, _}), do: false
  defp public_v6?({0x3FFF, b, _, _, _, _, _, _}) when b < 0x1000, do: false
  defp public_v6?({a, _, _, _, _, _, _, _}) when a in 0xFC00..0xFDFF, do: false
  defp public_v6?({a, _, _, _, _, _, _, _}) when a in 0xFE80..0xFEBF, do: false
  defp public_v6?({a, _, _, _, _, _, _, _}) when a in 0xFF00..0xFFFF, do: false
  defp public_v6?({a, _, _, _, _, _, _, _}) when a in 0x2000..0x3FFF, do: true
  defp public_v6?(_address), do: false

  # -- one bounded request ---------------------------------------------------

  defp request(target, address, deadline, clock, opts) do
    remaining = max(deadline - clock.(), 0)

    if remaining <= 0 do
      {:error, :timeout}
    else
      request = %{
        scheme: target.scheme,
        address: address,
        port: target.port,
        host: target.host,
        host_header: target.host_header,
        path: target.path,
        target: target.target,
        timeout: remaining
      }

      socket_request(request, opts)
    end
  end

  defp socket_request(request, opts) do
    http_get = Keyword.get(opts, :http_get, &default_http_get/1)

    try do
      case http_get.(request) do
        {:ok, %{status: status, headers: headers, body: body}}
        when is_integer(status) and is_list(headers) and is_binary(body) ->
          {:ok, %{status: status, headers: normalize_headers(headers), body: body}}

        {:error, reason} when reason in @socket_errors ->
          {:error, reason}

        {:error, _reason} ->
          {:error, :http_failed}

        _other ->
          {:error, :http_failed}
      end
    rescue
      _error -> {:error, :http_failed}
    catch
      _kind, _reason -> {:error, :http_failed}
    end
  end

  defp normalize_headers(headers) do
    Enum.flat_map(headers, fn
      {name, value} when is_binary(name) and is_binary(value) ->
        [{String.downcase(name), String.trim(value)}]

      _other ->
        []
    end)
  end

  defp validate_response(%{status: status, headers: headers, body: body}, opts) do
    with :ok <- status_policy(status),
         :ok <- body_policy(body),
         :ok <- headers_policy(headers),
         :ok <- encoding_policy(headers),
         {:ok, media_type} <- media_policy(headers),
         :ok <- text_policy(body) do
      published_at =
        sanitize_published_at(Keyword.get(opts, :published_at)) ||
          extract_published_at(media_type, body)

      {:ok,
       %{
         media_type: media_type,
         content: escape_code_points(body),
         published_at: published_at
       }}
    end
  end

  defp status_policy(status) when status in 200..299, do: :ok
  defp status_policy(status) when status in 300..399, do: {:error, :redirect_refused}
  defp status_policy(_status), do: {:error, :http_failed}

  defp headers_policy(headers) do
    bytes =
      Enum.reduce(headers, 0, fn {name, value}, total ->
        total + byte_size(name) + byte_size(value) + 2
      end)

    if bytes <= @max_headers_bytes, do: :ok, else: {:error, :http_failed}
  end

  defp encoding_policy(headers) do
    case header(headers, "content-encoding") do
      nil -> :ok
      value -> if String.downcase(value) == "identity", do: :ok, else: {:error, :invalid_content}
    end
  end

  defp media_policy(headers) do
    with value when is_binary(value) <- header(headers, "content-type"),
         media_type when media_type in @accepted_media <-
           value |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase() do
      {:ok, media_type}
    else
      _other -> {:error, :unsupported_media}
    end
  end

  defp body_policy(body) when byte_size(body) <= @max_body_bytes, do: :ok
  defp body_policy(_body), do: {:error, :response_too_large}

  defp text_policy(body) do
    with true <- body != "",
         true <- String.valid?(body),
         true <- Enum.all?(String.to_charlist(body), &allowed_code_point?/1) do
      :ok
    else
      _other -> {:error, :invalid_content}
    end
  end

  defp allowed_code_point?(0), do: false
  defp allowed_code_point?(code) when code < 0x20, do: code in [9, 10, 11, 12, 13]
  defp allowed_code_point?(0x7F), do: false
  defp allowed_code_point?(_code), do: true

  defp header(headers, name),
    do: Enum.find_value(headers, fn {key, value} -> if key == name, do: value end)

  defp extract_published_at("text/html", body) do
    head = String.slice(body, 0, 16_384)

    patterns = [
      ~r/<meta[^>]+(?:property|name)=["'](?:article:published_time|og:published_time|datePublished|pubdate|publish-date)["'][^>]+content=["']([^"']{4,40})["']/i,
      ~r/<meta[^>]+content=["']([^"']{4,40})["'][^>]+(?:property|name)=["'](?:article:published_time|og:published_time|datePublished|pubdate|publish-date)["']/i,
      ~r/"datePublished"\s*:\s*"([^"]{4,40})"/i,
      ~r/<time[^>]+datetime=["']([^"']{4,40})["']/i
    ]

    Enum.find_value(patterns, fn regex ->
      case Regex.run(regex, head) do
        [_, raw] -> sanitize_published_at(raw)
        _ -> nil
      end
    end)
  end

  defp extract_published_at(_, _), do: nil

  defp sanitize_published_at(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        nil

      match?({:ok, _, _}, DateTime.from_iso8601(trimmed)) ->
        {:ok, dt, _} = DateTime.from_iso8601(trimmed)
        dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      match?({:ok, _}, Date.from_iso8601(String.slice(trimmed, 0, 10))) ->
        String.slice(trimmed, 0, 10)

      true ->
        nil
    end
  end

  defp sanitize_published_at(_), do: nil

  defp escape_code_points(body) do
    body
    |> String.to_charlist()
    |> Enum.map_join(fn code -> "&#" <> Integer.to_string(code) <> ";" end)
  end

  defp snapshot(target, validated) do
    %{
      content: validated.content,
      media_type: validated.media_type,
      normalized_url: target.normalized_url,
      # Include the actual request query in identity, never in saved provenance.
      url_sha256:
        :crypto.hash(:sha256, [target.origin, target.target]) |> Base.encode16(case: :lower),
      provenance: %{
        origin: target.origin,
        path: target.path,
        captured_at: DateTime.utc_now(),
        published_at: validated.published_at
      }
    }
  end

  defp deadline_ms(opts) do
    case Keyword.get(opts, :deadline_ms, @max_deadline_ms) do
      value when is_integer(value) -> value |> max(0) |> min(@max_deadline_ms)
      _other -> @max_deadline_ms
    end
  end

  # -- production socket adapter (Mint) -------------------------------------

  defp default_http_get(request) do
    transport_opts =
      [timeout: request.timeout] ++
        if request.scheme == :https do
          [
            verify: :verify_peer,
            server_name_indication: String.to_charlist(request.host),
            depth: 4
          ]
        else
          []
        end

    connect_opts = [
      hostname: request.host,
      mode: :passive,
      protocols: [:http1],
      transport_opts: transport_opts
    ]

    case Mint.HTTP.connect(request.scheme, request.address, request.port, connect_opts) do
      {:ok, conn} ->
        result = mint_request(conn, request)
        _ = Mint.HTTP.close(conn)
        result

      {:error, %Mint.TransportError{reason: :timeout}} ->
        {:error, :timeout}

      {:error, _reason} ->
        {:error, :http_failed}
    end
  end

  defp mint_request(conn, request) do
    headers = [
      {"host", request.host_header},
      {"accept", Enum.join(@accepted_media, ", ")},
      {"accept-encoding", "identity"},
      {"connection", "close"},
      {"user-agent", "PathGuided Assembly Line Research Snapshot"}
    ]

    case Mint.HTTP.request(conn, "GET", request.target, headers, nil) do
      {:ok, conn, ref} ->
        deadline = System.monotonic_time(:millisecond) + request.timeout
        mint_stream(conn, ref, deadline, %{status: nil, headers: [], body: ""})

      {:error, _conn, %Mint.TransportError{reason: :timeout}} ->
        {:error, :timeout}

      {:error, _conn, _reason} ->
        {:error, :http_failed}
    end
  end

  defp mint_stream(conn, ref, deadline, acc) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      case Mint.HTTP.recv(conn, 0, remaining) do
        {:ok, conn, responses} ->
          case consume_responses(responses, ref, acc) do
            {:done, acc} -> {:ok, acc}
            {:error, reason} -> {:error, reason}
            {:continue, acc} -> mint_stream(conn, ref, deadline, acc)
          end

        {:error, _conn, %Mint.TransportError{reason: :timeout}, responses} ->
          case consume_responses(responses, ref, acc) do
            {:done, acc} -> {:ok, acc}
            _other -> {:error, :timeout}
          end

        {:error, _conn, _reason, _responses} ->
          {:error, :http_failed}
      end
    end
  end

  defp consume_responses(responses, ref, acc) do
    Enum.reduce_while(responses, {:continue, acc}, fn
      {:status, ^ref, status}, {:continue, acc} when is_integer(status) ->
        status = if status in 300..399, do: :redirect, else: status
        {:cont, {:continue, %{acc | status: status}}}

      {:headers, ^ref, headers}, {:continue, acc} ->
        headers = normalize_headers(headers)
        all = acc.headers ++ headers
        total = Enum.reduce(all, 0, fn {k, v}, sum -> sum + byte_size(k) + byte_size(v) end)

        if total > @max_headers_bytes do
          {:halt, {:error, :http_failed}}
        else
          {:cont, {:continue, %{acc | headers: all}}}
        end

      {:data, ^ref, data}, {:continue, acc} ->
        body = acc.body <> data

        if byte_size(body) > @max_body_bytes do
          {:halt, {:error, :response_too_large}}
        else
          {:cont, {:continue, %{acc | body: body}}}
        end

      {:done, ^ref}, {:continue, %{status: :redirect}} ->
        {:halt, {:error, :redirect_refused}}

      {:done, ^ref}, {:continue, %{status: status} = acc} when is_integer(status) ->
        {:halt, {:done, acc}}

      {:done, ^ref}, {:continue, _acc} ->
        {:halt, {:error, :http_failed}}

      {:error, ^ref, %Mint.TransportError{reason: :timeout}}, _acc ->
        {:halt, {:error, :timeout}}

      {:error, ^ref, _reason}, _acc ->
        {:halt, {:error, :http_failed}}

      _other, {:continue, acc} ->
        {:cont, {:continue, acc}}
    end)
  end
end
