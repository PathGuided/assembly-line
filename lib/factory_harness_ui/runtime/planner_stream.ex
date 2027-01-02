defmodule FactoryHarnessUi.Runtime.PlannerStream do
  @moduledoc """
  Unified NDJSON stream parser for all four local Planner CLI harnesses:
  - `codex` (`codex exec --json`)
  - `claude` (`claude -p --output-format stream-json --verbose --include-partial-messages`)
  - `agy` (`agy --print --output-format stream-json`)
  - `pi` (`pi -p --no-session --mode json`)

  Produces normalized event maps suitable for both `PlannerTrace` persistence
  and live PubSub streaming to the Planner Stream sidebar, while also tracking
  authoritative final output text and diagnostic stderr lines.
  """

  @max_stderr_lines 30
  @max_activity_label_chars 90
  @max_activity_summary_chars 140
  @max_tool_input_bytes 8_192
  @max_tool_output_bytes 32_768

  defstruct [
    :harness,
    :step_id,
    session_id: nil,
    line_buffer: "",
    stderr_lines: [],
    final_text: nil,
    last_assistant_text: nil,
    streamed_text: "",
    pending_deltas: %{},
    result_error: nil,
    turn_seq: 0,
    claude_blocks: %{},
    claude_turn_streamed_text?: false,
    claude_turn_streamed_thinking?: false,
    pi_turn_streamed_text?: false,
    pi_turn_streamed_thinking?: false,
    saw_json?: false,
    tool_meta: %{}
  ]

  @type t :: %__MODULE__{}

  @spec supported_harness?(String.t()) :: boolean()
  def supported_harness?(harness), do: harness in ["codex", "claude", "agy", "pi"]

  @spec new(String.t(), String.t()) :: t()
  def new(harness, step_id) when is_binary(harness) and is_binary(step_id) do
    %__MODULE__{harness: harness, step_id: step_id}
  end

  @doc """
  Consumes a raw stdout/stderr chunk from a CLI port and returns
  `{updated_stream, normalized_events}`.
  """
  @spec consume_chunk(t(), binary(), term()) :: {t(), [map()]}
  def consume_chunk(%__MODULE__{} = stream, chunk, redactor \\ nil) when is_binary(chunk) do
    combined = stream.line_buffer <> chunk
    parts = String.split(combined, "\n")
    {complete_lines, [trailing]} = Enum.split(parts, -1)

    stream = %{stream | line_buffer: trailing}

    {next_stream, rev_events} =
      Enum.reduce(complete_lines, {stream, []}, fn line, {acc_stream, acc_events} ->
        {s, evs} = process_line(acc_stream, line, redactor)
        {s, Enum.reverse(evs) ++ acc_events}
      end)

    {next_stream, Enum.reverse(rev_events)}
  end

  @doc """
  Flushes any remaining partial line at EOF and returns `{updated_stream, normalized_events}`.
  """
  @spec finish(t(), term()) :: {t(), [map()]}
  def finish(stream, redactor) do
    {stream, events} = process_line(%{stream | line_buffer: ""}, stream.line_buffer, redactor)
    tails = Map.values(stream.pending_deltas)
    {record_text(%{stream | pending_deltas: %{}}, tails), events ++ tails}
  end

  @doc """
  Resolves the final step text output given process exit status and an optional
  external output file (e.g. Codex `-o <file>`).
  """
  @spec final_output(t(), integer(), String.t() | nil) :: String.t()
  def final_output(%__MODULE__{} = stream, 0, file_output) do
    candidates = [
      non_blank(file_output),
      non_blank(stream.final_text),
      non_blank(stream.last_assistant_text),
      non_blank(stream.streamed_text)
    ]

    case Enum.find(candidates, &is_binary/1) do
      text when is_binary(text) ->
        text

      nil ->
        if not stream.saw_json? and stream.harness != "codex" do
          stream.stderr_lines |> Enum.reverse() |> Enum.join("\n")
        else
          ""
        end
    end
  end

  def final_output(%__MODULE__{} = stream, _nonzero_status, _file_output) do
    stderr = stream.stderr_lines |> Enum.reverse() |> Enum.join("\n")

    cond do
      non_blank(stream.result_error) -> stream.result_error
      non_blank(stderr) -> stderr
      non_blank(stream.final_text) -> stream.final_text
      true -> ""
    end
  end

  # --- Line decoding ---

  defp process_line(stream, raw_line, redactor) do
    case String.trim(raw_line) do
      "" ->
        {stream, []}

      line ->
        case Jason.decode(line) do
          {:ok, %{} = decoded} ->
            {stream, events} =
              dispatch_decoded(%{stream | saw_json?: true}, redact(decoded, redactor))

            {events, stream} = Enum.map_reduce(events, stream, &safe_event(&1, &2, redactor))
            events = Enum.reject(events, &is_nil/1)
            {record_text(stream, events), events}

          _ ->
            {record_stderr(stream, redact(line, redactor)), []}
        end
    end
  end

  # Keep possible secret prefixes per block, upstream of both the preview and
  # the timed trace flush. Interleaved tool events must not release a prefix.
  defp safe_event(%{"type" => type, "block_id" => id} = event, stream, {_, split} = redactor)
       when type in ["text_delta", "thinking_delta"] do
    key = {type, id}
    {previous, pending} = Map.pop(stream.pending_deltas, key)
    text = if previous, do: previous["text"] <> event["text"], else: event["text"]
    {safe, tail} = split.(redact(text, redactor))
    pending = if tail == "", do: pending, else: Map.put(pending, key, %{event | "text" => tail})
    emitted = if safe != "", do: %{event | "text" => safe}
    {emitted, %{stream | pending_deltas: pending}}
  end

  defp safe_event(event, stream, redactor), do: {redact(event, redactor), stream}

  defp record_text(stream, events) do
    Enum.reduce(events, stream, fn
      %{"type" => "text_delta", "text" => text}, acc ->
        %{acc | streamed_text: acc.streamed_text <> text}

      _, acc ->
        acc
    end)
  end

  defp dispatch_decoded(%__MODULE__{harness: "codex"} = stream, decoded),
    do: stream |> capture_session_id(decoded) |> parse_codex(decoded)

  defp dispatch_decoded(%__MODULE__{harness: "claude"} = stream, decoded),
    do: stream |> capture_session_id(decoded) |> parse_claude(decoded)

  defp dispatch_decoded(%__MODULE__{harness: "agy"} = stream, decoded),
    do: stream |> capture_session_id(decoded) |> parse_agy(decoded)

  defp dispatch_decoded(%__MODULE__{harness: "pi"} = stream, decoded),
    do: stream |> capture_session_id(decoded) |> parse_pi(decoded)

  defp dispatch_decoded(stream, _decoded), do: {stream, []}

  defp capture_session_id(%__MODULE__{session_id: existing} = stream, decoded)
       when is_map(decoded) do
    candidate =
      case stream.harness do
        "claude" ->
          non_blank(decoded["session_id"])

        "codex" ->
          non_blank(decoded["thread_id"]) || non_blank(decoded["session_id"])

        "agy" ->
          non_blank(decoded["conversation_id"]) ||
            non_blank(get_in(decoded, ["result", "conversation_id"])) ||
            non_blank(decoded["session_id"])

        "pi" ->
          non_blank(decoded["session_id"]) || non_blank(get_in(decoded, ["session", "id"]))

        _ ->
          nil
      end

    if is_binary(candidate) and candidate != existing do
      %{stream | session_id: candidate}
    else
      stream
    end
  end

  # ===========================================================================
  # Codex (`codex exec --json`)
  # ===========================================================================

  defp parse_codex(stream, %{"type" => type, "item" => %{} = item})
       when type in ["item.started", "item.updated", "item.completed"] do
    case item["type"] do
      "agent_message" ->
        text = extract_text_field(item)

        if non_blank(text) do
          block_id = item["id"] || "codex_msg_#{stream.turn_seq}"

          event = %{
            "type" => "assistant_message",
            "step_id" => stream.step_id,
            "block_id" => block_id,
            "text" => text
          }

          {%{stream | last_assistant_text: text}, [event]}
        else
          {stream, []}
        end

      "reasoning" ->
        text = extract_text_field(item) || "Thinking..."
        block_id = item["id"] || "codex_think_#{stream.turn_seq}"

        event = %{
          "type" => "thinking",
          "step_id" => stream.step_id,
          "block_id" => block_id,
          "text" => text
        }

        {stream, [event]}

      item_type
      when item_type in ["command_execution", "file_change", "mcp_tool_call", "web_search"] ->
        event = build_codex_tool_event(stream.step_id, type, item)
        {stream, [event]}

      _ ->
        {stream, []}
    end
  end

  defp parse_codex(stream, %{"type" => "turn.failed", "error" => %{"message" => msg}})
       when is_binary(msg) and msg != "" do
    trimmed = String.trim(msg)
    event = %{"type" => "error", "step_id" => stream.step_id, "message" => trimmed}
    {%{record_stderr(stream, trimmed) | result_error: trimmed}, [event]}
  end

  defp parse_codex(stream, %{"type" => "error", "message" => msg})
       when is_binary(msg) and msg != "" do
    trimmed = String.trim(msg)
    event = %{"type" => "error", "step_id" => stream.step_id, "message" => trimmed}
    {%{record_stderr(stream, trimmed) | result_error: trimmed}, [event]}
  end

  defp parse_codex(stream, _other), do: {stream, []}

  defp build_codex_tool_event(step_id, event_type, %{"type" => "command_execution"} = item) do
    raw_cmd = item["command"] || "command"
    cleaned = clean_shell_command(raw_cmd)
    exit_code = if is_integer(item["exit_code"]), do: item["exit_code"], else: nil
    status = codex_item_status(event_type, item["status"], exit_code)

    summary =
      case {status, exit_code} do
        {"running", _} -> nil
        {"completed", 0} -> "Exit 0"
        {"completed", nil} -> "Completed"
        {"failed", code} when is_integer(code) -> "Exit #{code}"
        {"failed", _} -> "Failed"
        _ -> nil
      end

    output =
      item["aggregated_output"] || item["output"] || item["stdout"] || item["stderr"]

    %{
      "type" => codex_tool_event_type(event_type, status),
      "step_id" => step_id,
      "id" => codex_item_id(item, "cmd"),
      "kind" => "command",
      "tool_name" => "command_execution",
      "label" => truncate_chars(cleaned, @max_activity_label_chars),
      "status" => status,
      "exit_code" => exit_code,
      "summary" => summary,
      "input" => format_tool_text(cleaned, @max_tool_input_bytes),
      "output" => format_tool_text(output, @max_tool_output_bytes)
    }
  end

  defp build_codex_tool_event(step_id, event_type, %{"type" => "file_change"} = item) do
    changes = if is_list(item["changes"]), do: item["changes"], else: []
    status = codex_item_status(event_type, item["status"], nil)

    paths =
      changes
      |> Enum.flat_map(fn
        %{"path" => p} when is_binary(p) and p != "" -> [Path.basename(p)]
        _ -> []
      end)
      |> Enum.uniq()

    label =
      case paths do
        [] -> "Update files"
        [single] -> "Edit #{single}"
        many -> "Edit #{length(many)} files (#{Enum.take(many, 2) |> Enum.join(", ")})"
      end

    summary =
      case {status, paths} do
        {"running", _} ->
          nil

        {"failed", _} ->
          "File change failed"

        {_, []} ->
          "Updated"

        {_, list} ->
          truncate_chars("Changed #{Enum.join(list, ", ")}", @max_activity_summary_chars)
      end

    details =
      case changes do
        list when list != [] ->
          Enum.map_join(list, "\n", fn c ->
            k = c["kind"] || "change"
            p = c["path"] || "file"
            "#{k}: #{p}"
          end)

        _ ->
          nil
      end

    %{
      "type" => codex_tool_event_type(event_type, status),
      "step_id" => step_id,
      "id" => codex_item_id(item, "file"),
      "kind" => "file",
      "tool_name" => "file_change",
      "label" => truncate_chars(label, @max_activity_label_chars),
      "status" => status,
      "exit_code" => nil,
      "summary" => summary,
      "input" => format_tool_text(details, @max_tool_input_bytes),
      "output" => nil
    }
  end

  defp build_codex_tool_event(step_id, event_type, %{"type" => "mcp_tool_call"} = item) do
    server = item["server"]
    tool = item["tool"] || "mcp"
    status = codex_item_status(event_type, item["status"], nil)

    label =
      if is_binary(server) and server != "" do
        "#{server}: #{tool}"
      else
        to_string(tool)
      end

    summary =
      case item["error"] do
        %{"message" => msg} when is_binary(msg) and msg != "" ->
          truncate_chars(msg, @max_activity_summary_chars)

        msg when is_binary(msg) and msg != "" ->
          truncate_chars(msg, @max_activity_summary_chars)

        _ ->
          nil
      end

    %{
      "type" => codex_tool_event_type(event_type, status),
      "step_id" => step_id,
      "id" => codex_item_id(item, "mcp"),
      "kind" => "mcp",
      "tool_name" => to_string(tool),
      "label" => truncate_chars(label, @max_activity_label_chars),
      "status" => status,
      "exit_code" => nil,
      "summary" => summary,
      "input" => format_tool_payload(item["arguments"], @max_tool_input_bytes),
      "output" => format_tool_payload(item["result"] || item["error"], @max_tool_output_bytes)
    }
  end

  defp build_codex_tool_event(step_id, event_type, %{"type" => "web_search"} = item) do
    query = item["query"] || "web search"
    status = codex_item_status(event_type, item["status"], nil)

    %{
      "type" => codex_tool_event_type(event_type, status),
      "step_id" => step_id,
      "id" => codex_item_id(item, "search"),
      "kind" => "search",
      "tool_name" => "web_search",
      "label" => truncate_chars("Search: #{query}", @max_activity_label_chars),
      "status" => status,
      "exit_code" => nil,
      "summary" => nil,
      "input" => format_tool_text(query, @max_tool_input_bytes),
      "output" => format_tool_payload(item["results"], @max_tool_output_bytes)
    }
  end

  defp codex_tool_event_type("item.started", _), do: "tool_started"
  defp codex_tool_event_type("item.completed", _), do: "tool_completed"
  defp codex_tool_event_type(_, "running"), do: "tool_updated"
  defp codex_tool_event_type(_, _), do: "tool_completed"

  defp codex_item_id(%{"id" => id}, _prefix) when is_binary(id) and id != "", do: id
  defp codex_item_id(%{"id" => id}, _prefix) when is_integer(id), do: Integer.to_string(id)
  defp codex_item_id(_item, prefix), do: "#{prefix}_#{System.unique_integer([:positive])}"

  defp codex_item_status(_event_type, _raw_status, exit_code)
       when is_integer(exit_code) and exit_code != 0,
       do: "failed"

  defp codex_item_status("item.completed", raw_status, _exit_code) do
    case to_string(raw_status || "") do
      s when s in ["failed", "error", "errored", "cancelled", "canceled"] -> "failed"
      _ -> "completed"
    end
  end

  defp codex_item_status(_event_type, raw_status, _exit_code) do
    case to_string(raw_status || "") do
      s when s in ["failed", "error", "errored", "cancelled", "canceled"] -> "failed"
      s when s in ["completed", "done", "succeeded"] -> "completed"
      _ -> "running"
    end
  end

  # ===========================================================================
  # Claude Code (`claude -p --output-format stream-json --verbose --include-partial-messages`)
  # ===========================================================================

  defp parse_claude(stream, %{"type" => "stream_event", "event" => %{} = ev}) do
    case ev["type"] do
      "message_start" ->
        next = %{
          stream
          | turn_seq: stream.turn_seq + 1,
            claude_blocks: %{},
            claude_turn_streamed_text?: false,
            claude_turn_streamed_thinking?: false
        }

        {next, []}

      "content_block_start" ->
        idx = ev["index"] || 0
        block = ev["content_block"] || %{}
        btype = block["type"]
        block_id = block["id"] || "claude_#{stream.turn_seq}_#{idx}"

        info = %{type: btype, id: block_id, name: block["name"]}
        blocks = Map.put(stream.claude_blocks, idx, info)
        stream = %{stream | claude_blocks: blocks}

        if btype == "tool_use" do
          name = block["name"] || "tool"
          kind = classify_tool_kind(name)
          meta = %{name: name, kind: kind, label: name, input: nil}
          tool_meta = Map.put(stream.tool_meta, block_id, meta)

          event = %{
            "type" => "tool_started",
            "step_id" => stream.step_id,
            "id" => block_id,
            "kind" => kind,
            "tool_name" => name,
            "label" => truncate_chars(name, @max_activity_label_chars),
            "status" => "running"
          }

          {%{stream | tool_meta: tool_meta}, [event]}
        else
          {stream, []}
        end

      "content_block_delta" ->
        idx = ev["index"] || 0
        delta = ev["delta"] || %{}
        info = Map.get(stream.claude_blocks, idx, %{id: "claude_#{stream.turn_seq}_#{idx}"})

        case delta["type"] do
          "text_delta" ->
            text = delta["text"] || ""

            if text != "" do
              event = %{
                "type" => "text_delta",
                "step_id" => stream.step_id,
                "block_id" => info.id,
                "text" => text
              }

              {%{stream | claude_turn_streamed_text?: true}, [event]}
            else
              {stream, []}
            end

          "thinking_delta" ->
            thinking = delta["thinking"] || delta["text"] || ""

            if thinking != "" do
              event = %{
                "type" => "thinking_delta",
                "step_id" => stream.step_id,
                "block_id" => info.id,
                "text" => thinking
              }

              {%{stream | claude_turn_streamed_thinking?: true}, [event]}
            else
              {stream, []}
            end

          _ ->
            {stream, []}
        end

      _ ->
        {stream, []}
    end
  end

  defp parse_claude(stream, %{"type" => "assistant", "message" => %{"content" => content}})
       when is_list(content) do
    {stream, events} =
      Enum.with_index(content)
      |> Enum.reduce({stream, []}, fn {block, idx}, {acc_s, acc_evs} ->
        case block do
          %{"type" => "tool_use"} ->
            id = block["id"] || "claude_tool_#{acc_s.turn_seq}_#{idx}"
            name = block["name"] || "tool"
            input = block["input"]
            kind = classify_tool_kind(name)
            label = format_tool_label(name, input)
            input_text = format_tool_payload(input, @max_tool_input_bytes)
            existing? = Map.has_key?(acc_s.tool_meta, id)

            meta = %{name: name, kind: kind, label: label, input: input_text}
            acc_s = %{acc_s | tool_meta: Map.put(acc_s.tool_meta, id, meta)}

            ev = %{
              "type" => if(existing?, do: "tool_updated", else: "tool_started"),
              "step_id" => acc_s.step_id,
              "id" => id,
              "kind" => kind,
              "tool_name" => name,
              "label" => label,
              "status" => "running",
              "input" => input_text
            }

            {acc_s, [ev | acc_evs]}

          %{"type" => "thinking"} ->
            text = block["thinking"] || block["text"] || ""

            if not acc_s.claude_turn_streamed_thinking? and non_blank(text) do
              ev = %{
                "type" => "thinking",
                "step_id" => acc_s.step_id,
                "block_id" => "claude_#{acc_s.turn_seq}_#{idx}",
                "text" => text
              }

              {acc_s, [ev | acc_evs]}
            else
              {acc_s, acc_evs}
            end

          %{"type" => "text", "text" => text} when is_binary(text) ->
            acc_s =
              if non_blank(text), do: %{acc_s | last_assistant_text: text}, else: acc_s

            if not acc_s.claude_turn_streamed_text? and non_blank(text) do
              ev = %{
                "type" => "assistant_message",
                "step_id" => acc_s.step_id,
                "block_id" => "claude_#{acc_s.turn_seq}_#{idx}",
                "text" => text
              }

              {acc_s, [ev | acc_evs]}
            else
              {acc_s, acc_evs}
            end

          _ ->
            {acc_s, acc_evs}
        end
      end)

    {stream, Enum.reverse(events)}
  end

  defp parse_claude(stream, %{"type" => "user", "message" => %{"content" => content}})
       when is_list(content) do
    events =
      Enum.flat_map(content, fn
        %{"type" => "tool_result", "tool_use_id" => id} = block ->
          meta =
            Map.get(stream.tool_meta, id, %{
              name: "tool",
              kind: "tool",
              label: "Tool call",
              input: nil
            })

          failed? = block["is_error"] == true
          output = extract_content_text(block["content"])

          [
            %{
              "type" => "tool_completed",
              "step_id" => stream.step_id,
              "id" => id,
              "kind" => meta.kind,
              "tool_name" => meta.name,
              "label" => meta.label,
              "status" => if(failed?, do: "failed", else: "completed"),
              "summary" => summarize_tool_output(output, failed?),
              "input" => meta.input,
              "output" => format_tool_text(output, @max_tool_output_bytes)
            }
          ]

        _ ->
          []
      end)

    {stream, events}
  end

  defp parse_claude(stream, %{"type" => "result"} = res) do
    result_text = if is_binary(res["result"]), do: res["result"], else: nil
    is_error? = res["is_error"] == true or res["subtype"] == "error"

    stream =
      if non_blank(result_text) do
        if is_error? do
          %{record_stderr(stream, result_text) | result_error: result_text}
        else
          %{stream | final_text: result_text}
        end
      else
        stream
      end

    events =
      if is_error? and non_blank(result_text) do
        [%{"type" => "error", "step_id" => stream.step_id, "message" => result_text}]
      else
        []
      end

    {stream, events}
  end

  defp parse_claude(stream, %{"type" => "error"} = err) do
    msg = get_in(err, ["error", "message"]) || err["message"]

    if non_blank(msg) do
      trimmed = String.trim(msg)
      ev = %{"type" => "error", "step_id" => stream.step_id, "message" => trimmed}
      {%{record_stderr(stream, trimmed) | result_error: trimmed}, [ev]}
    else
      {stream, []}
    end
  end

  defp parse_claude(stream, _other), do: {stream, []}

  # ===========================================================================
  # Antigravity (`agy --print --output-format stream-json`)
  # ===========================================================================

  defp parse_agy(stream, %{"event" => "step_update", "step_update" => %{} = su}) do
    step_idx = su["step_index"] || 0
    state = to_string(su["state"] || "")

    case su["step_type"] do
      "agent_response" ->
        events = []

        thinking = su["thinking_delta"] || su["thought_delta"] || su["thought"]

        events =
          if is_binary(thinking) and thinking != "" do
            type =
              if Map.has_key?(su, "thought") and not Map.has_key?(su, "thinking_delta"),
                do: "thinking",
                else: "thinking_delta"

            events ++
              [
                %{
                  "type" => type,
                  "step_id" => stream.step_id,
                  "block_id" => "agy_think_#{step_idx}",
                  "text" => thinking
                }
              ]
          else
            events
          end

        text_delta = su["text_delta"]

        {stream, events} =
          if is_binary(text_delta) and text_delta != "" do
            ev = %{
              "type" => "text_delta",
              "step_id" => stream.step_id,
              "block_id" => "agy_msg_#{step_idx}",
              "text" => text_delta
            }

            {stream, events ++ [ev]}
          else
            {stream, events}
          end

        {stream, events}

      "tool" ->
        tool_info = if is_map(su["tool_info"]), do: su["tool_info"], else: %{}
        name = su["tool_name"] || tool_info["name"] || "tool"
        params = tool_info["parameters"]
        output = tool_info["output"]
        err = tool_info["error"] || su["error"]
        kind = classify_tool_kind(name)
        label = format_tool_label(name, params)
        id = "agy_tool_#{step_idx}"

        exit_code = parse_command_exit_code(output)

        failed? =
          state in ["ERROR", "FAILED"] or non_blank(err) != nil or
            (is_integer(exit_code) and exit_code != 0)

        ev_type =
          case state do
            "ACTIVE" -> "tool_started"
            s when s in ["DONE", "ERROR", "FAILED"] -> "tool_completed"
            _ -> "tool_updated"
          end

        status =
          case ev_type do
            "tool_started" -> "running"
            "tool_updated" -> "running"
            "tool_completed" -> if(failed?, do: "failed", else: "completed")
          end

        summary =
          cond do
            ev_type != "tool_completed" -> nil
            non_blank(err) -> truncate_chars(err, @max_activity_summary_chars)
            is_integer(exit_code) -> "Exit #{exit_code}"
            true -> summarize_tool_output(output, failed?)
          end

        event = %{
          "type" => ev_type,
          "step_id" => stream.step_id,
          "id" => id,
          "kind" => kind,
          "tool_name" => to_string(name),
          "label" => label,
          "status" => status,
          "exit_code" => exit_code,
          "summary" => summary,
          "input" => format_tool_payload(params, @max_tool_input_bytes),
          "output" => format_tool_text(output || err, @max_tool_output_bytes)
        }

        {stream, [event]}

      _ ->
        {stream, []}
    end
  end

  defp parse_agy(stream, %{"event" => "result", "result" => %{} = res}) do
    response = if is_binary(res["response"]), do: res["response"], else: nil
    status = to_string(res["status"] || "SUCCESS")
    err = res["error"]

    if status not in ["SUCCESS", "OK", ""] or non_blank(err) do
      msg = non_blank(err) || non_blank(response) || "Antigravity returned #{status}"
      ev = %{"type" => "error", "step_id" => stream.step_id, "message" => msg}
      {%{record_stderr(stream, msg) | result_error: msg}, [ev]}
    else
      stream = if non_blank(response), do: %{stream | final_text: response}, else: stream
      {stream, []}
    end
  end

  defp parse_agy(stream, %{"event" => "error"} = err) do
    msg = err["message"] || get_in(err, ["error", "message"]) || inspect(err["error"])

    if non_blank(msg) do
      trimmed = String.trim(msg)
      ev = %{"type" => "error", "step_id" => stream.step_id, "message" => trimmed}
      {%{record_stderr(stream, trimmed) | result_error: trimmed}, [ev]}
    else
      {stream, []}
    end
  end

  defp parse_agy(stream, _other), do: {stream, []}

  # ===========================================================================
  # Pi (`pi -p --no-session --mode json`)
  # ===========================================================================

  defp parse_pi(stream, %{"type" => "message_start", "message" => %{"role" => "assistant"}}) do
    {%{
       stream
       | turn_seq: stream.turn_seq + 1,
         pi_turn_streamed_text?: false,
         pi_turn_streamed_thinking?: false
     }, []}
  end

  defp parse_pi(stream, %{"type" => "message_update", "assistantMessageEvent" => %{} = ame}) do
    case ame["type"] do
      "text_delta" ->
        delta = ame["delta"] || ""

        if delta != "" do
          ev = %{
            "type" => "text_delta",
            "step_id" => stream.step_id,
            "block_id" => "pi_msg_#{stream.turn_seq}",
            "text" => delta
          }

          {%{stream | pi_turn_streamed_text?: true}, [ev]}
        else
          {stream, []}
        end

      "thinking_delta" ->
        delta = ame["delta"] || ""

        if delta != "" do
          ev = %{
            "type" => "thinking_delta",
            "step_id" => stream.step_id,
            "block_id" => "pi_think_#{stream.turn_seq}",
            "text" => delta
          }

          {%{stream | pi_turn_streamed_thinking?: true}, [ev]}
        else
          {stream, []}
        end

      _ ->
        {stream, []}
    end
  end

  defp parse_pi(stream, %{"type" => "message_end", "message" => %{"role" => "assistant"} = msg}) do
    stream = pi_outcome(stream, msg)
    content = if is_list(msg["content"]), do: msg["content"], else: []

    thinking_text =
      content
      |> Enum.flat_map(fn
        %{"type" => "thinking", "thinking" => t} when is_binary(t) -> [t]
        %{"type" => "thinking", "text" => t} when is_binary(t) -> [t]
        _ -> []
      end)
      |> Enum.join("\n")

    assistant_text = pi_assistant_text(msg["content"])

    events = []

    events =
      if not stream.pi_turn_streamed_thinking? and non_blank(thinking_text) do
        events ++
          [
            %{
              "type" => "thinking",
              "step_id" => stream.step_id,
              "block_id" => "pi_think_#{stream.turn_seq}",
              "text" => thinking_text
            }
          ]
      else
        events
      end

    events =
      if not stream.pi_turn_streamed_text? and non_blank(assistant_text) do
        events ++
          [
            %{
              "type" => "assistant_message",
              "step_id" => stream.step_id,
              "block_id" => "pi_msg_#{stream.turn_seq}",
              "text" => assistant_text
            }
          ]
      else
        events
      end

    stream =
      if non_blank(assistant_text),
        do: %{stream | last_assistant_text: assistant_text},
        else: stream

    {stream, events}
  end

  defp parse_pi(stream, %{"type" => "tool_execution_start"} = ev) do
    id = ev["toolCallId"] || "pi_tool_#{System.unique_integer([:positive])}"
    name = ev["toolName"] || "tool"
    args = ev["args"]
    kind = classify_tool_kind(name)
    label = format_tool_label(name, args)
    input_text = format_tool_payload(args, @max_tool_input_bytes)

    meta = %{name: name, kind: kind, label: label, input: input_text}
    stream = %{stream | tool_meta: Map.put(stream.tool_meta, id, meta)}

    event = %{
      "type" => "tool_started",
      "step_id" => stream.step_id,
      "id" => id,
      "kind" => kind,
      "tool_name" => name,
      "label" => label,
      "status" => "running",
      "input" => input_text
    }

    {stream, [event]}
  end

  defp parse_pi(stream, %{"type" => "tool_execution_update"} = ev) do
    id = ev["toolCallId"] || ""

    meta =
      Map.get(stream.tool_meta, id, %{
        name: ev["toolName"] || "tool",
        kind: "tool",
        label: ev["toolName"] || "tool",
        input: nil
      })

    output = extract_pi_tool_result(ev["partialResult"])

    if non_blank(output) do
      event = %{
        "type" => "tool_updated",
        "step_id" => stream.step_id,
        "id" => id,
        "kind" => meta.kind,
        "tool_name" => meta.name,
        "label" => meta.label,
        "status" => "running",
        "output" => format_tool_text(output, @max_tool_output_bytes)
      }

      {stream, [event]}
    else
      {stream, []}
    end
  end

  defp parse_pi(stream, %{"type" => "tool_execution_end"} = ev) do
    id = ev["toolCallId"] || "pi_tool_#{System.unique_integer([:positive])}"
    name = ev["toolName"] || "tool"

    meta =
      Map.get(stream.tool_meta, id, %{
        name: name,
        kind: classify_tool_kind(name),
        label: name,
        input: nil
      })

    failed? = ev["isError"] == true
    output = extract_pi_tool_result(ev["result"])

    event = %{
      "type" => "tool_completed",
      "step_id" => stream.step_id,
      "id" => id,
      "kind" => meta.kind,
      "tool_name" => meta.name,
      "label" => meta.label,
      "status" => if(failed?, do: "failed", else: "completed"),
      "summary" => summarize_tool_output(output, failed?),
      "input" => meta.input,
      "output" => format_tool_text(output, @max_tool_output_bytes)
    }

    {stream, [event]}
  end

  defp parse_pi(stream, %{"type" => "agent_end", "messages" => messages})
       when is_list(messages) do
    case Enum.find(Enum.reverse(messages), &(&1["role"] == "assistant")) do
      nil ->
        {stream, []}

      message ->
        stream = pi_outcome(stream, message)
        final = pi_assistant_text(message["content"])
        {%{stream | final_text: non_blank(final)}, []}
    end
  end

  defp parse_pi(stream, %{"type" => "error"} = err) do
    msg = err["message"] || get_in(err, ["error", "message"])

    if non_blank(msg) do
      trimmed = String.trim(msg)
      ev = %{"type" => "error", "step_id" => stream.step_id, "message" => trimmed}
      {%{record_stderr(stream, trimmed) | result_error: trimmed}, [ev]}
    else
      {stream, []}
    end
  end

  defp parse_pi(stream, _other), do: {stream, []}

  defp pi_assistant_text(content) when is_list(content) do
    for %{"type" => "text", "text" => text} <- content, is_binary(text), into: "", do: text
  end

  defp pi_assistant_text(text) when is_binary(text), do: text
  defp pi_assistant_text(_), do: ""

  # JSON mode exits zero even on failure. Pi can retry after agent_end,
  # so a later successful assistant message supersedes the earlier outcome.
  defp pi_outcome(stream, %{"stopReason" => reason} = message)
       when reason in ["error", "aborted", "length"] do
    error =
      non_blank(message["errorMessage"]) ||
        "Pi stopped before completing the response (#{reason})."

    %{stream | result_error: error, final_text: nil}
  end

  defp pi_outcome(stream, %{"stopReason" => reason}) when reason in ["stop", "toolUse"],
    do: %{stream | result_error: nil, final_text: nil}

  defp pi_outcome(stream, _message), do: stream

  # ===========================================================================
  # Shared Formatting & Extraction Helpers
  # ===========================================================================

  defp classify_tool_kind(name) when is_binary(name) do
    lower = String.downcase(name)

    cond do
      lower in ["bash", "run_command", "command_execution", "shell", "terminal"] ->
        "command"

      lower in [
        "read",
        "edit",
        "write",
        "read_file",
        "edit_file",
        "write_file",
        "multi_replace_file_content",
        "sed_file",
        "notebook_edit",
        "notebookedit",
        "file_change"
      ] ->
        "file"

      lower in [
        "grep",
        "glob",
        "find",
        "ls",
        "list_dir",
        "grep_search",
        "find_by_name",
        "search_web",
        "websearch",
        "web_search",
        "local_search"
      ] ->
        "search"

      String.starts_with?(lower, "mcp__") or lower in ["call_mcp_tool", "mcp_tool_call"] ->
        "mcp"

      true ->
        "tool"
    end
  end

  defp classify_tool_kind(_), do: "tool"

  defp format_tool_label(name, params) when is_map(params) do
    lower = String.downcase(to_string(name))

    detail =
      cond do
        lower in ["bash", "run_command", "shell"] ->
          cmd = params["command"] || params["CommandLine"] || params["cmd"]
          if is_binary(cmd), do: clean_shell_command(cmd), else: nil

        lower in ["read", "edit", "write", "read_file", "edit_file", "write_file", "sed_file"] ->
          path =
            params["file_path"] || params["path"] || params["Path"] || params["TargetFile"]

          if is_binary(path), do: "#{name} #{Path.basename(path)}", else: nil

        lower in [
          "grep",
          "grep_search",
          "glob",
          "find",
          "find_by_name",
          "ls",
          "list_dir",
          "local_search"
        ] ->
          q =
            params["pattern"] || params["query"] || params["Query"] || params["Pattern"] ||
              params["path"] || params["DirectoryPath"]

          if is_binary(q), do: "#{name}: #{q}", else: nil

        lower in ["websearch", "web_search", "search_web"] ->
          q = params["query"] || params["Query"]
          if is_binary(q), do: "Search: #{q}", else: nil

        lower == "call_mcp_tool" ->
          server = params["ServerName"]
          tool = params["ToolName"]

          if is_binary(server) and is_binary(tool),
            do: "#{server}: #{tool}",
            else: tool

        true ->
          nil
      end

    (detail || to_string(name))
    |> truncate_chars(@max_activity_label_chars)
  end

  defp format_tool_label(name, _params) do
    name |> to_string() |> truncate_chars(@max_activity_label_chars)
  end

  defp clean_shell_command(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    case Regex.run(~r/^(?:\/bin\/)?(?:zsh|bash|sh)\s+-l?c\s+(.+)$/s, trimmed) do
      [_, inner] -> inner |> String.trim() |> unwrap_matching_quotes()
      _ -> trimmed
    end
  end

  defp clean_shell_command(other), do: to_string(other)

  defp unwrap_matching_quotes(str) when byte_size(str) >= 2 do
    first = String.first(str)
    last = String.last(str)

    if first == last and first in ["'", "\""] do
      String.slice(str, 1, String.length(str) - 2)
    else
      str
    end
  end

  defp unwrap_matching_quotes(str), do: str

  defp parse_command_exit_code(output) when is_binary(output) do
    case Regex.run(~r/Command exited with code (\d+)/, output) do
      [_, code] -> String.to_integer(code)
      _ -> nil
    end
  end

  defp parse_command_exit_code(_), do: nil

  defp extract_text_field(%{"text" => text}) when is_binary(text), do: text

  defp extract_text_field(%{"content" => content}) when is_list(content) do
    content
    |> Enum.flat_map(fn
      %{"text" => t} when is_binary(t) -> [t]
      _ -> []
    end)
    |> Enum.join("\n")
  end

  defp extract_text_field(_), do: nil

  defp extract_content_text(content) when is_binary(content), do: content

  defp extract_content_text(content) when is_list(content) do
    content
    |> Enum.flat_map(fn
      %{"type" => "text", "text" => t} when is_binary(t) -> [t]
      %{"text" => t} when is_binary(t) -> [t]
      t when is_binary(t) -> [t]
      _ -> []
    end)
    |> Enum.join("\n")
  end

  defp extract_content_text(%{} = map) do
    extract_content_text(map["content"] || map["text"]) || Jason.encode!(map)
  end

  defp extract_content_text(_), do: nil

  defp extract_pi_tool_result(nil), do: nil
  defp extract_pi_tool_result(str) when is_binary(str), do: str

  defp extract_pi_tool_result(%{"content" => content}) when is_list(content),
    do: extract_content_text(content)

  defp extract_pi_tool_result(%{} = map) do
    case Jason.encode(map, pretty: true) do
      {:ok, json} -> json
      _ -> inspect(map)
    end
  end

  defp extract_pi_tool_result(other), do: inspect(other)

  defp summarize_tool_output(nil, true), do: "Failed"
  defp summarize_tool_output(nil, false), do: "Completed"

  defp summarize_tool_output(output, failed?) when is_binary(output) do
    first_line =
      output
      |> String.split("\n", trim: true)
      |> List.first()

    cond do
      is_binary(first_line) and String.trim(first_line) != "" ->
        truncate_chars(String.trim(first_line), @max_activity_summary_chars)

      failed? ->
        "Failed"

      true ->
        "Completed"
    end
  end

  defp summarize_tool_output(_, failed?), do: if(failed?, do: "Failed", else: "Completed")

  defp format_tool_payload(nil, _max), do: nil
  defp format_tool_payload("", _max), do: nil

  defp format_tool_payload(val, max) when is_binary(val), do: format_tool_text(val, max)

  defp format_tool_payload(val, max) do
    case Jason.encode(val, pretty: true) do
      {:ok, json} -> format_tool_text(json, max)
      _ -> format_tool_text(inspect(val), max)
    end
  end

  defp format_tool_text(nil, _max), do: nil

  defp format_tool_text(text, max) when is_binary(text) do
    trimmed = String.trim_trailing(text)

    cond do
      trimmed == "" -> nil
      byte_size(trimmed) <= max -> trimmed
      true -> truncate_bytes(trimmed, max) <> "\n… [truncated]"
    end
  end

  defp format_tool_text(other, max), do: format_tool_text(inspect(other), max)

  defp record_stderr(stream, line) do
    stderr_lines =
      [line | stream.stderr_lines]
      |> Enum.take(@max_stderr_lines)

    %{stream | stderr_lines: stderr_lines}
  end

  @doc false
  def redactor([]), do: nil

  def redactor(secrets) do
    # Keep credentials out of the printable runner state.
    split = fn text ->
      held =
        Enum.reduce(secrets, 0, fn secret, longest ->
          max(longest, prefix_length(text, secret, min(byte_size(text), byte_size(secret) - 1)))
        end)

      size = byte_size(text) - held
      {binary_part(text, 0, size), binary_part(text, size, held)}
    end

    {:binary.compile_pattern(secrets), split}
  end

  defp prefix_length(_text, _secret, 0), do: 0

  defp prefix_length(text, secret, size) do
    if binary_part(text, byte_size(text) - size, size) == binary_part(secret, 0, size),
      do: size,
      else: prefix_length(text, secret, size - 1)
  end

  @doc false
  def redact(value, nil), do: value

  def redact(text, {pattern, _}) when is_binary(text),
    do: :binary.replace(text, pattern, "[REDACTED]", [:global])

  def redact(list, redactor) when is_list(list), do: Enum.map(list, &redact(&1, redactor))

  def redact(map, redactor) when is_map(map),
    do: Map.new(map, fn {key, val} -> {redact(key, redactor), redact(val, redactor)} end)

  def redact(other, _), do: other

  defp non_blank(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      _ -> val
    end
  end

  defp non_blank(_), do: nil

  defp truncate_chars(text, max_chars) when is_binary(text) do
    if String.length(text) > max_chars do
      String.slice(text, 0, max_chars - 1) <> "…"
    else
      text
    end
  end

  defp truncate_bytes(text, max_bytes) when byte_size(text) <= max_bytes, do: text

  defp truncate_bytes(text, max_bytes) do
    trim_incomplete_utf8(binary_part(text, 0, max_bytes))
  end

  defp trim_incomplete_utf8(<<>>), do: ""

  defp trim_incomplete_utf8(bin) do
    if String.valid?(bin) do
      bin
    else
      trim_incomplete_utf8(binary_part(bin, 0, byte_size(bin) - 1))
    end
  end
end
