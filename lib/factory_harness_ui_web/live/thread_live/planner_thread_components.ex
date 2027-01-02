defmodule FactoryHarnessUiWeb.ThreadLive.PlannerThreadComponents do
  @moduledoc """
  Right-hand Planner Stream sidebar pane mirroring `RunThreadComponents.run_thread_pane`.

  Renders live or historical normalized events from `PlannerTrace` inside the shared
  `RunStream` dark terminal experience (scope filters, search, bulk tool-tree
  expand/collapse, Thinking toggle, Follow tail lock, and Copy log).
  """

  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUi.{PlannerSelection, Runtime.PlannerTrace}
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  attr :thread, :map, required: true
  attr :message, :map, required: true
  attr :entries, :list, default: []
  attr :planner_active?, :boolean, default: false
  attr :spec_files, :list, default: []
  attr :now, :any, default: nil

  def planner_thread_pane(assigns) do
    meta = assigns.message.metadata || %{}
    mode = meta["mode"] || "full"
    state = meta["state"] || "running"
    live? = state == "running" and assigns.planner_active?
    steps = if is_list(meta["steps"]), do: meta["steps"], else: []
    outputs = if is_list(meta["outputs"]), do: meta["outputs"], else: []
    existing_names = MapSet.new(assigns.spec_files || [], & &1.name)

    entries =
      case assigns.entries do
        list when is_list(list) and list != [] ->
          list

        _ ->
          fallback_entries_from_meta(meta)
      end

    planner_harness = meta["planner"] || PlannerSelection.harness(assigns.thread.planner)
    planner_model = meta["model"] || PlannerSelection.model(assigns.thread.planner)
    planner_reasoning = meta["reasoning"]
    harness_label = PlannerSelection.harness_name(planner_harness)

    tool_count =
      max(
        Enum.count(entries, &(&1.type == :tool)),
        if(is_integer(meta["tool_count"]), do: meta["tool_count"], else: 0)
      )

    error_count =
      Enum.count(entries, fn
        %{type: :error} -> true
        %{type: :tool, status: "failed"} -> true
        _ -> false
      end)

    tree_count =
      Enum.count(entries, fn
        %{type: :tool} -> true
        %{type: :thinking} -> true
        _ -> false
      end)

    thinking_count = Enum.count(entries, &(&1.type == :thinking))
    elapsed_ms = compute_elapsed_ms(meta, live?, assigns.now || DateTime.utc_now())

    assigns =
      assigns
      |> assign(:meta, meta)
      |> assign(:mode, mode)
      |> assign(:state, state)
      |> assign(:live?, live?)
      |> assign(:steps, steps)
      |> assign(:outputs, outputs)
      |> assign(:existing_names, existing_names)
      |> assign(:entries, entries)
      |> assign(:title, Helpers.lifecycle_mode_title(mode))
      |> assign(:state_label, Helpers.lifecycle_state_label(state))
      |> assign(:stop_label, Helpers.lifecycle_stop_label(mode))
      |> assign(:harness_label, harness_label)
      |> assign(:planner_model, planner_model)
      |> assign(:planner_reasoning, planner_reasoning)
      |> assign(:tool_count, tool_count)
      |> assign(:error_count, error_count)
      |> assign(:tree_count, tree_count)
      |> assign(:thinking_count, thinking_count)
      |> assign(:elapsed_ms, elapsed_ms)

    ~H"""
    <section
      id="planner-thread-pane"
      aria-label={"#{@title} stream"}
      class="flex min-h-0 flex-1 flex-col bg-white"
    >
      <header class="shrink-0 px-4 pt-3 pb-2.5">
        <div class="flex items-center justify-between gap-2">
          <div class="flex min-w-0 items-center gap-2">
            <span
              class={[
                "h-2 w-2 shrink-0 rounded-full",
                @live? && "bg-[#52D19A] animate-pulse",
                @state == "completed" && "bg-pine",
                @state == "failed" && "bg-error-fg",
                (@state not in ["completed", "failed"] and not @live?) && "bg-waypoint"
              ]}
              aria-hidden="true"
            ></span>
            <h2
              id="planner-thread-heading"
              tabindex="-1"
              class="truncate font-display text-[15.5px] font-bold tracking-[-0.01em] text-ink outline-none"
            >
              {@title} · {@state_label}
            </h2>
          </div>

          <div class="flex shrink-0 items-center gap-1.5">
            <button
              :if={@live?}
              id="planner-thread-stop"
              type="button"
              phx-click="stop_planning"
              class="inline-flex h-7 cursor-pointer items-center rounded-[7px] border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
            >
              {@stop_label}
            </button>
            <button
              id="planner-thread-close"
              type="button"
              phx-click="close_planner_thread"
              aria-label="Close Planner Stream"
              title="Close planner stream"
              class="flex h-8 w-8 cursor-pointer items-center justify-center rounded-[7px] text-ink-2 transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                width="16"
                height="16"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                stroke-width="2"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <path d="M18 6 6 18" />
                <path d="m6 6 12 12" />
              </svg>
            </button>
          </div>
        </div>

        <div class="mt-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 font-mono text-[11px] text-muted">
          <span class="truncate">
            {@harness_label}<span :if={@planner_model}> · {@planner_model}</span><span :if={
              @planner_reasoning
            }> ({@planner_reasoning})</span>
          </span>
          <span :if={@tool_count > 0} aria-hidden="true">·</span>
          <span :if={@tool_count > 0} class="tabular-nums">
            {if @tool_count == 1, do: "1 tool", else: "#{@tool_count} tools"}
          </span>
          <span :if={@elapsed_ms} aria-hidden="true">·</span>
          <span :if={@elapsed_ms} class="tabular-nums">
            {Helpers.format_duration_ms(@elapsed_ms)}
          </span>
        </div>
      </header>

      <details
        :if={@steps != []}
        id={"planner-step-strip-#{@message.id}"}
        phx-mounted={JS.ignore_attributes("open")}
        class="mx-3 mb-2 shrink-0 rounded-[8px] border border-hairline bg-canvas px-3 py-1.5 text-[12.5px]"
      >
        <summary class="cursor-pointer font-medium text-ink">
          {step_strip_summary(@steps)}
        </summary>
        <ol class="mt-2 space-y-1">
          <li
            :for={step <- @steps}
            class="flex items-center justify-between gap-2"
          >
            <span class="min-w-0 truncate text-ink-2">
              {step["index"]}. {step["label"]}
            </span>
            <span class="flex shrink-0 items-center gap-2 font-mono text-[11.5px] text-muted">
              <button
                :if={
                  is_binary(step["output_file"]) and
                    (step["file_written"] == true or
                       MapSet.member?(@existing_names, step["output_file"]))
                }
                type="button"
                phx-click="open_file"
                phx-value-filename={step["output_file"]}
                class="cursor-pointer rounded border border-pine-border bg-pine-bg px-1.5 py-0.5 text-[11px] font-semibold text-pine-fg hover:underline"
              >
                {step["output_file"]}
              </button>
              <span>{step["status"]}</span>
              <span :if={dur = Helpers.format_duration_ms(step["duration_ms"])}>
                {dur}
              </span>
            </span>
          </li>
        </ol>
      </details>

      <div
        :if={@outputs != []}
        id={"planner-thread-outputs-#{@message.id}"}
        class="mx-3 mb-2 flex shrink-0 flex-wrap items-center gap-1.5 text-[12px]"
      >
        <span class="font-mono text-[11px] font-medium text-muted">Outputs:</span>
        <%= for output <- @outputs do %>
          <%= cond do %>
            <% output["kind"] == "spec_file" and is_binary(output["filename"]) -> %>
              <button
                type="button"
                phx-click="open_file"
                phx-value-filename={output["filename"]}
                class="inline-flex h-6 cursor-pointer items-center gap-1 rounded-control border border-pine-border bg-pine-bg px-2 font-mono text-[11.5px] font-semibold text-pine-fg hover:underline"
              >
                {output["label"] || output["filename"]}
              </button>
            <% is_binary(output["url"]) -> %>
              <.link
                patch={output["url"]}
                class="inline-flex h-6 items-center gap-1 rounded-control border border-pine-border bg-pine-bg px-2 font-mono text-[11.5px] font-semibold text-pine-fg hover:underline"
              >
                {output["label"] || "Output"}
              </.link>
            <% true -> %>
          <% end %>
        <% end %>
      </div>

      <div class="flex min-h-0 min-w-0 flex-1 flex-col px-3 pb-2.5">
        <div
          id={"planner-stream-#{@message.id}"}
          phx-hook="RunStream"
          data-run-id={"planner-#{@message.id}"}
          class="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden rounded-[10px] bg-term-bg font-mono text-[13.5px] leading-[1.45] text-term-ink shadow-[0_2px_12px_rgba(19,32,48,0.12)] [color-scheme:dark] [&_[hidden]]:!hidden [&_:focus-visible]:outline-2 [&_:focus-visible]:outline-offset-1 [&_:focus-visible]:outline-term-blue motion-reduce:[&_*]:!animate-none motion-reduce:[&_*]:!transition-none"
        >
          <div
            class="flex flex-none flex-wrap items-center justify-between gap-x-2 gap-y-1.5 border-b border-term-border bg-term-bar px-3 py-1.5 text-[11.5px] leading-[1.45] text-term-muted"
            data-rs-strip
          >
            <div
              class="flex flex-wrap items-center gap-1"
              role="group"
              aria-label="Filter stream entries"
            >
              <button
                :for={
                  {key, label} <- [
                    {"all", "All"},
                    {"tools", "Tools"},
                    {"errors", "Errors"}
                  ]
                }
                type="button"
                class={scope_btn_class()}
                data-rs-scope-btn={key}
                aria-pressed={if key == "all", do: "true", else: "false"}
              >
                <span>{label}</span>
                <span
                  :if={key == "errors"}
                  class="font-semibold text-term-coral"
                  data-rs-error-count
                  hidden={@error_count == 0}
                >
                  {@error_count}
                </span>
              </button>
            </div>

            <div class="flex flex-wrap items-center gap-1.5">
              <label class="relative inline-flex w-[140px] max-w-full items-center">
                <span class="sr-only select-none" data-rs-sr>Filter stream output</span>
                <span
                  class="pointer-events-none absolute left-2 select-none text-[11.5px] text-term-faint"
                  aria-hidden="true"
                >
                  /
                </span>
                <input
                  type="search"
                  id={"planner-stream-search-#{@message.id}"}
                  class="h-6 w-[104px] max-w-full rounded-[5px] border border-term-border bg-term-bg pl-5 pr-2 text-[11.5px] leading-[1.2] text-term-ink outline-none transition-[width,border-color] duration-150 ease-out placeholder:text-term-faint focus:w-[140px] focus:border-term-blue focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-term-blue"
                  placeholder="Filter…"
                  aria-label="Filter stream output"
                  autocomplete="off"
                  data-rs-search
                />
              </label>

              <button
                type="button"
                class={action_btn_class(:bulk)}
                data-rs-bulk
                disabled={@tree_count == 0}
                aria-disabled={if @tree_count == 0, do: "true", else: "false"}
                aria-pressed="false"
                aria-label="Expand all tool trees"
                title="Expand or collapse all tool and thinking blocks (Ctrl+O)"
              >
                <span data-rs-bulk-label>Tools</span>
                <span class="text-[10.5px] leading-none text-term-faint">^O</span>
              </button>

              <button
                type="button"
                class={action_btn_class(:thinking)}
                data-rs-thinking
                disabled={@thinking_count == 0}
                aria-disabled={if @thinking_count == 0, do: "true", else: "false"}
                aria-pressed={if @thinking_count > 0, do: "true", else: "false"}
                title={
                  if @thinking_count > 0,
                    do: "Show or hide reasoning blocks (Ctrl+T)",
                    else: "No reasoning blocks streamed yet"
                }
              >
                <span>Thinking</span>
                <span class="text-[10.5px] leading-none text-term-faint">^T</span>
              </button>

              <button
                type="button"
                class={action_btn_class(:follow)}
                data-rs-follow
                aria-pressed="true"
                title="Lock scroll to live stream tail"
              >
                <span aria-hidden="true">↓</span>
                <span>Follow</span>
              </button>

              <button
                type="button"
                class={action_btn_class(:default)}
                data-rs-copy-log
                title="Copy plain text transcript"
              >
                Copy log
              </button>
            </div>
          </div>

          <div
            class="@container min-h-0 min-w-0 flex-1 overflow-y-auto overflow-x-hidden bg-term-bg px-3.5 py-2.5 text-[13.5px] leading-[1.45] text-term-ink [overflow-wrap:anywhere] [scrollbar-color:#3b3f3b_transparent] [scrollbar-width:thin] focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-term-blue"
            role="log"
            tabindex="0"
            aria-label={"#{@title} stream log"}
            data-rs-log
          >
            <ol
              aria-label={"#{@title} stream entries"}
              class="m-0 flex list-none flex-col gap-2 p-0"
              data-rs-list
            >
              <li
                :if={@entries == []}
                class="grid grid-cols-[20px_minmax(0,1fr)] items-baseline gap-x-2 px-2.5 py-2 text-[12.5px] leading-[1.45] text-term-dim"
                data-rs-empty
              >
                <span class="inline-block min-w-0 select-none text-term-faint" aria-hidden="true">
                  ❯
                </span>
                <span>
                  {if @live?,
                    do: "Waiting for #{@harness_label} output…",
                    else: "No streamed events recorded for this turn."}
                </span>
              </li>

              <li
                :for={entry <- @entries}
                id={"planner-stream-entry-#{@message.id}-#{entry_dom_id(entry.id)}"}
                class="flex min-w-0 flex-col gap-1"
                data-rs-message
              >
                <.stream_entry entry={entry} live?={@live?} />
              </li>
            </ol>

            <div class="py-8 text-center text-[12.5px] text-term-dim" data-rs-no-match hidden>
              <p class="m-0 mb-2">No stream entries match the current filter.</p>
              <button
                type="button"
                class="cursor-pointer bg-transparent p-0 text-[12.5px] text-term-blue hover:underline"
                data-rs-clear-filter
              >
                Clear filter
              </button>
            </div>
          </div>

          <div
            class="flex flex-none justify-center border-t border-term-border bg-term-bg px-3.5 py-1.5"
            data-rs-jump-dock
            hidden
          >
            <button
              type="button"
              class="inline-flex h-[26px] cursor-pointer items-center justify-center gap-1.5 rounded-pill border border-term-green/40 bg-term-add px-3 text-[11.5px] font-medium leading-none text-term-green hover:bg-term-hover"
              data-rs-jump
            >
              <span aria-hidden="true">↓</span>
              <span>Jump to latest</span>
            </button>
          </div>
          <span
            class="flex-none bg-term-bg px-3.5 py-1.5 text-term-ink [overflow-wrap:anywhere] empty:p-0"
            role="status"
            aria-live="polite"
            data-rs-announcer
          ></span>
        </div>
      </div>

      <footer class="shrink-0 bg-white px-3 pt-1.5 pb-3 text-[12.5px] text-muted">
        <p :if={@live?} class="m-0 flex items-center gap-2 text-ink-2">
          <span class="h-2 w-2 rounded-full bg-[#52D19A] animate-pulse" aria-hidden="true"></span>
          <span>Streaming live from {@harness_label}…</span>
        </p>
        <p :if={not @live? and @state == "completed"} class="m-0 text-ink-2">
          Completed · Saved stream transcript.
        </p>
        <p :if={not @live? and @state == "failed"} class="m-0 text-error-fg">
          Failed · {@meta["error"] || "Planner exited with an error."}
        </p>
        <p :if={not @live? and @state == "cancelled"} class="m-0 text-ink-2">
          Stopped by user.
        </p>
      </footer>
    </section>
    """
  end

  # --- Individual stream entry renderers ---

  attr :entry, :map, required: true
  attr :live?, :boolean, default: false

  defp stream_entry(%{entry: %{type: :step}} = assigns) do
    ~H"""
    <div
      data-rs-entry
      data-rs-scope="all"
      data-rs-exempt="true"
      class="flex items-center gap-2 border-y border-term-border/70 bg-term-bar/50 px-2.5 py-1.5 text-[11.5px] text-term-muted"
    >
      <span
        class={[
          "h-1.5 w-1.5 shrink-0 rounded-full",
          @entry.status == "running" && "bg-[#52D19A] animate-pulse",
          @entry.status == "completed" && "bg-term-green",
          @entry.status == "failed" && "bg-term-coral",
          @entry.status not in ["running", "completed", "failed"] && "bg-term-faint"
        ]}
        aria-hidden="true"
      ></span>
      <span class="font-semibold text-term-ink">
        <span :if={@entry.step_index}>{@entry.step_index}. </span>{@entry.label}
      </span>
      <span class="text-term-faint">·</span>
      <span>{@entry.status}</span>
      <span
        :if={dur = Helpers.format_duration_ms(@entry.duration_ms)}
        class="tabular-nums text-term-faint"
      >
        {dur}
      </span>
      <button
        :if={@entry.file_written and is_binary(@entry.output_file)}
        type="button"
        phx-click="open_file"
        phx-value-filename={@entry.output_file}
        class="ml-auto cursor-pointer rounded border border-term-green/40 bg-term-add px-1.5 py-0.5 text-[11px] font-semibold text-term-green hover:underline"
      >
        {@entry.output_file}
      </button>
    </div>
    """
  end

  defp stream_entry(%{entry: %{type: :thinking}} = assigns) do
    ~H"""
    <details
      data-rs-entry
      data-rs-scope="all"
      data-rs-thinking-entry
      data-rs-tree
      data-tree-key={@entry.id}
      class="rounded-[6px] border border-term-border/70 bg-term-surface/60 px-2.5 py-1.5 text-[12px] text-term-muted"
    >
      <summary
        data-rs-tree-summary
        class="flex cursor-pointer list-none items-center gap-2 text-[11.5px] font-medium text-term-dim hover:text-term-ink"
      >
        <span class="select-none text-term-faint" aria-hidden="true">◇</span>
        <span>Thinking</span>
        <span class="min-w-0 flex-1 truncate font-normal text-term-faint">
          {first_line(@entry.text)}
        </span>
      </summary>
      <div
        data-rs-tree-children
        class="mt-1.5 border-t border-term-border/60 pt-1.5"
      >
        <pre
          data-rs-tree-child
          data-rs-literal
          class="m-0 whitespace-pre-wrap break-words font-mono text-[12px] leading-[1.45] text-term-muted"
        >{@entry.text}</pre>
      </div>
    </details>
    """
  end

  defp stream_entry(%{entry: %{type: :tool}} = assigns) do
    scopes =
      if assigns.entry.status == "failed",
        do: "all tools errors",
        else: "all tools"

    assigns = assign(assigns, :scopes, scopes)

    ~H"""
    <details
      data-rs-entry
      data-rs-scope={@scopes}
      data-rs-tree
      data-tree-key={@entry.id}
      class={[
        "rounded-[6px] border bg-term-surface px-2.5 py-1.5 text-[12.5px]",
        @entry.status == "failed" && "border-term-coral/50",
        @entry.status != "failed" && "border-term-border"
      ]}
    >
      <summary
        data-rs-tree-summary
        class="flex cursor-pointer list-none items-center gap-2 text-[12px]"
      >
        <span class={[
          "shrink-0 font-bold",
          @entry.status == "running" && "text-term-amber",
          @entry.status == "completed" && "text-term-green",
          @entry.status == "failed" && "text-term-coral"
        ]}>
          {tool_glyph(@entry.status)}
        </span>
        <span class="shrink-0 rounded bg-term-bar px-1.5 py-0.5 text-[10.5px] font-medium text-term-muted">
          {tool_kind_label(@entry.kind)}
        </span>
        <span class="min-w-0 flex-1 truncate text-term-ink" title={@entry.label}>
          {@entry.label}
        </span>
        <span
          :if={is_binary(@entry.summary) and @entry.summary != ""}
          class={[
            "shrink-0 text-[11px]",
            @entry.status == "failed" && "text-term-coral",
            @entry.status != "failed" && "text-term-faint"
          ]}
        >
          {@entry.summary}
        </span>
      </summary>

      <div
        :if={@entry.input || @entry.output}
        data-rs-tree-children
        class="mt-2 space-y-2 border-t border-term-border/70 pt-2 text-[12px]"
      >
        <div :if={is_binary(@entry.input) and @entry.input != ""} data-rs-tree-child>
          <p class="m-0 mb-1 text-[10.5px] uppercase tracking-wider text-term-faint">Input</p>
          <pre
            data-rs-literal
            class="m-0 max-h-48 overflow-auto rounded bg-term-bg p-2 whitespace-pre-wrap break-words font-mono text-[11.5px] text-term-ink"
          >{@entry.input}</pre>
        </div>

        <div :if={is_binary(@entry.output) and @entry.output != ""} data-rs-tree-child>
          <p class="m-0 mb-1 text-[10.5px] uppercase tracking-wider text-term-faint">Output</p>
          <pre
            data-rs-literal
            class={[
              "m-0 max-h-64 overflow-auto rounded bg-term-bg p-2 whitespace-pre-wrap break-words font-mono text-[11.5px]",
              @entry.status == "failed" && "text-term-coral",
              @entry.status != "failed" && "text-term-muted"
            ]}
          >{@entry.output}</pre>
        </div>
      </div>
    </details>
    """
  end

  defp stream_entry(%{entry: %{type: :assistant}} = assigns) do
    ~H"""
    <div
      data-rs-entry
      data-rs-scope="all"
      data-rs-row
      class="group relative rounded-[6px] border-l-[3px] border-l-term-green/70 bg-term-surface/40 px-3 py-2 font-sans text-[13px] leading-[1.55] text-term-ink"
    >
      <div class="mb-1 flex items-center justify-between gap-2 font-mono text-[10.5px] text-term-faint">
        <span>Response</span>
        <button
          type="button"
          data-rs-copy-row
          class="cursor-pointer rounded bg-transparent px-1.5 py-0.5 text-[10.5px] text-term-muted opacity-0 transition-opacity hover:bg-term-hover hover:text-term-ink group-hover:opacity-100 focus:opacity-100"
        >
          Copy
        </button>
      </div>
      <div
        data-rs-copy-source
        data-rs-literal
        class="whitespace-pre-wrap break-words"
      >
        {@entry.text}
      </div>
    </div>
    """
  end

  defp stream_entry(%{entry: %{type: :error}} = assigns) do
    ~H"""
    <div
      data-rs-entry
      data-rs-scope="all errors"
      data-rs-row
      role="alert"
      class="rounded-[6px] border border-term-coral/50 bg-term-coral/10 px-3 py-2 text-[12.5px] text-term-coral"
    >
      <p class="m-0 mb-0.5 text-[10.5px] font-semibold uppercase tracking-wider">Error</p>
      <pre data-rs-diagnostic class="m-0 whitespace-pre-wrap break-words font-mono text-[12px]">{@entry.message}</pre>
    </div>
    """
  end

  defp stream_entry(assigns), do: ~H""

  # --- Helpers ---

  defp fallback_entries_from_meta(meta) do
    tool_events =
      (meta["tool_activities"] || [])
      |> Enum.filter(&is_map/1)
      |> Enum.map(fn act ->
        %{
          "type" => if(act["status"] == "running", do: "tool_started", else: "tool_completed"),
          "step_id" => act["step_id"] || "step",
          "id" => act["id"] || "tool",
          "kind" => act["kind"] || "tool",
          "tool_name" => act["label"] || "tool",
          "label" => act["label"] || "Tool call",
          "status" => act["status"] || "completed",
          "exit_code" => act["exit_code"],
          "summary" => act["summary"]
        }
      end)

    preview_events =
      case meta["live_preview"] do
        text when is_binary(text) and text != "" ->
          [
            %{
              "type" => "assistant_message",
              "step_id" => "step",
              "block_id" => "preview",
              "text" => text
            }
          ]

        _ ->
          []
      end

    PlannerTrace.reduce_entries(tool_events ++ preview_events)
  end

  defp step_strip_summary(steps) do
    total = length(steps)
    done = Enum.count(steps, &(&1["status"] == "completed"))
    running = Enum.find(steps, &(&1["status"] == "running"))

    cond do
      running ->
        "Step #{running["index"]} of #{total} · #{running["label"]}"

      done == total and total > 0 ->
        if total == 1, do: "1 step completed", else: "#{total} steps completed"

      true ->
        "#{done}/#{total} steps"
    end
  end

  defp compute_elapsed_ms(meta, live?, now) do
    with started when is_binary(started) <- meta["started_at"],
         {:ok, started_dt, _} <- DateTime.from_iso8601(started) do
      end_dt =
        cond do
          live? ->
            now

          is_binary(meta["finished_at"]) ->
            case DateTime.from_iso8601(meta["finished_at"]) do
              {:ok, dt, _} -> dt
              _ -> now
            end

          true ->
            now
        end

      max(DateTime.diff(end_dt, started_dt, :millisecond), 0)
    else
      _ -> nil
    end
  end

  defp entry_dom_id(id) when is_binary(id) do
    String.replace(id, ~r/[^A-Za-z0-9_-]/, "-")
  end

  defp entry_dom_id(id), do: to_string(id)

  defp first_line(text) when is_binary(text) do
    text |> String.split(~r/\r?\n/, parts: 2) |> hd() |> String.trim()
  end

  defp first_line(_), do: ""

  defp tool_glyph("running"), do: "●"
  defp tool_glyph("completed"), do: "✓"
  defp tool_glyph("failed"), do: "✗"
  defp tool_glyph(_), do: "•"

  defp tool_kind_label("command"), do: "Command"
  defp tool_kind_label("file"), do: "File"
  defp tool_kind_label("edit"), do: "File"
  defp tool_kind_label("search"), do: "Search"
  defp tool_kind_label("mcp"), do: "MCP"
  defp tool_kind_label(_), do: "Tool"

  defp scope_btn_class do
    "inline-flex h-6 cursor-pointer items-center gap-1 rounded-[5px] border border-transparent bg-transparent px-2 text-[11.5px] font-medium text-term-muted transition-colors hover:bg-term-hover hover:text-term-ink aria-pressed:border-term-border aria-pressed:bg-term-bg aria-pressed:text-term-ink"
  end

  defp action_btn_class(:follow) do
    "inline-flex h-6 cursor-pointer items-center gap-1 rounded-[5px] border border-term-border bg-term-bg px-2 text-[11.5px] font-medium text-term-muted transition-colors hover:bg-term-hover hover:text-term-ink aria-pressed:border-term-green/40 aria-pressed:bg-term-add aria-pressed:text-term-green"
  end

  defp action_btn_class(:thinking) do
    "inline-flex h-6 cursor-pointer items-center gap-1 rounded-[5px] border border-term-border bg-term-bg px-2 text-[11.5px] font-medium text-term-muted transition-colors hover:bg-term-hover hover:text-term-ink aria-pressed:border-term-blue/40 aria-pressed:text-term-blue disabled:cursor-not-allowed disabled:opacity-45"
  end

  defp action_btn_class(_) do
    "inline-flex h-6 cursor-pointer items-center gap-1 rounded-[5px] border border-term-border bg-term-bg px-2 text-[11.5px] font-medium text-term-muted transition-colors hover:bg-term-hover hover:text-term-ink aria-pressed:border-term-blue/40 aria-pressed:text-term-blue disabled:cursor-not-allowed disabled:opacity-45"
  end
end
