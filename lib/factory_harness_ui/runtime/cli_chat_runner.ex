defmodule FactoryHarnessUi.Runtime.CliChatRunner do
  @moduledoc """
  Streaming local CLI chat runner for `@claude`, `@codex`, `@agy`, and `@pi`
  tags in main channels and visual side threads.

  - Runs in **read-only inspection mode** by default (can inspect local repo,
    thread docs, and the canonical read-only transcript; cannot silently mutate
    repository files during chat).
  - Maintains per-`(thread, scope, model_key)` persistent local sessions in
    `ModelThreadSession`, resuming warm CLI sessions with ONLY the unseen delta
    prompt from `ThreadContext.build_for_cli/4` and falling back transparently
    to a cold start for a missing or expired session.
  - Streams normalized events through `PlannerStream` & `PlannerTrace` so
    live tool/thinking traces can be opened in the Planner Stream sidebar.
  - Enforces `Sync.Policy.permit_local_execution/1` and supports deterministic
    testing via `:cli_cmd_fun` (in `opts` or app env `:cli_chat_cmd_fun`).
  """

  alias FactoryHarnessUi.{
    PlannerSelection,
    RuntimeConfig,
    Threads,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.{PlannerStream, PlannerTrace, ThreadContext}
  alias FactoryHarnessUi.UserTools.Agent, as: ToolAgent
  alias FactoryHarnessUi.UserTools.Gateway
  alias FactoryHarnessUi.Threads.{ModelThreadSession, Thread, Transcript}

  @default_timeout_ms 180_000

  @doc """
  Runs a single local CLI chat turn for `model_key` (e.g. `"claude"`,
  `"claude:opus"`, `"codex:gpt-5.4"`, `"agy:gemini-3.5-pro"`, `"pi:..."`),
  persists the assistant reply into `thread`, and updates `ModelThreadSession`.
  """
  @spec run_turn(Thread.t(), String.t(), String.t(), keyword()) ::
          {:ok, Threads.Message.t()} | {:error, term()}
  def run_turn(%Thread{} = thread, model_key, prompt, opts \\ [])
      when is_binary(model_key) and is_binary(prompt) do
    scope = opts[:scope_parent_id] || opts[:reply_to_message_id]
    # A CLI session is stateful. Only serialize turns that share that session.
    lock = {{__MODULE__, thread.id, scope, model_key}, self()}
    :global.trans(lock, fn -> do_run_turn(thread, model_key, prompt, opts) end, [node()])
  end

  defp do_run_turn(thread, model_key, prompt, opts) do
    with :ok <- FactoryHarnessUi.Sync.Policy.permit_local_execution(thread),
         {:ok, selection} <- PlannerSelection.parse(model_key) do
      workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace!(thread.workspace_id)
      opts = Keyword.put(opts, :workspace, workspace)

      scope_parent_id =
        Keyword.get(opts, :scope_parent_id) || Keyword.get(opts, :reply_to_message_id)

      summoned_alias = Keyword.get(opts, :summoned_alias) || selection.harness
      asked_by = Keyword.get(opts, :sender_name)

      build_opts =
        opts
        |> Keyword.put(:workspace, workspace)
        |> Keyword.put(:scope_parent_id, scope_parent_id)
        |> Keyword.put(:summoned_alias, summoned_alias)

      {mode, session_id, built_prompt, meta} =
        case ThreadContext.build_for_cli(thread, model_key, prompt, build_opts) do
          {:resume, sid, p, m} -> {:resume, sid, p, m}
          {:fresh, p, m} -> {:fresh, nil, p, m}
        end

      fresh_id = fn ->
        if selection.harness == "pi",
          do: pi_session_file(thread, scope_parent_id, model_key, opts)
      end

      effective_sid = session_id || fresh_id.()

      {final_result, final_mode, final_sid} =
        try do
          result =
            if current_prompt?(thread, opts[:trigger_message_id], prompt) do
              execute_cli(thread, selection, mode, effective_sid, built_prompt, opts)
            else
              {:error, :unavailable}
            end

          if mode == :resume and stale_session?(result) and
               current_prompt?(thread, opts[:trigger_message_id], prompt) do
            {:fresh, fresh_prompt, _} = ThreadContext.cold_start(thread, prompt, build_opts, meta)
            fresh_sid = fresh_id.()

            {execute_cli(thread, selection, :fresh, fresh_sid, fresh_prompt, opts), :fresh,
             fresh_sid}
          else
            {result, mode, effective_sid}
          end
        after
          if opts[:trigger_message_id], do: File.rm(meta.transcript.path)
        end

      case final_result do
        {:ok, %{content: content, session_id: captured_sid, trace_id: trace_id}} ->
          author = format_cli_author(summoned_alias, selection)
          reply_to_message_id = Keyword.get(opts, :reply_to_message_id)

          metadata =
            %{
              "conversation_reply" => true,
              "cli_chat_reply" => true,
              "harness" => selection.harness,
              "model" => model_key,
              "summoned_alias" => summoned_alias,
              "resumed_session" => final_mode == :resume
            }
            |> maybe_put("trace_id", trace_id)
            |> maybe_put("asked_by", asked_by)
            |> maybe_put("reply_to_message_id", reply_to_message_id)

          with {:ok, message} <-
                 Threads.create_message(thread, %{
                   role: "planner",
                   author: author,
                   kind: "chat",
                   body: content,
                   metadata: metadata
                 }) do
            saved_sid =
              cond do
                selection.harness == "pi" -> final_sid
                is_binary(captured_sid) and captured_sid != "" -> captured_sid
                final_mode == :resume -> session_id
                true -> nil
              end

            _ =
              ThreadContext.record_turn(
                thread,
                scope_parent_id,
                model_key,
                selection.harness,
                Map.put(meta, :external_session_id, saved_sid),
                message
              )

            {:ok, message}
          end

        {:error, reason} ->
          ModelThreadSession.cancel_turn(thread.id, meta.turn_token)
          {:error, reason}
      end
    end
  end

  @doc """
  Builds read-only CLI arguments for `selection` (`claude`, `codex`, `agy`, `pi`),
  including native session resume flags when `mode == :resume`.
  """
  @spec build_cli_args(
          Thread.t(),
          PlannerSelection.selection(),
          :fresh | :resume,
          String.t() | nil,
          String.t(),
          keyword()
        ) :: [String.t()]
  def build_cli_args(%Thread{} = thread, selection, mode, session_id, full_prompt, opts \\ []) do
    model_args =
      case selection.model do
        m when is_binary(m) and m != "" -> ["--model", m]
        _ -> []
      end

    adapter = opts[:tool_adapter]
    tool_args = if adapter, do: adapter.args, else: []
    transcript_dir = Transcript.transcripts_dir(opts)

    dir_args =
      [thread.spec_dir, transcript_dir]
      |> Enum.filter(&(is_binary(&1) and &1 != "" and File.dir?(&1)))
      |> Enum.uniq()
      |> Enum.flat_map(&["--add-dir", &1])

    case selection.harness do
      "claude" ->
        resume_args =
          if mode == :resume and is_binary(session_id) and session_id != "",
            do: ["--resume", session_id],
            else: []

        [
          "-p",
          "--output-format",
          "stream-json",
          "--verbose",
          "--include-partial-messages",
          "--permission-mode",
          "plan"
        ] ++
          resume_args ++
          model_args ++
          dir_args ++
          tool_args ++
          ["--", full_prompt]

      "codex" ->
        cd =
          if is_binary(thread.repo_path) and File.dir?(thread.repo_path),
            do: thread.repo_path,
            else: thread.spec_dir || File.cwd!()

        exec =
          ["exec", "--cd", cd] ++
            tool_args ++ dir_args ++ ["--sandbox", "read-only", "--color", "never"]

        output = ["--json", "--skip-git-repo-check"]

        if mode == :resume and is_binary(session_id) and session_id != "" do
          exec ++ ["resume"] ++ model_args ++ output ++ [session_id, full_prompt]
        else
          exec ++ model_args ++ output ++ [full_prompt]
        end

      "agy" ->
        resume_args =
          if mode == :resume and is_binary(session_id) and session_id != "",
            do: ["--conversation", session_id],
            else: []

        model_args ++
          tool_args ++
          resume_args ++
          dir_args ++
          [
            "--mode",
            "ask",
            "--output-format",
            "stream-json",
            "--print",
            full_prompt
          ]

      "pi" ->
        session_args =
          if is_binary(session_id) and session_id != "",
            do: ["--session", session_id],
            else: ["--no-session"]

        ["-p", "--mode", "json"] ++
          session_args ++
          model_args ++
          tool_args ++ ["--tools", ToolAgent.pi_tools("read,grep,find,ls", adapter), full_prompt]

      _ ->
        ["-p", full_prompt]
    end
  end

  # --- Execution ---

  # The triggering message may have changed while waiting for the session lock.
  defp current_prompt?(_, nil, _), do: true

  defp current_prompt?(thread, id, prompt) do
    case FactoryHarnessUi.Repo.get_by(Threads.Message,
           thread_id: thread.id,
           id: id,
           kind: "chat",
           role: "user"
         ) do
      %{body: ^prompt, deleted_at: nil} -> true
      _ -> false
    end
  end

  defp stale_session?({:error, {:cli_failed, _, text}}) do
    Regex.match?(
      ~r/\b(?:(?:session|conversation|thread) (?:not found|expired|does not exist)|(?:unknown|invalid|expired|no|could not find) (?:session|conversation|thread)\b)/i,
      text
    )
  end

  defp stale_session?(_), do: false

  defp execute_cli(thread, selection, mode, session_id, full_prompt, opts) do
    if selection.harness == "pi" and is_binary(session_id) do
      File.mkdir_p!(Path.dirname(session_id))
    end

    adapter = ToolAgent.prepare(opts[:workspace], selection.harness, thread_id: thread.id)

    try do
      prompt = ToolAgent.prompt(adapter, full_prompt)

      launch_cli(
        thread,
        selection,
        mode,
        session_id,
        prompt,
        Keyword.put(opts, :tool_adapter, adapter)
      )
    after
      Gateway.revoke_token(adapter.token)
    end
  end

  defp launch_cli(thread, selection, mode, session_id, full_prompt, opts) do
    adapter = opts[:tool_adapter]
    env = Enum.map(adapter.env, fn {key, value} -> {to_string(key), to_string(value)} end)
    args = build_cli_args(thread, selection, mode, session_id, full_prompt, opts)
    trace_id = "chat_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    step_id = "chat_#{selection.harness}"

    cd =
      if is_binary(thread.repo_path) and File.dir?(thread.repo_path),
        do: thread.repo_path,
        else: File.cwd!()

    cmd_fun =
      Keyword.get(opts, :cli_cmd_fun) ||
        Application.get_env(:factory_harness_ui, :cli_chat_cmd_fun)

    run_result =
      if is_function(cmd_fun, 3) do
        cmd_fun.(selection.harness, args,
          cd: cd,
          env: env,
          mode: mode,
          session_id: session_id,
          model: selection.model,
          trace_id: trace_id
        )
      else
        run_system_cli(selection.harness, args, cd, env, opts)
      end

    redactor = PlannerStream.redactor(List.wrap(adapter.token))

    case run_result do
      {raw_output, 0} when is_binary(raw_output) ->
        parse_cli_output(
          thread,
          selection,
          step_id,
          trace_id,
          PlannerStream.redact(raw_output, redactor),
          0
        )

      {:ok, raw_output} when is_binary(raw_output) ->
        parse_cli_output(
          thread,
          selection,
          step_id,
          trace_id,
          PlannerStream.redact(raw_output, redactor),
          0
        )

      {raw_output, status} when is_binary(raw_output) and is_integer(status) ->
        {stream, _} =
          consume_all(selection.harness, step_id, PlannerStream.redact(raw_output, redactor))

        err = PlannerStream.final_output(stream, status, nil)

        {:error,
         {:cli_failed, status, if(err != "", do: err, else: "CLI exited with status #{status}")}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp parse_cli_output(_thread, selection, step_id, trace_id, raw_output, status) do
    {stream, events} = consume_all(selection.harness, step_id, raw_output)

    if events != [] do
      _ = PlannerTrace.append(trace_id, events)
    end

    text = PlannerStream.final_output(stream, status, nil) |> String.trim()

    if text != "" do
      {:ok, %{content: text, session_id: stream.session_id, trace_id: trace_id}}
    else
      {:error, :empty_response}
    end
  end

  defp consume_all(harness, step_id, raw_output) do
    stream = PlannerStream.new(harness, step_id)
    {stream, evs1} = PlannerStream.consume_chunk(stream, raw_output)
    {stream, evs2} = PlannerStream.finish(stream, nil)
    {stream, evs1 ++ evs2}
  end

  defp run_system_cli(executable, args, cd, env, opts) do
    case System.find_executable(executable) do
      nil ->
        {:error, {:cli_not_found, executable}}

      bin ->
        timeout = Keyword.get(opts, :timeout_ms, @default_timeout_ms)

        task =
          Task.async(fn ->
            System.cmd(bin, args, cd: cd, env: env, stderr_to_stdout: true)
          end)

        case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
          {:ok, {out, code}} -> {out, code}
          _ -> {:error, :timeout}
        end
    end
  end

  defp pi_session_file(thread, scope_parent_id, model_key, opts) do
    base = Keyword.get(opts, :state_dir) || RuntimeConfig.default_state_dir()
    scope_tag = ModelThreadSession.scope_key(scope_parent_id) |> String.replace(":", "_")

    model_hash =
      :crypto.hash(:sha256, model_key) |> Base.encode16(case: :lower) |> String.slice(0, 10)

    token = (thread.sync_id || "thread-#{thread.id}") |> String.replace(~r/[^a-zA-Z0-9_-]/, "_")

    Path.join([
      base,
      "cli_sessions",
      "pi",
      "#{token}_#{scope_tag}_#{model_hash}_#{Ecto.UUID.generate()}.jsonl"
    ])
  end

  defp format_cli_author(alias_name, selection) do
    label = PlannerSelection.harness_name(selection.harness)

    suffix =
      if is_binary(selection.model) and selection.model != "",
        do: "#{label} (#{selection.model})",
        else: label

    "@#{alias_name} · #{suffix}"
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
