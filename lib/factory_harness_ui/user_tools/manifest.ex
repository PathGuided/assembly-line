defmodule FactoryHarnessUi.UserTools.Manifest do
  @moduledoc """
  Strict `tool.yaml` / JSON manifest parser, serializer, and validator for
  Secret-Safe User Tools.

  Enforces every host-side safety invariant before a tool can be saved or run:
  - Valid slug (`a-z0-9-`, max 64 bytes)
  - Mandatory `side_effects: read_only | write`
  - Mandatory `tier: http | exec`
  - Valid `WorkspaceSecrets` key names in `secrets`
  - Explicit non-wildcard `allowed_domains` for any secret-bearing HTTP tool
    (and fixed HTTPS/HTTP origin matching `allowed_domains`)
  - Bounded `limits` (`timeout_ms`, `max_response_bytes`, `max_calls_per_turn`)
  """

  alias FactoryHarnessUi.WorkspaceSecrets

  @slug_pattern ~r/\A[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?\z/
  @valid_tiers ~w(http exec)
  @valid_side_effects ~w(read_only write)
  @valid_methods ~w(GET POST)
  @valid_secret_modes ~w(brokered_proxy tool_env)

  @default_timeout_ms 15_000
  @max_timeout_ms 60_000
  @default_max_response_bytes 65_536
  @max_response_bytes 524_288
  @default_max_calls_per_turn 6
  @max_calls_per_turn 25

  @type t :: %{
          slug: String.t(),
          name: String.t(),
          description: String.t(),
          tier: String.t(),
          side_effects: String.t(),
          enabled: boolean(),
          secrets: [String.t()],
          allowed_domains: [String.t()],
          limits: %{
            timeout_ms: pos_integer(),
            max_response_bytes: pos_integer(),
            max_calls_per_turn: pos_integer()
          },
          input_schema: map(),
          # Tier 1 HTTP fields
          method: String.t() | nil,
          url: String.t() | nil,
          headers: map(),
          body_template: map() | nil,
          response_extract: String.t() | nil,
          # Tier 2 Exec fields
          command: [String.t()],
          secret_mode: String.t()
        }

  @spec validate_slug(term()) :: {:ok, String.t()} | {:error, :invalid_slug}
  def validate_slug(slug) when is_binary(slug) do
    trimmed = String.trim(slug)
    if Regex.match?(@slug_pattern, trimmed), do: {:ok, trimmed}, else: {:error, :invalid_slug}
  end

  def validate_slug(_), do: {:error, :invalid_slug}

  @doc """
  Parses raw `tool.yaml` (or JSON) text and validates all manifest invariants.
  Returns `{:ok, manifest}` or `{:error, [String.t()]}`.
  """
  @spec parse(String.t(), keyword()) :: {:ok, t()} | {:error, [String.t()]}
  def parse(raw, opts \\ []) when is_binary(raw) do
    with {:ok, map} <- decode_yaml_or_json(raw) do
      validate_map(map, opts)
    end
  rescue
    Protocol.UndefinedError -> {:error, ["expected a scalar value in the manifest"]}
  end

  @doc "Validates a decoded map into a normalized manifest struct-map."
  @spec validate_map(map(), keyword()) :: {:ok, t()} | {:error, [String.t()]}
  def validate_map(map, opts \\ []) when is_map(map) do
    fallback_slug = Keyword.get(opts, :slug)
    slug = str(map["slug"] || fallback_slug || "") |> String.downcase()
    name = str(map["name"] || slug)
    description = str(map["description"] || "")
    tier = str(map["tier"] || "http") |> String.downcase()
    side_effects = str(map["side_effects"] || "") |> String.downcase()
    enabled = parse_bool(map["enabled"], true)

    secrets =
      map
      |> Map.get("secrets", [])
      |> List.wrap()
      |> Enum.map(&str/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    allowed_domains =
      map
      |> Map.get("allowed_domains", [])
      |> List.wrap()
      |> Enum.map(&(&1 |> str() |> String.downcase()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    limits = normalize_limits(map["limits"] || %{})
    input_schema = normalize_input_schema(map["input_schema"])

    method = str(map["method"] || "GET") |> String.upcase()
    url = str(map["url"] || "")
    headers = normalize_string_map(map["headers"] || %{})
    body_template = if is_map(map["body_template"]), do: map["body_template"], else: nil
    response_extract = blank_to_nil(str(map["response_extract"] || ""))

    command =
      map
      |> Map.get("command", [])
      |> List.wrap()
      |> Enum.map(&str/1)
      |> Enum.reject(&(&1 == ""))

    secret_mode = str(map["secret_mode"] || "brokered_proxy") |> String.downcase()

    errors =
      []
      |> check(
        match?({:ok, _}, validate_slug(slug)),
        "slug must be lowercase alphanumeric with hyphens (2-64 chars)"
      )
      |> check(
        is_nil(fallback_slug) or slug == fallback_slug,
        "slug must match the tool directory"
      )
      |> check(name != "", "name is required")
      |> check(description != "", "description is required")
      |> check(tier in @valid_tiers, "tier must be 'http' or 'exec'")
      |> check(
        side_effects in @valid_side_effects,
        "side_effects is mandatory and must be 'read_only' or 'write'"
      )
      |> check_secrets(secrets)
      |> check_domains(allowed_domains, secrets)
      |> check_tier_fields(tier, %{
        method: method,
        url: url,
        headers: headers,
        body_template: body_template,
        allowed_domains: allowed_domains,
        secrets: secrets,
        command: command,
        secret_mode: secret_mode
      })

    case Enum.reverse(errors) do
      [] ->
        {:ok,
         %{
           slug: slug,
           name: name,
           description: description,
           tier: tier,
           side_effects: side_effects,
           enabled: enabled,
           secrets: secrets,
           allowed_domains: allowed_domains,
           limits: limits,
           input_schema: input_schema,
           method: if(tier == "http", do: method, else: nil),
           url: if(tier == "http", do: url, else: nil),
           headers: if(tier == "http", do: headers, else: %{}),
           body_template: if(tier == "http", do: body_template, else: nil),
           response_extract: if(tier == "http", do: response_extract, else: nil),
           command: if(tier == "exec", do: command, else: []),
           secret_mode: if(tier == "exec", do: secret_mode, else: "host_only")
         }}

      list ->
        {:error, list}
    end
  end

  @doc "Serializes a manifest map into clean, readable `tool.yaml`."
  @spec to_yaml(map()) :: String.t()
  def to_yaml(manifest) when is_map(manifest) do
    m = stringify_keys(manifest)
    tier = m["tier"] || "http"

    lines =
      [
        "slug: #{yaml_scalar(m["slug"])}",
        "name: #{yaml_scalar(m["name"])}",
        "description: #{yaml_scalar(m["description"])}",
        "tier: #{tier}",
        "side_effects: #{m["side_effects"] || "read_only"}",
        "enabled: #{if m["enabled"] == false, do: "false", else: "true"}",
        yaml_list("secrets", m["secrets"] || []),
        yaml_list("allowed_domains", m["allowed_domains"] || [])
      ] ++
        if tier == "http" do
          [
            "method: #{m["method"] || "GET"}",
            "url: #{yaml_scalar(m["url"] || "")}",
            yaml_map("headers", m["headers"] || %{}),
            if(is_map(m["body_template"]),
              do: "body_template: #{Jason.encode!(m["body_template"])}",
              else: nil
            ),
            if(is_binary(m["response_extract"]) and m["response_extract"] != "",
              do: "response_extract: #{yaml_scalar(m["response_extract"])}",
              else: nil
            )
          ]
        else
          [
            yaml_list("command", m["command"] || []),
            "secret_mode: #{m["secret_mode"] || "brokered_proxy"}"
          ]
        end ++
        [
          yaml_limits(m["limits"] || %{}),
          "input_schema: #{Jason.encode!(m["input_schema"] || default_input_schema())}"
        ]

    lines
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n")
    |> Kernel.<>("\n")
  end

  @doc "Decodes our deterministic `tool.yaml` subset or JSON into a string-keyed map."
  @spec decode_yaml_or_json(String.t()) :: {:ok, map()} | {:error, [String.t()]}
  def decode_yaml_or_json(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        {:error, ["manifest cannot be empty"]}

      String.starts_with?(trimmed, "{") ->
        case Jason.decode(trimmed) do
          {:ok, %{} = map} -> {:ok, map}
          _ -> {:error, ["invalid JSON manifest"]}
        end

      true ->
        parse_yaml_lines(String.split(raw, ~r/\r?\n/))
    end
  end

  # --- Validation Helpers ---

  defp check(errors, true, _msg), do: errors
  defp check(errors, false, msg), do: [msg | errors]

  defp check_secrets(errors, secrets) do
    Enum.reduce(secrets, errors, fn name, acc ->
      case WorkspaceSecrets.validate_name(name) do
        {:ok, _} -> acc
        {:error, :reserved_name} -> ["secret '#{name}' is a reserved runtime variable name" | acc]
        {:error, _} -> ["secret '#{name}' must match UPPER_SNAKE_CASE" | acc]
      end
    end)
  end

  defp check_domains(errors, domains, secrets) do
    has_secrets? = secrets != []

    Enum.reduce(domains, errors, fn domain, acc ->
      cond do
        String.contains?(domain, ["*", "/", ":", " ", "\t"]) ->
          msg =
            if has_secrets?,
              do:
                "allowed_domains entry '#{domain}' cannot contain wildcards or ports for secret-bearing tools",
              else:
                "allowed_domains entry '#{domain}' must be a bare hostname without wildcards or ports"

          [msg | acc]

        not String.contains?(domain, ".") or domain in ["localhost", "127.0.0.1", "0.0.0.0"] ->
          ["allowed_domains entry '#{domain}' must be a public domain name" | acc]

        true ->
          acc
      end
    end)
  end

  defp check_tier_fields(errors, "http", ctx) do
    errors =
      errors
      |> check(ctx.method in @valid_methods, "http method must be GET or POST")
      |> check(
        ctx.allowed_domains != [],
        "http tools must declare at least one allowed_domains host"
      )

    errors =
      case parse_template_url(ctx.url) do
        {:ok, %{scheme: scheme, host: host}} ->
          errors
          |> check(scheme in ["https", "http"], "url must use https:// or http://")
          |> check(
            host in ctx.allowed_domains,
            "url host '#{host}' must be explicitly listed in allowed_domains"
          )

        {:error, reason} ->
          [reason | errors]
      end

    referenced = referenced_secret_placeholders(ctx.headers, ctx.body_template, ctx.url)

    Enum.reduce(referenced, errors, fn key, acc ->
      if key in ctx.secrets,
        do: acc,
        else: ["placeholder {{secret:#{key}}} must also be declared in secrets" | acc]
    end)
  end

  defp check_tier_fields(errors, "exec", ctx) do
    errors
    |> check(ctx.command != [], "exec tools must specify a non-empty command list")
    |> check(
      ctx.secret_mode in @valid_secret_modes,
      "secret_mode must be 'brokered_proxy' or 'tool_env'"
    )
    |> check(
      ctx.secrets == [] or ctx.allowed_domains != [] or ctx.secret_mode == "brokered_proxy",
      "exec tools with tool_env secrets must declare explicit allowed_domains"
    )
  end

  defp check_tier_fields(errors, _other, _ctx), do: errors

  defp parse_template_url(""), do: {:error, "url is required for http tools"}

  defp parse_template_url(url) do
    sanitized = Regex.replace(~r/\{\{[^{}]+\}\}/, url, "placeholder")

    case URI.parse(sanitized) do
      %URI{scheme: scheme, host: host, userinfo: nil, fragment: nil}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        if String.contains?(url, "{{secret:") do
          {:error,
           "secrets cannot be interpolated into the URL host; place them in headers or body_template"}
        else
          {:ok, %{scheme: scheme, host: String.downcase(host)}}
        end

      _ ->
        {:error, "url must be a valid https:// or http:// URL without userinfo or fragments"}
    end
  end

  defp referenced_secret_placeholders(headers, body_template, url) do
    corpus =
      [url, Jason.encode!(headers), Jason.encode!(body_template || %{})]
      |> Enum.join("\n")

    ~r/\{\{secret:([A-Z0-9_]+)\}\}/
    |> Regex.scan(corpus)
    |> Enum.map(fn [_, key] -> key end)
    |> Enum.uniq()
  end

  defp normalize_limits(map) when is_map(map) do
    %{
      timeout_ms: clamp_int(map["timeout_ms"], @default_timeout_ms, 500, @max_timeout_ms),
      max_response_bytes:
        clamp_int(
          map["max_response_bytes"],
          @default_max_response_bytes,
          1_024,
          @max_response_bytes
        ),
      max_calls_per_turn:
        clamp_int(map["max_calls_per_turn"], @default_max_calls_per_turn, 1, @max_calls_per_turn)
    }
  end

  defp normalize_limits(_), do: normalize_limits(%{})

  defp clamp_int(val, _default, min_v, max_v) when is_integer(val),
    do: val |> max(min_v) |> min(max_v)

  defp clamp_int(val, default, min_v, max_v) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {n, ""} -> n |> max(min_v) |> min(max_v)
      _ -> default
    end
  end

  defp clamp_int(_, default, _min_v, _max_v), do: default

  defp normalize_input_schema(%{"type" => "object"} = schema), do: schema
  defp normalize_input_schema(_), do: default_input_schema()

  defp default_input_schema do
    %{"type" => "object", "properties" => %{}, "required" => []}
  end

  defp normalize_string_map(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), to_string(v)} end)
  end

  defp normalize_string_map(_), do: %{}

  # --- Lightweight Deterministic YAML Subset Parser ---

  defp parse_yaml_lines(lines) do
    indexed =
      lines
      |> Enum.with_index(1)
      |> Enum.reject(fn {line, _} ->
        t = String.trim(line)
        t == "" or String.starts_with?(t, "#")
      end)

    do_parse_top(indexed, %{})
  end

  defp do_parse_top([], acc), do: {:ok, acc}

  defp do_parse_top([{line, line_no} | rest], acc) do
    if String.starts_with?(line, " ") do
      {:error, ["unexpected indentation on line #{line_no}"]}
    else
      case split_kv(line) do
        {:ok, key, ""} ->
          {children, remaining} = take_indented(rest)

          case parse_block(children, line_no) do
            {:ok, value} -> do_parse_top(remaining, Map.put(acc, key, value))
            {:error, errs} -> {:error, errs}
          end

        {:ok, key, inline_val} ->
          case parse_inline_value(inline_val, line_no) do
            {:ok, value} -> do_parse_top(rest, Map.put(acc, key, value))
            {:error, errs} -> {:error, errs}
          end

        :error ->
          {:error, ["invalid syntax on line #{line_no}: #{String.trim(line)}"]}
      end
    end
  end

  defp take_indented(lines) do
    Enum.split_while(lines, fn {line, _} -> String.starts_with?(line, " ") end)
  end

  defp parse_block([], line_no), do: {:error, ["missing value on line #{line_no}"]}

  defp parse_block([{first, _} | _] = children, _line_no) do
    if String.starts_with?(String.trim_leading(first), "- ") do
      items =
        Enum.map(children, fn {line, lno} ->
          raw_item =
            line |> String.trim_leading() |> String.replace_prefix("- ", "") |> String.trim()

          parse_inline_value(raw_item, lno)
        end)

      case Enum.find(items, &match?({:error, _}, &1)) do
        {:error, errs} -> {:error, errs}
        nil -> {:ok, Enum.map(items, fn {:ok, v} -> v end)}
      end
    else
      Enum.reduce_while(children, {:ok, %{}}, fn {line, lno}, {:ok, acc} ->
        case split_kv(String.trim_leading(line)) do
          {:ok, k, v} ->
            case parse_inline_value(v, lno) do
              {:ok, parsed} -> {:cont, {:ok, Map.put(acc, k, parsed)}}
              {:error, errs} -> {:halt, {:error, errs}}
            end

          :error ->
            {:halt, {:error, ["invalid nested entry on line #{lno}"]}}
        end
      end)
    end
  end

  defp split_kv(line) do
    case String.split(line, ":", parts: 2) do
      [raw_key, raw_val] ->
        key = String.trim(raw_key)
        if key != "", do: {:ok, key, String.trim(raw_val)}, else: :error

      _ ->
        :error
    end
  end

  defp parse_inline_value(val, line_no) do
    cond do
      val == "true" ->
        {:ok, true}

      val == "false" ->
        {:ok, false}

      val == "null" or val == "~" ->
        {:ok, nil}

      String.starts_with?(val, "{") or String.starts_with?(val, "[") ->
        case Jason.decode(val) do
          {:ok, decoded} -> {:ok, decoded}
          _ -> {:error, ["invalid inline JSON on line #{line_no}"]}
        end

      String.starts_with?(val, "\"") and String.ends_with?(val, "\"") and byte_size(val) >= 2 ->
        case Jason.decode(val) do
          {:ok, s} -> {:ok, s}
          _ -> {:ok, String.slice(val, 1..-2//1)}
        end

      String.starts_with?(val, "'") and String.ends_with?(val, "'") and byte_size(val) >= 2 ->
        {:ok, String.slice(val, 1..-2//1)}

      Regex.match?(~r/\A-?\d+\z/, val) ->
        {:ok, String.to_integer(val)}

      true ->
        {:ok, val}
    end
  end

  # --- Serialization Helpers ---

  defp yaml_scalar(nil), do: "null"
  defp yaml_scalar(v) when is_boolean(v) or is_integer(v), do: to_string(v)
  defp yaml_scalar(v) when is_binary(v), do: Jason.encode!(v)

  defp yaml_list(key, []), do: "#{key}: []"

  defp yaml_list(key, items) do
    "#{key}:\n" <> Enum.map_join(items, "\n", &"  - #{yaml_scalar(&1)}")
  end

  defp yaml_map(key, map) when map_size(map) == 0, do: "#{key}: {}"

  defp yaml_map(key, map) do
    entries =
      map
      |> Enum.sort_by(fn {k, _} -> to_string(k) end)
      |> Enum.map_join("\n", fn {k, v} -> "  #{k}: #{yaml_scalar(to_string(v))}" end)

    "#{key}:\n" <> entries
  end

  defp yaml_limits(limits) do
    m = stringify_keys(limits)

    [
      "limits:",
      "  timeout_ms: #{m["timeout_ms"] || @default_timeout_ms}",
      "  max_response_bytes: #{m["max_response_bytes"] || @default_max_response_bytes}",
      "  max_calls_per_turn: #{m["max_calls_per_turn"] || @default_max_calls_per_turn}"
    ]
    |> Enum.join("\n")
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp str(nil), do: ""
  defp str(v) when is_binary(v), do: String.trim(v)
  defp str(v), do: v |> to_string() |> String.trim()

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(v), do: v

  defp parse_bool(val, _default) when is_boolean(val), do: val
  defp parse_bool("true", _default), do: true
  defp parse_bool("false", _default), do: false
  defp parse_bool(_, default), do: default
end
