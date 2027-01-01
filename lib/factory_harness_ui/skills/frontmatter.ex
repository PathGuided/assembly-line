defmodule FactoryHarnessUi.Skills.Frontmatter do
  @moduledoc """
  Pure validation and manipulation for canonical `SKILL.md` frontmatter.

  Accepts a strict, predictable YAML frontmatter subset:
  - Valid UTF-8, no BOM, LF-only line endings (`\\n`).
  - Exact `---` opening and closing fences.
  - Closed key set: `name`, `description`, `argument-hint`, `secrets`.
  - Unique keys, exact `": "` separator, unquoted single-line scalars, and a
    closed flow array for `secrets` (`[KEY_A, KEY_B]`, max 32 unique names).
  - `name` must be a kebab-case slug matching the bundle directory slug.
  - `secrets` accepts names only (never values or assignments) and rejects
    runtime-reserved names via `FactoryHarnessUi.WorkspaceSecrets.validate_name/1`.
  """

  alias FactoryHarnessUi.WorkspaceSecrets

  @document_path "SKILL.md"

  @document_fields %{
    "name" => :name,
    "description" => :description,
    "argument-hint" => :argument_hint,
    "secrets" => :secrets
  }
  @required_document_fields [:name, :description]

  @slug_regex ~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
  @control_regex ~r/[\x00-\x1F\x7F]/

  @max_slug_len 64
  @max_description_units 500
  @max_argument_hint_units 500
  @max_secrets 32

  @type problem :: %{
          code: String.t(),
          path: String.t(),
          line: pos_integer() | nil,
          field: atom() | nil,
          message: String.t()
        }

  @type document :: %{
          name: String.t(),
          description: String.t(),
          argument_hint: String.t() | nil,
          declared_secrets: [String.t()],
          body: String.t()
        }

  @spec max_secrets() :: pos_integer()
  def max_secrets, do: @max_secrets

  @spec valid_slug?(term()) :: boolean()
  def valid_slug?(slug) when is_binary(slug) do
    byte_size(slug) in 1..@max_slug_len and Regex.match?(@slug_regex, slug)
  end

  def valid_slug?(_), do: false

  def suffixed_slug(slug, number) do
    suffix = "-#{number}"

    prefix =
      slug |> String.slice(0, @max_slug_len - byte_size(suffix)) |> String.trim_trailing("-")

    prefix <> suffix
  end

  # Only change the name field of a validated document, preserving the body byte for byte.
  def rename(%{content: content, document: %{name: name}}, target) do
    String.replace(content, "\nname: #{name}\n", "\nname: #{target}\n", global: false)
  end

  @doc """
  Validates candidate `SKILL.md` bytes for `slug`. Pure — performs no I/O.
  """
  @spec validate_document(binary(), binary()) ::
          {:ok, document()} | {:error, {:validation, [problem()]}}
  def validate_document(slug, content) when is_binary(slug) and is_binary(content) do
    with {:ok, lines, closing_line, body} <- document_lines(content) do
      {fields, seen, problems} =
        Enum.reduce(lines, {%{}, MapSet.new(), []}, fn {line, text}, acc ->
          parse_field_line(text, line, acc)
        end)

      field_problems =
        for {field, {value, line}} <- fields,
            problem <- validate_field(slug, field, value, line),
            do: problem

      missing_problems =
        for field <- @required_document_fields,
            not MapSet.member?(seen, field),
            do:
              document_problem(
                "missing-required-key",
                closing_line,
                field,
                "missing required #{key_name(field)} key"
              )

      problems = sort_problems(problems ++ field_problems ++ missing_problems)

      if problems == [] do
        {:ok, build_document(fields, body)}
      else
        {:error, {:validation, problems}}
      end
    end
  end

  def validate_document(_slug, _content) do
    {:error,
     {:validation, [document_problem("invalid-line", 1, nil, "content must be a UTF-8 binary")]}}
  end

  @doc """
  Updates or removes the `secrets:` flow array in a valid `SKILL.md` document.
  Refuses invalid or reserved secret names or exceeding `max_secrets/0`.
  """
  @spec upsert_declared_secrets(binary(), binary(), [String.t()]) ::
          {:ok, binary()} | {:error, {:validation, [problem()]}}
  def upsert_declared_secrets(slug, content, raw_secrets)
      when is_binary(slug) and is_binary(content) and is_list(raw_secrets) do
    with {:ok, _doc} <- validate_document(slug, content),
         {:ok, clean_secrets} <- validate_secret_list(raw_secrets) do
      lines = String.split(content, "\n")
      ["---" | rest] = lines
      {fm_lines, ["---" | body_lines]} = Enum.split_while(rest, &(&1 != "---"))

      without_secrets =
        Enum.reject(fm_lines, &String.starts_with?(&1, "secrets: "))

      next_fm =
        case clean_secrets do
          [] -> without_secrets
          list -> without_secrets ++ ["secrets: [#{Enum.join(list, ", ")}]"]
        end

      updated = Enum.join(["---"] ++ next_fm ++ ["---"] ++ body_lines, "\n")

      with {:ok, _} <- validate_document(slug, updated) do
        {:ok, updated}
      end
    end
  end

  def upsert_declared_secrets(_, _, _),
    do:
      {:error, {:validation, [document_problem("secrets-invalid", 1, :secrets, "invalid input")]}}

  @doc """
  Generates a valid starter `SKILL.md` document for `slug`.
  """
  @spec starter_template(String.t(), String.t(), keyword()) :: String.t()
  def starter_template(slug, description, opts \\ [])
      when is_binary(slug) and is_binary(description) do
    clean_desc =
      description
      |> String.replace(~r/[\r\n\t]+/, " ")
      |> String.trim()
      |> case do
        "" -> "Custom workflow skill for #{slug}"
        text -> String.slice(text, 0, @max_description_units)
      end

    hint =
      case Keyword.get(opts, :argument_hint) do
        h when is_binary(h) ->
          trimmed = h |> String.replace(~r/[\r\n\t]+/, " ") |> String.trim()
          if trimmed != "", do: String.slice(trimmed, 0, @max_argument_hint_units)

        _ ->
          nil
      end

    secrets =
      opts
      |> Keyword.get(:secrets, [])
      |> List.wrap()
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&(WorkspaceSecrets.validate_name(&1) == {:ok, &1}))
      |> Enum.uniq()
      |> Enum.take(@max_secrets)

    body =
      case Keyword.get(opts, :body) do
        b when is_binary(b) and b != "" ->
          String.replace(b, "\r\n", "\n") |> String.replace("\r", "\n")

        _ ->
          """
          # #{humanize_slug(slug)}

          ## When to use
          #{clean_desc}

          ## Steps
          1. Inspect the relevant workspace files before making changes.
          2. Execute the requested workflow with clear, verifiable outputs.
          3. Summarize changes and verification results concisely.
          """
          |> String.trim_trailing()
      end

    fm_lines =
      [
        "name: #{slug}",
        "description: #{clean_desc}",
        if(hint, do: "argument-hint: #{hint}"),
        if(secrets != [], do: "secrets: [#{Enum.join(secrets, ", ")}]")
      ]
      |> Enum.reject(&is_nil/1)

    "---\n" <> Enum.join(fm_lines, "\n") <> "\n---\n\n" <> body <> "\n"
  end

  # --- Document Parsing ---------------------------------------------------

  defp document_lines(content) do
    cond do
      not String.valid?(content) ->
        {:error,
         {:validation, [document_problem("invalid-line", 1, nil, "content must be valid UTF-8")]}}

      String.starts_with?(content, <<0xEF, 0xBB, 0xBF>>) ->
        {:error,
         {:validation,
          [document_problem("invalid-line", 1, nil, "a byte order mark is not accepted")]}}

      true ->
        case cr_line(content) do
          nil ->
            split_document(content)

          line ->
            {:error,
             {:validation,
              [document_problem("invalid-line", line, nil, "CRLF line endings are not accepted")]}}
        end
    end
  end

  defp cr_line(content) do
    case :binary.match(content, "\r") do
      :nomatch -> nil
      {position, 1} -> content |> binary_part(0, position) |> newline_count() |> Kernel.+(1)
    end
  end

  defp split_document(content) do
    case String.split(content, "\n") do
      ["---" | rest] ->
        case take_frontmatter(rest, 2, []) do
          {:ok, lines, closing_line, body_lines} ->
            {:ok, lines, closing_line, Enum.join(body_lines, "\n")}

          :missing ->
            {:error,
             {:validation,
              [
                document_problem(
                  "frontmatter-unterminated",
                  newline_count(content) + 2,
                  nil,
                  "missing closing frontmatter fence"
                )
              ]}}
        end

      _ ->
        {:error,
         {:validation,
          [
            document_problem(
              "frontmatter-missing",
              1,
              nil,
              "document must start with a --- fence"
            )
          ]}}
    end
  end

  defp take_frontmatter([], _line, _acc), do: :missing

  defp take_frontmatter(["---" | body_lines], line, acc),
    do: {:ok, Enum.reverse(acc), line, body_lines}

  defp take_frontmatter([text | rest], line, acc) do
    take_frontmatter(rest, line + 1, [{line, text} | acc])
  end

  defp parse_field_line("", line, {fields, seen, problems}) do
    {fields, seen,
     [document_problem("invalid-line", line, nil, "blank frontmatter line") | problems]}
  end

  defp parse_field_line(text, line, {fields, seen, problems}) do
    if String.contains?(text, "\t") do
      {fields, mark_seen(seen, key_field(text)),
       [document_problem("invalid-line", line, nil, "tab is not accepted") | problems]}
    else
      case :binary.match(text, ": ") do
        :nomatch ->
          {fields, mark_seen(seen, key_field(text)),
           [
             document_problem(
               "invalid-line",
               line,
               key_field(text),
               "line must use the exact colon-space separator"
             )
             | problems
           ]}

        {position, 2} ->
          key = binary_part(text, 0, position)
          value = binary_part(text, position + 2, byte_size(text) - position - 2)
          field = Map.get(@document_fields, key)

          cond do
            key != String.trim(key) ->
              {fields, seen,
               [document_problem("invalid-line", line, nil, "key must not be padded") | problems]}

            is_nil(field) ->
              {fields, seen,
               [
                 document_problem(
                   "unknown-frontmatter-key",
                   line,
                   nil,
                   "key '#{key}' is not part of the closed frontmatter set (name, description, argument-hint, secrets)"
                 )
                 | problems
               ]}

            text != String.trim_trailing(text) ->
              {fields, mark_seen(seen, field),
               [
                 document_problem(
                   "invalid-line",
                   line,
                   field,
                   "scalar must not have trailing whitespace"
                 )
                 | problems
               ]}

            String.starts_with?(value, " ") ->
              {fields, mark_seen(seen, field),
               [
                 document_problem(
                   "invalid-line",
                   line,
                   field,
                   "scalar must not start with whitespace"
                 )
                 | problems
               ]}

            shape_invalid?(field, value) ->
              {fields, mark_seen(seen, field),
               [
                 document_problem(
                   "invalid-line",
                   line,
                   field,
                   "scalar must be unquoted and must not use block syntax"
                 )
                 | problems
               ]}

            Regex.match?(@control_regex, value) ->
              {fields, mark_seen(seen, field),
               [
                 document_problem(
                   "invalid-line",
                   line,
                   field,
                   "control characters are not accepted in frontmatter"
                 )
                 | problems
               ]}

            Map.has_key?(fields, field) ->
              {fields, mark_seen(seen, field),
               [
                 document_problem(
                   "duplicate-key",
                   line,
                   field,
                   "duplicate #{key_name(field)} key"
                 )
                 | problems
               ]}

            true ->
              {Map.put(fields, field, {value, line}), mark_seen(seen, field), problems}
          end
      end
    end
  end

  defp key_field(text) do
    case :binary.match(text, ":") do
      :nomatch -> nil
      {position, 1} -> Map.get(@document_fields, binary_part(text, 0, position))
    end
  end

  defp mark_seen(seen, nil), do: seen
  defp mark_seen(seen, field), do: MapSet.put(seen, field)

  defp shape_invalid?(:secrets, value),
    do: String.starts_with?(value, ["\"", "'", "|", ">", "{"])

  defp shape_invalid?(_field, value),
    do: String.starts_with?(value, ["\"", "'", "|", ">", "[", "{"])

  # --- Field Validation ---------------------------------------------------

  defp validate_field(slug, :name, value, line) do
    cond do
      not valid_slug?(value) ->
        [document_problem("name-invalid", line, :name, "name must be a kebab-case slug")]

      value != slug ->
        [
          document_problem(
            "name-mismatch",
            line,
            :name,
            "name '#{value}' must equal bundle slug '#{slug}'"
          )
        ]

      true ->
        []
    end
  end

  defp validate_field(_slug, :description, value, line) do
    cond do
      String.trim(value) == "" ->
        [
          document_problem(
            "description-empty",
            line,
            :description,
            "description must not be empty"
          )
        ]

      utf16_length(value) > @max_description_units ->
        [
          document_problem(
            "description-too-long",
            line,
            :description,
            "description must be at most #{@max_description_units} characters"
          )
        ]

      true ->
        []
    end
  end

  defp validate_field(_slug, :argument_hint, value, line) do
    cond do
      String.trim(value) == "" ->
        [
          document_problem(
            "argument-hint-invalid",
            line,
            :argument_hint,
            "argument-hint must not be empty"
          )
        ]

      utf16_length(value) > @max_argument_hint_units ->
        [
          document_problem(
            "argument-hint-invalid",
            line,
            :argument_hint,
            "argument-hint must be at most #{@max_argument_hint_units} characters"
          )
        ]

      true ->
        []
    end
  end

  defp validate_field(_slug, :secrets, value, line) do
    if String.starts_with?(value, "[") and String.ends_with?(value, "]") do
      inner = binary_part(value, 1, byte_size(value) - 2)
      validate_secret_entries(inner, line)
    else
      [
        document_problem(
          "secrets-invalid",
          line,
          :secrets,
          "secrets must be a closed flow array (e.g. [STRIPE_KEY])"
        )
      ]
    end
  end

  defp validate_secret_entries(inner, line) do
    entries =
      if String.trim(inner) == "" do
        []
      else
        inner |> String.split(",") |> Enum.map(&String.trim/1)
      end

    case validate_secret_list_at(entries, line) do
      :ok -> []
      {:error, problems} -> problems
    end
  end

  defp validate_secret_list(raw_entries) do
    entries = Enum.map(raw_entries, &(to_string(&1) |> String.trim()))

    case validate_secret_list_at(entries, 1) do
      :ok -> {:ok, entries}
      {:error, problems} -> {:error, {:validation, problems}}
    end
  end

  defp validate_secret_list_at(entries, line) do
    cond do
      Enum.any?(entries, &String.contains?(&1, [":", "="])) ->
        {:error,
         [
           document_problem(
             "secret-value-forbidden",
             line,
             :secrets,
             "only secret names are accepted, never values or assignments"
           )
         ]}

      Enum.any?(entries, &(&1 == "")) ->
        {:error, [document_problem("secrets-invalid", line, :secrets, "empty secret entry")]}

      length(entries) > @max_secrets ->
        {:error,
         [
           document_problem(
             "secrets-invalid",
             line,
             :secrets,
             "at most #{@max_secrets} secret names are accepted"
           )
         ]}

      length(entries) != length(Enum.uniq(entries)) ->
        {:error,
         [document_problem("secrets-invalid", line, :secrets, "secret names must be unique")]}

      true ->
        problems =
          Enum.flat_map(entries, fn name ->
            case WorkspaceSecrets.validate_name(name) do
              {:ok, _} ->
                []

              {:error, :reserved_name} ->
                [
                  document_problem(
                    "secret-name-reserved",
                    line,
                    :secrets,
                    "secret name '#{name}' is reserved by the runtime or OS"
                  )
                ]

              {:error, :invalid_name} ->
                [
                  document_problem(
                    "secret-name-invalid",
                    line,
                    :secrets,
                    "secret name must match [A-Z][A-Z0-9_]{1,63}"
                  )
                ]
            end
          end)

        if problems == [], do: :ok, else: {:error, problems}
    end
  end

  defp build_document(fields, body) do
    {name, _} = Map.fetch!(fields, :name)
    {description, _} = Map.fetch!(fields, :description)

    argument_hint =
      case Map.get(fields, :argument_hint) do
        {val, _} -> val
        nil -> nil
      end

    declared_secrets =
      case Map.get(fields, :secrets) do
        {raw, _} ->
          inner = binary_part(raw, 1, byte_size(raw) - 2) |> String.trim()
          if inner == "", do: [], else: inner |> String.split(",") |> Enum.map(&String.trim/1)

        nil ->
          []
      end

    %{
      name: name,
      description: description,
      argument_hint: argument_hint,
      declared_secrets: declared_secrets,
      body: String.trim_leading(body, "\n")
    }
  end

  # --- Helpers ------------------------------------------------------------

  defp key_name(:argument_hint), do: "argument-hint"
  defp key_name(field), do: Atom.to_string(field)

  defp document_problem(code, line, field, message) do
    %{code: code, path: @document_path, line: line, field: field, message: message}
  end

  defp sort_problems(problems) do
    Enum.sort_by(problems, fn p -> {p.line || 0, p.code, p.message} end)
  end

  defp newline_count(binary) do
    binary |> :binary.matches("\n") |> length()
  end

  defp utf16_length(binary) do
    binary
    |> :unicode.characters_to_binary(:utf8, {:utf16, :big})
    |> byte_size()
    |> div(2)
  end

  defp humanize_slug(slug) do
    slug
    |> String.split("-", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
  end
end
