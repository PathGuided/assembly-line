defmodule FactoryHarnessUi.PlannerSelection do
  @moduledoc """
  Canonical parsing and validation for stored planner values.

  The stored value is either a bare harness (`"claude"`) or
  `"<harness>:<model>"` (`"claude:opus"`, `"pi:openrouter/vendor/model"`).
  Parsing splits at the **first** colon only, because model IDs themselves
  may contain colons. This module is the single place that splits the
  string; all other code should call `parse/1` (or the `harness/1` and
  `model/1` conveniences built on it).
  """

  @max_model_bytes 200

  # Internal menu token for "Other workhorse model…". It is never a stored
  # planner value; changesets reject it so it can never reach SQLite.
  @other_workhorse_sentinel "__other_workhorse__"

  @local_harnesses ["claude", "codex", "agy"]
  @all_harnesses @local_harnesses ++ ["pi"]

  @harness_names %{
    "claude" => "Claude Code",
    "codex" => "Codex",
    "agy" => "Antigravity",
    "pi" => "Pi"
  }

  @type selection :: %{harness: String.t(), model: String.t() | nil}

  def other_workhorse_sentinel, do: @other_workhorse_sentinel
  def local_harnesses, do: @local_harnesses
  def all_harnesses, do: @all_harnesses
  def known_harness?(harness), do: harness in @all_harnesses

  @doc """
  Parses a stored planner value into `%{harness, model}`.

  A blank or non-string value parses to Claude Code's bare default so
  legacy rows degrade gracefully. Use `validate/1` for changeset checks;
  `parse/1` itself only fails for values whose model part is present but
  invalid (blank, leading `-`, control characters, over 200 bytes, the
  internal other-workhorse sentinel, or a blank harness).
  """
  @spec parse(term()) :: {:ok, selection()} | {:error, term()}
  def parse(value) when is_binary(value) do
    # Split and validate the raw value (trimming only detects an entirely
    # blank legacy value): trimming first would silently accept model
    # parts with trailing control characters or leading spaces, which
    # must be rejected instead of reaching a CLI `--model` argument.
    cond do
      String.trim(value) == "" ->
        {:ok, %{harness: "claude", model: nil}}

      value == @other_workhorse_sentinel ->
        {:error, :other_workhorse_sentinel}

      true ->
        case String.split(value, ":", parts: 2) do
          [harness] ->
            case harness_error(harness) do
              nil -> {:ok, %{harness: harness, model: nil}}
              err -> {:error, err}
            end

          [harness, model] ->
            cond do
              harness_error(harness) != nil ->
                {:error, harness_error(harness)}

              model_error(model) != nil ->
                {:error, model_error(model)}

              true ->
                {:ok, %{harness: harness, model: model}}
            end
        end
    end
  end

  def parse(_other), do: {:ok, %{harness: "claude", model: nil}}

  @doc "Like `parse/1` but returns the selection directly, falling back to bare `claude`."
  @spec parse!(term()) :: selection()
  def parse!(value) do
    case parse(value) do
      {:ok, selection} -> selection
      {:error, _} -> %{harness: "claude", model: nil}
    end
  end

  @doc "Returns a selection map for any stored value (never errors; see `parse!/1`)."
  @spec selection(term()) :: selection()
  def selection(value), do: parse!(value)

  @spec harness(term()) :: String.t()
  def harness(value), do: parse!(value).harness

  @spec model(term()) :: String.t() | nil
  def model(value), do: parse!(value).model

  @doc "Builds a stored value from a harness and optional model."
  @spec build(String.t(), String.t() | nil) :: String.t()
  def build(harness, nil), do: harness
  def build(harness, ""), do: harness
  def build(harness, model), do: "#{harness}:#{model}"

  @doc "Human-readable harness name (`\"claude\"` → `\"Claude Code\"`)."
  @spec harness_name(term()) :: String.t()
  def harness_name(value) do
    Map.get(@harness_names, harness(value), harness(value))
  end

  @doc """
  Validates a stored planner value for changesets.

  Rejects a model part that is blank, starts with `-`, contains control
  characters, or exceeds #{@max_model_bytes} bytes. Bare harness values
  (including legacy `claude`/`codex`/`agy` and any other CLI name) are
  valid. Returns `:ok` or `{:error, message}`.
  """
  @spec validate(term()) :: :ok | {:error, String.t()}
  def validate(nil), do: {:error, "is invalid"}
  def validate("pi:openrouter/opencode-go/" <> _), do: {:error, "is not an OpenRouter model"}

  def validate(value) when is_binary(value) do
    cond do
      String.trim(value) == "" ->
        {:error, "is invalid"}

      value == @other_workhorse_sentinel ->
        {:error, "is invalid"}

      true ->
        case String.split(value, ":", parts: 2) do
          [harness] ->
            if harness_error(harness), do: {:error, "is invalid"}, else: :ok

          [harness, model] ->
            cond do
              harness_error(harness) != nil -> {:error, "is invalid"}
              err = model_error(model) -> {:error, err}
              true -> :ok
            end
        end
    end
  end

  def validate(_other), do: {:error, "is invalid"}

  @spec valid?(term()) :: boolean()
  def valid?(value), do: validate(value) == :ok

  @doc """
  Validates a typed workhorse (OpenRouter) model ID from the
  "Other workhorse model…" field. Requires `vendor/model` (an optional
  leading `openrouter/` prefix is stripped). Returns
  `{:ok, stored_value}` such as `"pi:openrouter/vendor/model"`, or
  `{:error, message}`.
  """
  @spec workhorse_value(term()) :: {:ok, String.t()} | {:error, String.t()}
  def workhorse_value(typed) when is_binary(typed) do
    trimmed = String.trim(typed)
    stripped = String.replace_prefix(trimmed, "openrouter/", "")

    case String.split(stripped, "/", parts: 2) do
      [vendor, model] ->
        cond do
          vendor == "opencode-go" ->
            {:error, "OpenCode Go is unavailable for the Pi planner."}

          not workhorse_part?(vendor) ->
            {:error, "Enter a model as vendor/model, for example deepseek/deepseek-chat."}

          not workhorse_part?(model) ->
            {:error, "Enter a model as vendor/model, for example deepseek/deepseek-chat."}

          model_error("openrouter/" <> stripped) != nil ->
            {:error, "Model ID is invalid."}

          true ->
            {:ok, build("pi", "openrouter/" <> stripped)}
        end

      _ ->
        {:error, "Enter a model as vendor/model, for example deepseek/deepseek-chat."}
    end
  end

  def workhorse_value(_other),
    do: {:error, "Enter a model as vendor/model, for example deepseek/deepseek-chat."}

  def planner_workhorse_value(typed) do
    with {:ok, stored} <- workhorse_value(typed) do
      if FactoryHarnessUi.Models.decision_model?(stored),
        do: {:error, "Decision models are unavailable for the Pi planner."},
        else: {:ok, stored}
    end
  end

  defp workhorse_part?(part) do
    part != "" and
      not String.starts_with?(part, "-") and
      not String.contains?(part, [" ", "\t", "\n", "\r"]) and
      model_error(part) == nil and
      Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9._:+\-]*$/, part)
  end

  # Returns an error when the harness part is blank, contains control
  # characters, or contains any whitespace, else nil. Harness names are
  # single tokens (`claude`, `codex`, `agy`, `pi`).
  defp harness_error(harness) when is_binary(harness) do
    cond do
      harness == "" -> :blank_harness
      control_chars?(harness) -> :invalid_harness
      whitespace?(harness) -> :invalid_harness
      true -> nil
    end
  end

  defp harness_error(_other), do: :invalid_harness

  # Returns an error message when the model part is invalid, else nil.
  # Checks run on the raw part: leading/trailing whitespace and control
  # characters make the model invalid rather than being trimmed away.
  defp model_error(model) when is_binary(model) do
    cond do
      String.trim(model) == "" ->
        "model is invalid"

      String.starts_with?(model, "-") ->
        "model is invalid"

      byte_size(model) > @max_model_bytes ->
        "model is invalid"

      control_chars?(model) ->
        "model is invalid"

      whitespace?(model) ->
        "model is invalid"

      true ->
        nil
    end
  end

  defp model_error(_other), do: "model is invalid"

  defp control_chars?(string) do
    Enum.any?(String.codepoints(string), fn char ->
      case char do
        # C0 controls, DEL, and C1 controls (0x80..0x9F, e.g. U+0085 NEL).
        <<cp::utf8>> -> cp < 0x20 or (cp >= 0x7F and cp <= 0x9F)
        _ -> true
      end
    end)
  end

  defp whitespace?(string) do
    Enum.any?(String.codepoints(string), &Regex.match?(~r/^\s$/u, &1))
  end
end
