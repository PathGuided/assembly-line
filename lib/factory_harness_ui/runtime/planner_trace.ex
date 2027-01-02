defmodule FactoryHarnessUi.Runtime.PlannerTrace do
  @moduledoc """
  Append-only JSONL trace storage and event reducer for local Planner CLI runs.

  Each planner turn writes normalized NDJSON events keyed by a unique `trace_id`
  (UUID stored on the turn's `spec_lifecycle` progress message metadata) to:
    `<state_dir>/planner_traces/<trace_id>.jsonl`

  Keeping verbose streaming events (thinking deltas, full tool inputs/outputs,
  and live assistant text) in a per-turn JSONL trace file keeps SQLite
  `messages` rows small and avoids inflating `@messages` assigns when the
  planner stream sidebar is closed, while allowing any active or historical
  planner turn to be inspected in full on demand without integer-ID collisions.
  """

  alias FactoryHarnessUi.RuntimeConfig

  @max_output_bytes 32_768
  @max_input_bytes 8_192
  @trace_id_regex ~r/^[A-Za-z0-9_-]{8,128}$/

  @doc """
  Returns true when `trace_id` is a safe flat identifier suitable for a filename.
  """
  @spec valid_trace_id?(term()) :: boolean()
  def valid_trace_id?(trace_id) when is_binary(trace_id),
    do: Regex.match?(@trace_id_regex, trace_id)

  def valid_trace_id?(_), do: false

  @doc """
  Returns the trace file path for `trace_id`.
  """
  @spec trace_path(String.t(), keyword()) :: String.t()
  def trace_path(trace_id, opts \\ []) when is_binary(trace_id) do
    unless valid_trace_id?(trace_id) do
      raise ArgumentError, "invalid planner trace_id: #{inspect(trace_id)}"
    end

    Path.join([
      state_dir(opts),
      "planner_traces",
      "#{trace_id}.jsonl"
    ])
  end

  @doc """
  Returns true when a persisted trace file exists for `trace_id`.
  """
  @spec exists?(term(), keyword()) :: boolean()
  def exists?(trace_id, opts \\ [])

  def exists?(trace_id, opts) when is_binary(trace_id) do
    valid_trace_id?(trace_id) and File.regular?(trace_path(trace_id, opts))
  end

  def exists?(_, _), do: false

  @doc """
  Appends one or more normalized events to the turn's JSONL trace file.
  Returns `:ok` or `{:error, reason}`.
  """
  @spec append(String.t() | nil, map() | [map()], keyword()) :: :ok | {:error, term()}
  def append(trace_id, events, opts \\ [])

  def append(trace_id, %{} = event, opts) do
    append(trace_id, [event], opts)
  end

  def append(_trace_id, [], _opts), do: :ok

  def append(trace_id, events, opts) when is_binary(trace_id) and is_list(events) do
    if valid_trace_id?(trace_id) do
      path = trace_path(trace_id, opts)

      with :ok <- File.mkdir_p(Path.dirname(path)),
           payload <-
             Enum.map_join(events, "", fn event ->
               event
               |> sanitize_event()
               |> Map.put_new("ts", iso8601_now())
               |> Jason.encode!()
               |> Kernel.<>("\n")
             end),
           :ok <- File.write(path, payload, [:append, :binary]) do
        :ok
      end
    else
      {:error, :invalid_trace_target}
    end
  rescue
    e -> {:error, e}
  end

  def append(_, _, _), do: {:error, :invalid_trace_target}

  @doc """
  Reads all valid JSONL events from a persisted trace file.
  Returns `[]` when the file does not exist or `trace_id` is invalid.
  """
  @spec read_events(term(), keyword()) :: [map()]
  def read_events(trace_id, opts \\ [])

  def read_events(trace_id, opts) when is_binary(trace_id) do
    if valid_trace_id?(trace_id) do
      path = trace_path(trace_id, opts)

      case File.read(path) do
        {:ok, content} ->
          content
          |> String.split("\n", trim: true)
          |> Enum.reduce([], fn line, acc ->
            case Jason.decode(line) do
              {:ok, %{} = event} -> [event | acc]
              _ -> acc
            end
          end)
          |> Enum.reverse()

        {:error, _} ->
          []
      end
    else
      []
    end
  end

  def read_events(_, _), do: []

  @doc """
  Reads and folds a persisted trace into render-ready stream entries.
  """
  @spec load_entries(term(), keyword()) :: [map()]
  def load_entries(trace_id, opts \\ []) do
    trace_id
    |> read_events(opts)
    |> reduce_entries()
  end

  @doc """
  Folds a list of normalized trace events into render-ready stream entries.
  """
  @spec reduce_entries([map()]) :: [map()]
  def reduce_entries(events) when is_list(events) do
    Enum.reduce(events, [], fn event, acc -> apply_event(acc, event) end)
  end

  @doc """
  Applies a single normalized trace event to an existing list of render entries.
  Used both when loading historical traces and on live PubSub updates.
  """
  @spec apply_event([map()], map()) :: [map()]
  def apply_event(entries, %{"type" => "step_started"} = event) do
    step_id = event["step_id"] || "step"
    id = "step_start_#{step_id}_#{event["step_index"] || length(entries)}"

    entry = %{
      id: id,
      type: :step,
      step_id: step_id,
      step_index: event["step_index"],
      label: event["step_label"] || step_id,
      status: "running",
      duration_ms: nil,
      output_file: event["output_file"],
      file_written: false,
      ts: event["ts"]
    }

    entries ++ [entry]
  end

  def apply_event(entries, %{"type" => "step_completed"} = event) do
    step_id = event["step_id"]
    status = event["status"] || "completed"

    case find_last_index(entries, fn e -> e.type == :step and e.step_id == step_id end) do
      nil ->
        entries ++
          [
            %{
              id: "step_done_#{step_id || length(entries)}",
              type: :step,
              step_id: step_id,
              step_index: event["step_index"],
              label: event["step_label"] || step_id || "Step",
              status: status,
              duration_ms: event["duration_ms"],
              output_file: event["output_file"],
              file_written: event["file_written"] == true,
              ts: event["ts"]
            }
          ]

      idx ->
        List.update_at(entries, idx, fn existing ->
          %{
            existing
            | status: status,
              duration_ms: event["duration_ms"] || existing.duration_ms,
              output_file: event["output_file"] || existing.output_file,
              file_written: event["file_written"] == true
          }
        end)
    end
  end

  def apply_event(entries, %{"type" => "thinking_delta"} = event) do
    delta = event["text"] || ""

    if delta == "" do
      entries
    else
      block_id = block_key("thinking", event)
      append_or_create_text(entries, block_id, :thinking, event["step_id"], delta, event["ts"])
    end
  end

  def apply_event(entries, %{"type" => "thinking"} = event) do
    text = event["text"] || ""

    if String.trim(text) == "" do
      entries
    else
      block_id = block_key("thinking", event)
      replace_or_create_text(entries, block_id, :thinking, event["step_id"], text, event["ts"])
    end
  end

  def apply_event(entries, %{"type" => "text_delta"} = event) do
    delta = event["text"] || ""

    if delta == "" do
      entries
    else
      block_id = block_key("assistant", event)
      append_or_create_text(entries, block_id, :assistant, event["step_id"], delta, event["ts"])
    end
  end

  def apply_event(entries, %{"type" => "assistant_message"} = event) do
    text = event["text"] || ""

    if String.trim(text) == "" do
      entries
    else
      block_id = block_key("assistant", event)
      replace_or_create_text(entries, block_id, :assistant, event["step_id"], text, event["ts"])
    end
  end

  def apply_event(entries, %{"type" => type} = event)
      when type in ["tool_started", "tool_updated", "tool_completed"] do
    tool_id = tool_key(event, length(entries))

    default_status =
      case type do
        "tool_started" -> "running"
        "tool_completed" -> event["status"] || "completed"
        "tool_updated" -> event["status"] || "running"
      end

    case find_last_index(entries, fn e -> e.type == :tool and e.id == tool_id end) do
      nil ->
        entry = %{
          id: tool_id,
          type: :tool,
          step_id: event["step_id"],
          kind: event["kind"] || "tool",
          tool_name: event["tool_name"] || event["kind"] || "tool",
          label: event["label"] || event["tool_name"] || "Tool call",
          status: default_status,
          exit_code: event["exit_code"],
          summary: event["summary"],
          input: event["input"],
          output: event["output"],
          ts: event["ts"]
        }

        entries ++ [entry]

      idx ->
        List.update_at(entries, idx, fn existing ->
          %{
            existing
            | kind: pick_present(event["kind"], existing.kind),
              tool_name: pick_present(event["tool_name"], existing.tool_name),
              label: pick_present(event["label"], existing.label),
              status: event["status"] || default_status,
              exit_code:
                if(is_integer(event["exit_code"]),
                  do: event["exit_code"],
                  else: existing.exit_code
                ),
              summary: pick_present(event["summary"], existing.summary),
              input: pick_present(event["input"], existing.input),
              output: pick_present(event["output"], existing.output)
          }
        end)
    end
  end

  def apply_event(entries, %{"type" => "error"} = event) do
    message = event["message"] || ""

    if String.trim(message) == "" do
      entries
    else
      entries ++
        [
          %{
            id: "error_#{length(entries)}",
            type: :error,
            step_id: event["step_id"],
            message: message,
            ts: event["ts"]
          }
        ]
    end
  end

  def apply_event(entries, _other), do: entries

  # --- Helpers ---

  defp append_or_create_text(entries, block_id, type, step_id, delta, ts) do
    case find_last_index(entries, fn e -> e.type == type and e.id == block_id end) do
      nil ->
        entries ++ [%{id: block_id, type: type, step_id: step_id, text: delta, ts: ts}]

      idx ->
        List.update_at(entries, idx, fn existing ->
          %{existing | text: existing.text <> delta}
        end)
    end
  end

  defp replace_or_create_text(entries, block_id, type, step_id, text, ts) do
    case find_last_index(entries, fn e -> e.type == type and e.id == block_id end) do
      nil ->
        entries ++ [%{id: block_id, type: type, step_id: step_id, text: text, ts: ts}]

      idx ->
        List.update_at(entries, idx, fn existing ->
          %{existing | text: text}
        end)
    end
  end

  defp block_key(prefix, event) do
    step = event["step_id"] || "step"
    raw_id = event["block_id"] || "default"
    "#{prefix}:#{step}:#{raw_id}"
  end

  defp tool_key(event, fallback_idx) do
    step = event["step_id"] || "step"
    raw_id = event["id"] || "tool_#{fallback_idx}"
    "tool:#{step}:#{raw_id}"
  end

  defp find_last_index(list, pred) do
    list
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.find_value(fn {item, idx} -> if pred.(item), do: idx, else: nil end)
  end

  defp pick_present(nil, fallback), do: fallback
  defp pick_present("", fallback), do: fallback
  defp pick_present(val, _fallback), do: val

  defp sanitize_event(event) when is_map(event) do
    event
    |> maybe_truncate_field("output", @max_output_bytes)
    |> maybe_truncate_field("input", @max_input_bytes)
  end

  defp maybe_truncate_field(map, key, max_bytes) do
    case Map.get(map, key) do
      val when is_binary(val) and byte_size(val) > max_bytes ->
        Map.put(map, key, truncate_bytes(val, max_bytes) <> "\n… [truncated]")

      _ ->
        map
    end
  end

  defp truncate_bytes(text, max_bytes) when byte_size(text) <= max_bytes, do: text

  defp truncate_bytes(text, max_bytes) do
    binary = binary_part(text, 0, max_bytes)
    trim_incomplete_utf8(binary)
  end

  defp trim_incomplete_utf8(<<>>), do: ""

  defp trim_incomplete_utf8(bin) do
    if String.valid?(bin) do
      bin
    else
      trim_incomplete_utf8(binary_part(bin, 0, byte_size(bin) - 1))
    end
  end

  defp state_dir(opts) do
    Keyword.get(opts, :state_dir) ||
      Application.get_env(:factory_harness_ui, :state_dir) ||
      RuntimeConfig.default_state_dir()
  end

  defp iso8601_now do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end
end
