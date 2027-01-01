defmodule FactoryHarnessUi.FrozenData.Canonical do
  @moduledoc """
  Producer-compatible canonical JSON encoder, content-addressed `revision_of/1`,
  reference grammar, and strict `manifest.json` validator for Frozen Data.

  Reproduces ECMAScript `canonicalJson` (`bundle.mjs`) exactly:
  - No whitespace; object keys sorted by UTF-16 code units.
  - Numbers rendered with ECMAScript `Number::toString(10)` rules (`-0.0` -> `0`,
    integral floats -> integers, `1e-7`, `1e+21`, integers above `2^53` rounded
    as IEEE-754 doubles).
  - `revision_of/1` returns the first 16 lowercase hex chars of SHA-256 over the
    canonical JSON of the manifest without its `revision` field.
  """

  @max_safe_integer 9_007_199_254_740_992
  @max_files 64
  @max_tags 32
  @max_parameters 32
  @max_string_bytes 1_024

  @dataset_id_re ~r/\A[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?\z/
  @revision_re ~r/\A[0-9a-f]{16}\z/
  @workspace_re ~r/\A[a-z0-9][a-z0-9-]*\z/
  @format_re ~r/\A[a-z0-9][a-z0-9-]*\z/
  @sha256_re ~r/\A[0-9a-f]{64}\z/
  @segment_re ~r/\A[A-Za-z0-9_][A-Za-z0-9._-]*\z/
  @short_ref_re ~r/\Afrozen:([a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?)@([0-9a-f]{16})\z/
  @scoped_ref_re ~r/\Afrozen:([a-z0-9][a-z0-9-]*)\/([a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?)@([0-9a-f]{16})\z/

  @valid_roles ~w(data recipe evidence)
  @valid_generators ~w(deterministic ai-assisted captured)
  @postgres_formats ~w(postgresql-dump postgresql-sql)
  @published_keys MapSet.new(~w(
    schema_version id description tags consumer source
    requirements parameters generator provenance validation
    files revision
  ))

  # --- Predicates & Refs --------------------------------------------------

  @spec dataset_id?(term()) :: boolean()
  def dataset_id?(v) when is_binary(v), do: Regex.match?(@dataset_id_re, v)
  def dataset_id?(_), do: false

  @spec revision?(term()) :: boolean()
  def revision?(v) when is_binary(v), do: Regex.match?(@revision_re, v)
  def revision?(_), do: false

  @spec format_ref(String.t(), String.t()) :: String.t()
  def format_ref(dataset_id, revision) when is_binary(dataset_id) and is_binary(revision) do
    "frozen:#{dataset_id}@#{revision}"
  end

  @spec parse_ref(term()) ::
          {:ok, %{workspace: String.t() | nil, dataset_id: String.t(), revision: String.t()}}
          | {:error, :invalid_ref}
  def parse_ref(ref) when is_binary(ref) do
    trimmed = String.trim(ref)

    cond do
      match = Regex.run(@short_ref_re, trimmed) ->
        [_, id, rev] = match
        {:ok, %{workspace: nil, dataset_id: id, revision: rev}}

      match = Regex.run(@scoped_ref_re, trimmed) ->
        [_, ws, id, rev] = match
        {:ok, %{workspace: ws, dataset_id: id, revision: rev}}

      true ->
        {:error, :invalid_ref}
    end
  end

  def parse_ref(_), do: {:error, :invalid_ref}

  @spec safe_rel_path?(term()) :: boolean()
  def safe_rel_path?(path) when is_binary(path) and path != "" do
    String.downcase(hd(String.split(path, "/", parts: 2)), :ascii) not in [
      "manifest.json",
      "verification.json"
    ] and
      not String.starts_with?(path, "/") and
      not String.ends_with?(path, "/") and
      not String.contains?(path, ["\\", <<0>>]) and
      path
      |> String.split("/")
      |> Enum.all?(fn seg ->
        seg != "" and seg not in [".", ".."] and Regex.match?(@segment_re, seg)
      end)
  end

  def safe_rel_path?(_), do: false

  # --- Canonical JSON & Revision Digest -----------------------------------

  @spec canonical_json(term()) :: {:ok, binary()} | {:error, :unsupported_value}
  def canonical_json(term) do
    {:ok, encode(term)}
  catch
    :throw, :unsupported_value -> {:error, :unsupported_value}
  end

  @spec revision_of(term()) :: {:ok, String.t()} | {:error, :unsupported_value}
  def revision_of(value) do
    with {:ok, json} <- canonical_json(value) do
      digest =
        :crypto.hash(:sha256, json)
        |> Base.encode16(case: :lower)
        |> binary_part(0, 16)

      {:ok, digest}
    end
  end

  @doc """
  Computes the canonical `revision` for a manifest input map (without `revision`),
  validates the complete published manifest, and returns `{:ok, manifest, json}`.
  """
  @spec build_manifest(map()) :: {:ok, map(), binary()} | {:error, atom()}
  def build_manifest(attrs) when is_map(attrs) and not is_struct(attrs) do
    base =
      attrs
      |> stringify_keys()
      |> Map.delete("revision")
      |> Map.put_new("schema_version", 1)
      |> Map.put_new("tags", [])
      |> Map.put_new("consumer", nil)
      |> Map.put_new("source", %{"revision" => nil, "files" => []})
      |> Map.update("requirements", %{"postgres" => nil}, &normalize_requirements/1)
      |> Map.put_new("parameters", %{})
      |> Map.update("generator", generator_defaults(), &normalize_generator/1)
      |> Map.put_new("provenance", %{})
      |> Map.update("validation", validation_record("unverified"), &normalize_validation/1)
      |> Map.put_new("files", [])

    with {:ok, rev} <- revision_of(base),
         published = Map.put(base, "revision", rev),
         {:ok, json} <- canonical_json(published),
         {:ok, verified} <-
           verify_manifest(json, %{id: published["id"], revision: rev}) do
      {:ok, verified, json <> "\n"}
    end
  end

  def build_manifest(_), do: {:error, :invalid_manifest}

  # Accept shorthand at the builder boundary. Only the producer shape is hashed.
  defp normalize_requirements(%{"postgres" => %{"major_version" => major} = pg} = req) do
    normalized = pg |> Map.delete("major_version") |> Map.put("major", major)
    normalize_requirements(Map.put(req, "postgres", normalized))
  end

  defp normalize_requirements(%{"postgres" => %{} = pg} = req),
    do: Map.put(req, "postgres", Map.put_new(pg, "extensions", []))

  defp normalize_requirements(%{} = req), do: Map.put_new(req, "postgres", nil)
  defp normalize_requirements(other), do: other

  defp generator_defaults,
    do: %{"kind" => "deterministic", "recipe" => "local", "version" => "1"}

  defp normalize_generator(%{} = gen), do: Map.merge(generator_defaults(), gen)
  defp normalize_generator(other), do: other

  defp validation_record(status),
    do: %{
      "status" => status,
      "checked_by" => "local",
      "detail" => "No validation details supplied"
    }

  defp normalize_validation(%{"passed" => passed} = v)
       when map_size(v) == 1 and is_boolean(passed),
       do: validation_record(if(passed, do: "passed", else: "failed"))

  defp normalize_validation(other), do: other

  # --- Manifest Verification ----------------------------------------------

  @spec verify_manifest(term(), map()) :: {:ok, map()} | {:error, atom()}
  def verify_manifest(json_text, opts) when is_binary(json_text) and is_map(opts) do
    expected_id = Map.get(opts, :id)
    expected_rev = Map.get(opts, :revision)

    with {:ok, value} <- decode_json(json_text),
         :ok <- validate_published(value),
         :ok <- match_value(value["id"], expected_id, :id_mismatch),
         :ok <- match_value(value["revision"], expected_rev, :revision_mismatch),
         :ok <- verify_digest(value, expected_rev) do
      {:ok, value}
    end
  end

  def verify_manifest(_, _), do: {:error, :invalid_manifest}

  defp decode_json(text) do
    case Jason.decode(text) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> {:error, :invalid_json}
    end
  end

  defp validate_published(value) do
    with :ok <- require_exact_keys(value, @published_keys),
         true <- value["schema_version"] == 1,
         true <- dataset_id?(value["id"]),
         true <- valid_nonempty_string?(value["description"]),
         :ok <- validate_tags(value["tags"]),
         :ok <- validate_consumer(value["consumer"]),
         true <- valid_source?(value["source"], value["consumer"]),
         :ok <- validate_requirements(value["requirements"]),
         :ok <- validate_parameters(value["parameters"]),
         :ok <- validate_generator(value["generator"]),
         true <- is_map(value["provenance"]),
         :ok <- validate_validation(value["validation"]),
         :ok <- validate_files(value["files"]),
         :ok <- validate_postgres_requirement(value),
         true <- revision?(value["revision"]) do
      :ok
    else
      false -> {:error, :invalid_manifest}
      {:error, _} = err -> err
    end
  end

  defp require_exact_keys(map, expected_set) do
    if MapSet.new(Map.keys(map)) == expected_set,
      do: :ok,
      else: {:error, :invalid_manifest}
  end

  defp validate_tags(tags) when is_list(tags) and length(tags) <= @max_tags do
    if Enum.all?(tags, &valid_nonempty_string?/1), do: :ok, else: {:error, :invalid_manifest}
  end

  defp validate_tags(_), do: {:error, :invalid_manifest}

  defp validate_consumer(nil), do: :ok

  defp validate_consumer(%{"workspace" => ws, "repository" => repo} = c)
       when map_size(c) == 2 and is_binary(ws) and is_binary(repo) do
    if Regex.match?(@workspace_re, ws) and valid_nonempty_string?(repo),
      do: :ok,
      else: {:error, :invalid_manifest}
  end

  defp validate_consumer(_), do: {:error, :invalid_manifest}

  defp valid_source?(%{"revision" => rev, "files" => files} = source, consumer)
       when map_size(source) == 2 and is_list(files) do
    (is_nil(rev) or valid_nonempty_string?(rev)) and
      (consumer != nil or files == []) and Enum.all?(files, &valid_source_file?/1)
  end

  defp valid_source?(_, _), do: false

  defp valid_source_file?(%{"path" => path, "kind" => kind, "sha256" => sha} = file)
       when map_size(file) == 3 and kind in ["file", "directory"] and is_binary(path) and
              is_binary(sha) do
    Regex.match?(@sha256_re, sha) and not String.contains?(path, ["\\", <<0>>]) and
      Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."]))
  end

  defp valid_source_file?(_), do: false

  defp validate_requirements(%{"postgres" => nil} = req) when map_size(req) == 1, do: :ok

  defp validate_requirements(
         %{"postgres" => %{"major" => major, "extensions" => extensions} = pg} = req
       )
       when map_size(req) == 1 and map_size(pg) == 2 and is_integer(major) and major >= 10 and
              is_list(extensions) do
    if Enum.all?(extensions, &valid_nonempty_string?/1),
      do: :ok,
      else: {:error, :invalid_manifest}
  end

  defp validate_requirements(_), do: {:error, :invalid_manifest}

  defp validate_parameters(%{} = params) when map_size(params) <= @max_parameters do
    if Enum.all?(params, fn {_, v} -> is_binary(v) or is_number(v) or is_boolean(v) end),
      do: :ok,
      else: {:error, :invalid_manifest}
  end

  defp validate_parameters(_), do: {:error, :invalid_manifest}

  defp validate_generator(%{"kind" => kind, "recipe" => recipe, "version" => version} = gen)
       when map_size(gen) == 3 and kind in @valid_generators do
    if valid_nonempty_string?(recipe) and valid_nonempty_string?(version),
      do: :ok,
      else: {:error, :invalid_manifest}
  end

  defp validate_generator(_), do: {:error, :invalid_manifest}

  defp validate_validation(%{"status" => status, "checked_by" => who, "detail" => detail} = v)
       when map_size(v) == 3 do
    if Enum.all?([status, who, detail], &valid_nonempty_string?/1),
      do: :ok,
      else: {:error, :invalid_manifest}
  end

  defp validate_validation(_), do: {:error, :invalid_manifest}

  defp validate_files(files) when is_list(files) and length(files) in 1..@max_files do
    result =
      Enum.reduce_while(files, MapSet.new(), fn entry, seen ->
        with %{} <- entry,
             true <- map_size(entry) == 5 or (map_size(entry) == 6 and is_map(entry["summary"])),
             path when is_binary(path) <- entry["path"],
             true <- safe_rel_path?(path) || {:error, :unsafe_path},
             false <- MapSet.member?(seen, path),
             true <- entry["role"] in @valid_roles,
             fmt when is_binary(fmt) <- entry["format"],
             true <- Regex.match?(@format_re, fmt),
             sha when is_binary(sha) <- entry["sha256"],
             true <- Regex.match?(@sha256_re, sha),
             bytes when is_integer(bytes) and bytes >= 0 <- entry["bytes"] do
          {:cont, MapSet.put(seen, path)}
        else
          {:error, :unsafe_path} -> {:halt, {:error, :unsafe_path}}
          _ -> {:halt, {:error, :invalid_manifest}}
        end
      end)

    case result do
      {:error, _} = err -> err
      _seen -> :ok
    end
  end

  defp validate_files(_), do: {:error, :invalid_manifest}

  defp validate_postgres_requirement(value) do
    has_pg_file? =
      Enum.any?(value["files"], fn f ->
        f["format"] in @postgres_formats
      end)

    if has_pg_file? and not is_map(get_in(value, ["requirements", "postgres"])) do
      {:error, :invalid_manifest}
    else
      :ok
    end
  end

  defp match_value(_actual, nil, _code), do: :ok
  defp match_value(v, v, _code), do: :ok
  defp match_value(_, _, code), do: {:error, code}

  defp verify_digest(manifest, expected_rev) do
    target = expected_rev || manifest["revision"]

    case revision_of(Map.delete(manifest, "revision")) do
      {:ok, ^target} -> :ok
      {:ok, _other} -> {:error, :digest_mismatch}
      {:error, _} -> {:error, :invalid_manifest}
    end
  end

  defp valid_nonempty_string?(v) when is_binary(v) do
    String.valid?(v) and String.trim(v) != "" and byte_size(v) <= @max_string_bytes
  end

  defp valid_nonempty_string?(_), do: false

  # --- ECMAScript Canonical JSON Encoder ----------------------------------

  defp encode(nil), do: "null"
  defp encode(true), do: "true"
  defp encode(false), do: "false"
  defp encode(value) when is_binary(value), do: encode_string(value)
  defp encode(value) when is_integer(value), do: encode_integer(value)
  defp encode(value) when is_float(value), do: encode_number(value)

  defp encode(value) when is_list(value) do
    "[" <> Enum.map_join(value, ",", &encode/1) <> "]"
  end

  defp encode(value) when is_map(value) and not is_struct(value) do
    pairs = Enum.map(value, fn {key, item} -> {encode_key(key), item} end)

    if length(Enum.uniq_by(pairs, &elem(&1, 0))) != length(pairs) do
      throw(:unsupported_value)
    end

    entries =
      pairs
      |> Enum.sort_by(fn {key, _item} -> utf16_units(key) end)
      |> Enum.map(fn {key, item} -> encode_string(key) <> ":" <> encode(item) end)

    "{" <> Enum.join(entries, ",") <> "}"
  end

  defp encode(_value), do: throw(:unsupported_value)

  defp encode_key(key) when is_binary(key), do: key

  defp encode_key(key) when is_atom(key) and not is_boolean(key) and not is_nil(key),
    do: Atom.to_string(key)

  defp encode_key(_key), do: throw(:unsupported_value)

  defp encode_string(value) do
    if String.valid?(value), do: Jason.encode!(value), else: throw(:unsupported_value)
  end

  defp encode_integer(value) when abs(value) <= @max_safe_integer, do: Integer.to_string(value)

  defp encode_integer(value) do
    try do
      encode_number(value * 1.0)
    rescue
      ArithmeticError -> throw(:unsupported_value)
    end
  end

  defp encode_number(value) when value == 0.0, do: "0"
  defp encode_number(value) when value < 0.0, do: "-" <> encode_number(-value)

  defp encode_number(value) do
    short = :erlang.float_to_binary(value, [:short])
    [mantissa | exponent_part] = String.split(short, "e")

    exponent =
      case exponent_part do
        ["-" <> digits] -> -String.to_integer(digits)
        [digits] -> String.to_integer(digits)
        [] -> 0
      end

    [integer_part, fraction_part] = split_mantissa(mantissa)
    {digits, len} = strip_trailing_zeros(integer_part <> fraction_part)
    point = exponent + byte_size(integer_part)
    layout(digits, len, point)
  end

  defp split_mantissa(mantissa) do
    case String.split(mantissa, ".") do
      [i, f] -> [i, f]
      [i] -> [i, ""]
    end
  end

  defp strip_trailing_zeros(digits), do: strip_trailing_zeros(digits, byte_size(digits))

  defp strip_trailing_zeros(digits, len) when len > 1 do
    if :binary.last(digits) == ?0 do
      strip_trailing_zeros(binary_part(digits, 0, len - 1), len - 1)
    else
      {digits, len}
    end
  end

  defp strip_trailing_zeros(digits, len), do: {digits, len}

  defp layout(digits, len, point) when len <= point and point <= 21 do
    digits <> String.duplicate("0", point - len)
  end

  defp layout(digits, len, point) when point > 0 and point <= 21 do
    binary_part(digits, 0, point) <> "." <> binary_part(digits, point, len - point)
  end

  defp layout(digits, _len, point) when point > -6 and point <= 0 do
    "0." <> String.duplicate("0", -point) <> digits
  end

  defp layout(digits, 1, point), do: digits <> exponent_suffix(point - 1)

  defp layout(digits, len, point) do
    binary_part(digits, 0, 1) <>
      "." <> binary_part(digits, 1, len - 1) <> exponent_suffix(point - 1)
  end

  defp exponent_suffix(exp) when exp >= 0, do: "e+" <> Integer.to_string(exp)
  defp exponent_suffix(exp), do: "e" <> Integer.to_string(exp)

  defp utf16_units(key) do
    case :unicode.characters_to_binary(key, :utf8, {:utf16, :big}) do
      binary when is_binary(binary) -> for <<unit::16 <- binary>>, do: unit
      _ -> throw(:unsupported_value)
    end
  end

  defp stringify_keys(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn {k, v} -> {to_string(k), stringify_keys(v)} end)
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)
  defp stringify_keys(other), do: other
end
