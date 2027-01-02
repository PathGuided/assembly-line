defmodule FactoryHarnessUiWeb.ThreadLive.RunThreadComponents do
  @moduledoc """
  Channel Run card and right-hand Run Thread pane components.
  """
  use FactoryHarnessUiWeb, :html

  alias FactoryHarnessUiWeb.Markdown
  alias FactoryHarnessUiWeb.ThreadLive.Helpers

  attr :message, :map, required: true
  attr :terminal, :boolean, default: false
  attr :custom_emojis, :any, default: %{}

  def chat_body(assigns) do
    {content, diagnostic} = Helpers.chat_parts(assigns.message)
    assigns = assign(assigns, content: content, diagnostic: diagnostic)

    ~H"""
    <Markdown.markdown
      content={@content}
      terminal={@terminal}
      emojis={true}
      custom_emojis={@custom_emojis}
    />
    <div
      :if={@diagnostic}
      data-rs-diagnostic={@terminal}
      data-rs-literal={@terminal}
      class={
        if @terminal,
          do: "mt-1.5 whitespace-pre-wrap text-term-muted [overflow-wrap:anywhere]",
          else: "mt-2 whitespace-pre-wrap break-words"
      }
      phx-no-format
    >{@diagnostic}</div>
    """
  end

  # --- Channel Run card ---

  attr :thread, :map, required: true
  attr :run, :map, required: true
  attr :messages, :list, required: true
  attr :latest_run, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :now, :any, default: nil
  attr :primary_cta, :atom, required: true
  attr :sidebar_mode, :atom, default: nil
  attr :sidebar_run_id, :integer, default: nil
  attr :focus?, :boolean, default: false

  def run_card(assigns) do
    now = assigns.now || DateTime.utc_now()
    thread_messages = Helpers.run_thread_messages(assigns.messages, assigns.run)
    live? = Helpers.live_run?(assigns.run, assigns.latest_run, assigns.run_active?)
    strip = Helpers.step_strip(assigns.run, thread_messages, live?)
    pending = if live?, do: Helpers.active_decision_message(thread_messages, assigns.latest_run)

    pending_data = if pending, do: Helpers.decision_data(pending, assigns.latest_run), else: nil
    replies = length(thread_messages)
    stop_reason = Helpers.run_stop_reason(assigns.run, assigns.messages)

    activity =
      if is_nil(stop_reason), do: Helpers.run_latest_activity(assigns.run, thread_messages)

    relative = Helpers.run_relative_time(assigns.run, thread_messages, now)

    path =
      "/workspaces/#{assigns.thread.workspace_id}/threads/#{assigns.thread.id}?run=#{assigns.run.id}"

    assigns =
      assigns
      |> assign(:thread_messages, thread_messages)
      |> assign(:live?, live?)
      |> assign(:strip, strip)
      |> assign(:pending_data, pending_data)
      |> assign(:replies, replies)
      |> assign(:stop_reason, stop_reason)
      |> assign(:activity, activity)
      |> assign(:relative, relative)
      |> assign(:status_label, Helpers.run_status_label(assigns.run, thread_messages, live?))
      |> assign(:path, path)

    ~H"""
    <li id={"run-card-#{@run.id}"} class="py-2 pl-[68px] pr-6">
      <section
        aria-label={"Run ##{@run.id}"}
        class={[
          "border-l-[3px] py-2.5 pl-4 pr-3.5 text-[14px]",
          @run.status == "error" && "border-error-fg bg-error-bg/35",
          @run.status in ["blocked", "waiting_decision"] && "border-waypoint bg-caution-bg/35",
          @run.status not in ["error", "blocked", "waiting_decision"] &&
            "border-pine bg-canvas/55"
        ]}
      >
        <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
          <h3 class="font-display text-[14.5px] font-semibold text-ink">Run #{@run.id}</h3>
          <span class={[
            "rounded-pill px-2 py-0.5 text-[11.5px]",
            @run.status in ["blocked", "waiting_decision"] &&
              "bg-caution-bg font-semibold text-caution-fg",
            @run.status == "error" && "bg-error-bg font-semibold text-error-fg",
            @run.status == "finished" && "bg-pine-bg font-semibold text-pine-fg",
            @run.status not in ["blocked", "waiting_decision", "error", "finished"] &&
              "bg-surface font-medium text-ink-2"
          ]}>
            {@status_label}
          </span>
          <span :if={@strip} class="text-[12.5px] text-ink-2">{@strip.text}</span>
          <span
            :if={@strip && @strip.parallel}
            class="rounded-badge bg-pine-bg px-2 py-0.5 text-[11.5px] font-medium text-pine-fg"
          >
            {@strip.parallel}
          </span>
          <time class="ml-auto font-mono text-[11.5px] tabular-nums text-muted">{@relative}</time>
        </div>

        <p :if={@pending_data} class="mt-1.5 text-[13.5px] font-medium text-ink">
          Decision needed · {@pending_data.headline}
        </p>

        <p
          :if={@stop_reason}
          id={"run-card-reason-#{@run.id}"}
          class={[
            "mt-1.5 truncate text-[13px] font-medium",
            @run.status == "error" && "text-error-fg",
            @run.status != "error" && "text-caution-fg"
          ]}
        >
          {@stop_reason}
        </p>

        <p :if={@activity} class="mt-1 truncate text-[13px] text-ink-2">
          {@activity}
        </p>

        <div class="mt-2 flex flex-wrap items-center justify-between gap-2 text-[12.5px] text-muted">
          <span>{Helpers.run_reply_count_text(@replies)}</span>
          <div class="flex items-center gap-2">
            <span
              :if={@sidebar_mode == :run_thread and @sidebar_run_id == @run.id}
              class="text-[12.5px] font-semibold text-pine-fg"
            >
              Thread open
            </span>
            <.link
              :if={@sidebar_mode != :run_thread or @sidebar_run_id != @run.id}
              id={"run-card-link-#{@run.id}"}
              patch={@path}
              phx-mounted={if @focus?, do: JS.focus()}
              class={[
                "inline-flex h-8 items-center rounded-control px-3 text-[12.5px] font-semibold",
                @primary_cta == :open_decision_thread && "bg-cta text-white hover:bg-cta-hover",
                @primary_cta != :open_decision_thread &&
                  "text-pine-fg hover:underline"
              ]}
            >
              View thread →
            </.link>
          </div>
        </div>
      </section>
    </li>
    """
  end

  # --- Run Thread Pane ---

  attr :thread, :map, required: true
  attr :run, :map, required: true
  attr :messages, :list, required: true
  attr :latest_run, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :now, :any, default: nil
  attr :checkout_info, :map, default: nil
  attr :pane_checkout_info, :map, default: nil
  attr :primary_cta, :atom, required: true
  attr :pr_form_open, :boolean, default: false
  attr :pr_form_location, :atom, default: :channel
  attr :pr_form, :map, default: %{}
  attr :follow_up_form_open, :boolean, default: false
  attr :follow_up_prompt, :string, default: ""
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"
  attr :builder_body, :string, default: ""
  attr :builder_mode, :string, default: "follow_up"
  attr :builder_error, :string, default: nil
  attr :queued_follow_ups, :list, default: []
  attr :focus_on_open, :boolean, default: false

  attr :shared_trace, :list, default: []
  attr :shared_control, :boolean, default: false
  attr :custom_emojis, :list, default: []
  attr :profile_versions, :map, default: %{}
  attr :viewer_profile_id, :string, default: nil

  def run_thread_pane(assigns) do
    now = assigns.now || DateTime.utc_now()
    thread_messages = Helpers.run_thread_messages(assigns.messages, assigns.run)

    remote? = is_binary(assigns.run.owner_user_id) and is_nil(assigns.run.run_dir)
    remote_live? = remote? and assigns.run.status in ["starting", "working", "waiting_decision"]

    live? =
      remote_live? or Helpers.live_run?(assigns.run, assigns.latest_run, assigns.run_active?)

    label = Helpers.run_status_label(assigns.run, thread_messages, live?)
    strip = Helpers.step_strip(assigns.run, thread_messages, live?)
    elapsed = Helpers.run_elapsed_ms(assigns.run, thread_messages, live?, now)
    tool_count = Helpers.run_tool_count(thread_messages)
    can_answer? = not remote? or (assigns.shared_control and assigns.run.allow_team_control)

    pending =
      if live? and can_answer?,
        do: Helpers.active_decision_message(thread_messages, assigns.latest_run)

    latest_run? = not is_nil(assigns.latest_run) and assigns.latest_run.id == assigns.run.id
    live_working? = live? and assigns.run.status == "working"
    active_tool_id = Helpers.active_tool_message_id(thread_messages, live_working?)
    active_decision_id = pending && pending.id

    checkout =
      if assigns.run.id == (assigns.latest_run && assigns.latest_run.id) do
        assigns.checkout_info
      else
        assigns.pane_checkout_info
      end

    latest_result_id = Helpers.latest_result_id(assigns.run, assigns.messages)
    result_message = Enum.find(assigns.messages, &(&1.id == latest_result_id))

    result_data =
      if result_message, do: Helpers.result_data(result_message, assigns.run), else: nil

    pr_exists? =
      (is_binary(assigns.thread.pr_url) and assigns.thread.pr_url != "") or
        assigns.thread.status in ["pr_open", "merged"]

    stream_items =
      Enum.map(thread_messages, fn msg ->
        type = stream_message_type(msg)

        result_data =
          if type == :result do
            Helpers.result_data(
              msg,
              unless(latest_run? and msg.id != latest_result_id, do: assigns.run)
            )
          else
            nil
          end

        decision_data =
          if type == :decision, do: Helpers.decision_data(msg, assigns.latest_run), else: nil

        entries =
          if type == :tool_segment,
            do: Helpers.tool_entries(msg, active_tool_id),
            else: nil

        scopes = if type == :tool_segment, do: [], else: message_scopes(msg, type, result_data)

        %{
          message: msg,
          type: type,
          result_data: result_data,
          decision_data: decision_data,
          entries: entries,
          scopes: scopes
        }
      end)

    error_count =
      Enum.reduce(stream_items, 0, fn item, acc ->
        if item.type == :tool_segment do
          acc + Enum.count(item.entries, &(:errors in &1.scopes))
        else
          acc + if(:errors in item.scopes, do: 1, else: 0)
        end
      end)

    tree_count =
      Enum.reduce(stream_items, 0, fn item, acc ->
        if item.type == :tool_segment do
          acc + Enum.count(item.entries, &(&1.kind == :tree))
        else
          acc
        end
      end)

    assigns =
      assigns
      |> assign(:thread_messages, thread_messages)
      |> assign(:live?, live?)
      |> assign(:status_label, label)
      |> assign(:stream_items, stream_items)
      |> assign(:error_count, error_count)
      |> assign(:tree_count, tree_count)
      |> assign(:active_tool_id, active_tool_id)
      |> assign(:active_decision_id, active_decision_id)
      |> assign(:strip, strip)
      |> assign(:elapsed, elapsed)
      |> assign(:tool_count, tool_count)
      |> assign(
        :visible_queued,
        Enum.filter(assigns.queued_follow_ups || [], fn item ->
          is_nil(item[:run_id]) or item[:run_id] == assigns.run.id
        end)
      )
      |> assign(:pending, pending)
      |> assign(:latest_run?, latest_run?)
      |> assign(:checkout, checkout)
      |> assign(:latest_result_id, latest_result_id)
      |> assign(:result_message, result_message)
      |> assign(:result_data, result_data)
      |> assign(:pr_exists?, pr_exists?)
      |> assign(:builder_model, Helpers.short_model_name(assigns.run.builder_model))
      |> assign(:builder_reasoning, assigns.run.builder_reasoning)
      |> assign(:reviewer_model, Helpers.short_model_name(assigns.run.reviewer_model))
      |> assign(:reviewer_reasoning, assigns.run.reviewer_reasoning)
      |> assign(:remote?, remote?)
      |> assign(:remote_live?, remote_live?)
      |> assign(
        :footer_kind,
        if(remote?,
          do: :shared,
          else: footer_kind(assigns, live?, label, result_data, pr_exists?)
        )
      )

    ~H"""
    <section
      id="run-thread-pane"
      aria-label={"Run ##{@run.id} thread"}
      class="flex min-h-0 flex-1 flex-col bg-white"
    >
      <header class="shrink-0 px-4 pt-3 pb-2.5">
        <div class="flex items-center justify-between gap-2">
          <div class="flex min-w-0 items-center gap-2">
            <span
              class={[
                "h-2 w-2 shrink-0 rounded-full",
                (@live? and @run.status == "working") && "bg-[#52D19A]",
                @run.status == "finished" && "bg-pine",
                @run.status == "error" && "bg-error-fg",
                (@run.status not in ["finished", "error"] and
                   not (@live? and @run.status == "working")) &&
                  "bg-waypoint"
              ]}
              aria-hidden="true"
            ></span>
            <h2
              id="run-thread-heading"
              tabindex="-1"
              phx-mounted={if @focus_on_open, do: JS.focus()}
              class="truncate font-display text-[15.5px] font-bold tracking-[-0.01em] text-ink outline-none focus:outline-none focus-visible:outline-none"
            >
              Run #{@run.id} · {@status_label}
            </h2>
            <span
              :if={@run.owner_name}
              class="hidden shrink-0 rounded-pill bg-canvas px-2 py-0.5 text-[11px] font-medium text-muted sm:inline"
            >
              {if @run.executor == "fly", do: "Cloud · Fly", else: "Local · " <> @run.owner_name}
            </span>
          </div>
          <div class="flex shrink-0 items-center gap-1.5">
            <button
              :if={not @remote? and @live? and @run.status in ["working", "waiting_decision"]}
              id="run-thread-abort"
              type="button"
              phx-click="stop_run"
              class="inline-flex h-7 cursor-pointer items-center rounded-[7px] border border-error-border bg-white px-2.5 text-[12px] font-semibold text-error-fg hover:bg-error-bg"
            >
              Abort
            </button>
            <button
              id="run-thread-close"
              type="button"
              phx-click="close_run_thread"
              aria-label="Close Run Thread"
              title="Close run panel"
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
            {@builder_model}<span :if={@builder_reasoning}> ({@builder_reasoning})</span>
            → {@reviewer_model}<span :if={@reviewer_reasoning}> ({@reviewer_reasoning})</span>
          </span>
          <span :if={@tool_count > 0} aria-hidden="true">·</span>
          <span :if={@tool_count > 0} class="tabular-nums">
            {if @tool_count == 1, do: "1 step", else: "#{@tool_count} steps"}
          </span>
          <span :if={@elapsed} aria-hidden="true">·</span>
          <span :if={@elapsed} class="tabular-nums">{Helpers.format_duration_ms(@elapsed)}</span>
          <span :if={Helpers.run_cost_label(@run)} aria-hidden="true">·</span>
          <span :if={Helpers.run_cost_label(@run)} class="tabular-nums">
            {Helpers.run_cost_label(@run)}
          </span>
        </div>
      </header>

      <details
        :if={@strip}
        id={"run-step-strip-#{@run.id}"}
        phx-mounted={JS.ignore_attributes("open")}
        class="mx-3 mb-2 shrink-0 rounded-[8px] border border-hairline bg-canvas px-3 py-1.5 text-[12.5px]"
      >
        <summary class="cursor-pointer font-medium text-ink">
          {@strip.text}
          <span :if={@strip.parallel} class="ml-1 text-pine-fg">{@strip.parallel}</span>
        </summary>
        <ol class="mt-2 space-y-1">
          <li
            :for={entry <- Enum.sort_by(@run.steps_json || [], & &1["step"])}
            class="flex items-center justify-between gap-2"
          >
            <span class="min-w-0 truncate text-ink-2">
              {entry["step"]}. {entry["name"] || "Step #{entry["step"]}"}
              <span :if={entry["subagent"]} class="text-muted">· {entry["subagent"]}</span>
            </span>
            <span class="shrink-0 font-mono text-[11.5px] text-muted">
              {display_step_status(entry, @live?)} {step_duration(entry, @now)}
            </span>
          </li>
        </ol>
      </details>

      <div class="flex min-h-0 min-w-0 flex-1 flex-col px-3 pb-2.5">
        <div
          id={"run-stream-#{@run.id}"}
          phx-hook="RunStream"
          data-run-id={@run.id}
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
                    {"diffs", "Diffs"},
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
              <span
                :if={@checkout}
                class="hidden text-[11px] text-term-faint sm:inline"
                title={@checkout.branch || Helpers.isolation_label(@checkout.isolation)}
              >
                {Helpers.isolation_label(@checkout.isolation)}
              </span>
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
                  id={"run-stream-search-#{@run.id}"}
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
                title="Expand or collapse all tool outputs (Ctrl+O)"
              >
                <span data-rs-bulk-label>Tools</span>
                <span class="text-[10.5px] leading-none text-term-faint">^O</span>
              </button>
              <button
                type="button"
                class={action_btn_class(:thinking)}
                aria-pressed="false"
                disabled
                aria-disabled="true"
                aria-describedby={"run-stream-thinking-#{@run.id}"}
                title="Reasoning is unavailable"
              >
                <span>Thinking</span>
                <span class="text-[10.5px] leading-none text-term-faint">^T</span>
              </button>
              <span id={"run-stream-thinking-#{@run.id}"} class="sr-only select-none" data-rs-sr>
                Reasoning is unavailable, so Thinking is disabled.
              </span>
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
            aria-label={"Run ##{@run.id} stream"}
            data-rs-log
          >
            <ol
              aria-label={"Run ##{@run.id} messages"}
              class="m-0 flex list-none flex-col gap-1.5 p-0"
              data-rs-list
            >
              <li
                :if={@thread_messages == [] and @visible_queued == []}
                class="grid grid-cols-[20px_minmax(0,1fr)] items-baseline gap-x-2 px-2.5 py-2 text-[12.5px] leading-[1.45] text-term-dim"
                data-rs-empty
              >
                <span class="inline-block min-w-0 select-none text-term-faint" aria-hidden="true">
                  ❯
                </span>
                <span>No replies yet</span>
              </li>
              <li
                :for={item <- @stream_items}
                id={"stream-thread-message-#{item.message.id}"}
                class="flex min-w-0 flex-col gap-1"
                data-rs-message
                data-message-id={item.message.id}
              >
                <.stream_item
                  item={item}
                  custom_emojis={@custom_emojis}
                  run={@run}
                  latest_run={@latest_run}
                  active_decision_id={@active_decision_id}
                  primary_cta={@primary_cta}
                  profile_versions={@profile_versions}
                  viewer_profile_id={@viewer_profile_id}
                />
              </li>
            </ol>

            <!-- Mid-turn Queued Follow-Up Messages inside the dark terminal stream -->
            <div
              :if={@visible_queued != []}
              id="run-terminal-queued-list"
              aria-label="Queued follow-up messages"
              class="mt-3 flex flex-col gap-2"
            >
              <div
                :for={queued <- @visible_queued}
                id={"run-queued-item-#{queued.id}"}
                data-rs-queued-item
                class="flex flex-col gap-1.5 border-l-[3px] border-l-amber-400 bg-term-surface px-3 py-2.5"
              >
                <div class="flex flex-wrap items-center justify-between gap-2 text-[11px]">
                  <span class="font-mono font-medium text-term-amber">queued · next turn</span>
                  <div class="flex items-center gap-3 font-sans text-[11.5px]">
                    <button
                      id={"queued-send-now-#{queued.id}"}
                      type="button"
                      phx-click="promote_queued_follow_up"
                      phx-value-run_id={@run.id}
                      phx-value-queue_id={queued.id}
                      phx-disable-with="Interrupting…"
                      class="cursor-pointer bg-transparent p-0 font-semibold text-term-coral hover:underline disabled:opacity-60"
                    >
                      Send now (interrupt)
                    </button>
                    <button
                      id={"queued-cancel-#{queued.id}"}
                      type="button"
                      phx-click="cancel_queued_follow_up"
                      phx-value-run_id={@run.id}
                      phx-value-queue_id={queued.id}
                      class="cursor-pointer bg-transparent p-0 font-medium text-term-muted hover:text-term-ink"
                    >
                      Cancel
                    </button>
                  </div>
                </div>
                <p
                  class="m-0 font-sans text-[13px] leading-[1.45] text-term-ink whitespace-pre-wrap [overflow-wrap:anywhere]"
                  phx-no-format
                >{queued.body}</p>
              </div>
            </div>

            <details :if={@shared_trace != []} class="mt-2 text-xs text-term-muted" open>
              <summary class="cursor-pointer">Shared execution trace</summary>
              <ol class="mt-2 space-y-1">
                <li
                  :for={event <- @shared_trace}
                  id={"shared-run-event-#{@run.sync_id}-#{event["seq"]}"}
                >
                  <span class="text-term-faint">{event["seq"]}</span>
                  {event["type"]} {event["name"] || event["tool"]} {event["summary"] || event["text"] ||
                    event["status"]}
                </li>
              </ol>
            </details>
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

      <footer class="shrink-0 bg-white px-3 pt-1.5 pb-4 text-[13px]">
        <%= case @footer_kind do %>
          <% :shared -> %>
            <form
              :if={@remote_live? and @shared_control and @run.allow_team_control}
              phx-submit="shared_run_command"
              class="flex flex-wrap items-end gap-2"
            >
              <label class="flex flex-col gap-1">
                <span>Action</span>
                <select
                  name="command[action]"
                  class="min-h-10 rounded-control border border-border px-2"
                >
                  <option value="steer">Steer</option>
                  <option value="follow_up">Follow up</option>
                  <option value="abort">Abort</option>
                </select>
              </label>
              <label class="flex min-w-32 flex-1 flex-col gap-1">
                <span>Message</span>
                <input
                  name="command[text]"
                  class="min-h-10 rounded-control border border-border px-2"
                />
              </label>
              <button type="submit" class="min-h-10 rounded-control bg-pine px-3 text-white">Send command</button>
            </form>
          <% :not_latest -> %>
            <p class="text-ink-2">
              {@status_label} · Read-only. Open the latest run to act.
            </p>
          <% :starting -> %>
            <p id="run-preparing" class="text-ink-2">Preparing isolated checkout</p>
          <% :builder -> %>
            <.builder_composer
              run={@run}
              model={@builder_model}
              body={@builder_body}
              mode={@builder_mode}
              error={@builder_error}
              primary_cta={@primary_cta}
              custom_emojis={@custom_emojis}
            />
          <% :process_ending -> %>
            <p class="text-ink-2">
              {@status_label} · {outcome_reason(@run, @result_data)}
            </p>
          <% :follow_up_form -> %>
            <.pane_follow_up_form
              run={@run}
              latest_result_id={@latest_result_id}
              data={@result_data}
              pr_exists?={@pr_exists?}
              prompt={@follow_up_prompt}
              primary_cta={@primary_cta}
            />
          <% :planning -> %>
            <p class="text-ink-2">Wait for planning to finish before resuming this run.</p>
          <% :resumable -> %>
            <.resume_form
              thread={@thread}
              run={@run}
              data={@result_data}
              run_active?={@run_active?}
              planner_active?={@planner_active?}
              latest_result_id={@latest_result_id}
              primary_cta={@primary_cta}
            />
          <% :pr_form -> %>
            <.pane_pr_form
              run={@run}
              pr_form={@pr_form}
              primary_cta={@primary_cta}
              drafting_pr_copy?={@drafting_pr_copy?}
              utility_model_label={@utility_model_label}
            />
          <% :finished -> %>
            <.finished_footer
              thread={@thread}
              run={@run}
              data={@result_data}
              pr_exists?={@pr_exists?}
              latest_result_id={@latest_result_id}
              primary_cta={@primary_cta}
              pr_form_open={@pr_form_open and @pr_form_location == :pane}
              pr_form={@pr_form}
              drafting_pr_copy?={@drafting_pr_copy?}
              utility_model_label={@utility_model_label}
            />
          <% _ -> %>
            <div class="space-y-2">
              <p class="font-medium text-ink">
                {Helpers.outcome_label(@run.status)} · {outcome_reason(@run, @result_data)}
              </p>
              <.pane_action_buttons
                run={@run}
                thread={@thread}
                data={@result_data}
                latest_result_id={@latest_result_id}
                primary_cta={@primary_cta}
                pr_exists?={@pr_exists?}
              />
            </div>
        <% end %>
      </footer>
    </section>
    """
  end

  # --- Sibling Live Builder Composer (Run Thread footer beneath softly inset #1c1e1c stream) ---

  attr :run, :map, required: true
  attr :model, :string, required: true
  attr :body, :string, default: ""
  attr :mode, :string, default: "follow_up"
  attr :error, :string, default: nil
  attr :primary_cta, :atom, required: true
  attr :custom_emojis, :list, default: []

  def builder_composer(assigns) do
    ~H"""
    <form
      id="builder-composer-form"
      phx-hook="RunComposer"
      data-input-id="builder-composer-body"
      data-custom-emojis={
        Jason.encode!(FactoryHarnessUi.Emojis.serialize_custom_emojis(@custom_emojis))
      }
      phx-submit="send_builder_message"
      phx-change="builder_draft_change"
      class="relative space-y-1.5"
    >
      <input type="hidden" name="builder[run_id]" value={@run.id} />
      <input type="hidden" name="builder[mode]" value={@mode} />
      <div class="rounded-[12px] border border-hairline-med bg-white shadow-[0_2px_10px_rgba(19,32,48,0.05)] transition-all focus-within:border-pine/55 focus-within:shadow-[0_2px_12px_rgba(25,100,86,0.10)]">
        <div class="px-3.5 pt-2.5 pb-1">
          <label for="builder-composer-body" class="sr-only">
            Send follow-up to build model ({@model})
          </label>
          <textarea
            id="builder-composer-body"
            name="builder[body]"
            rows="2"
            placeholder={"Send follow-up to #{@model}…"}
            class="block w-full resize-none border-0 bg-transparent text-[13.5px] leading-[1.45] text-ink placeholder:text-muted/80 outline-none"
          >{@body}</textarea>
        </div>

        <div class="flex items-center justify-between gap-2 px-2 pb-2 pt-1">
          <div class="flex items-center gap-0.5">
            <button
              type="button"
              data-run-composer-trigger="#"
              title="Reference file or context"
              aria-label="Attach or reference context"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[7px] text-muted transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.7"
                stroke-linecap="round"
                aria-hidden="true"
              >
                <path d="M8 3.5v9M3.5 8h9" />
              </svg>
            </button>
            <button
              type="button"
              data-run-composer-trigger="@"
              title="Mention file or symbol"
              aria-label="Mention file or symbol"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[7px] text-muted transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.6"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <circle cx="8" cy="8" r="2.5" />
                <path d="M10.5 8v.75a1.75 1.75 0 0 0 3.5 0V8a6 6 0 1 0-2.4 4.8" />
              </svg>
            </button>
            <button
              type="button"
              data-run-composer-trigger="/"
              title="Insert slash command"
              aria-label="Slash command"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[7px] text-muted transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.7"
                stroke-linecap="round"
                aria-hidden="true"
              >
                <path d="M10.5 3 5.5 13" />
              </svg>
            </button>
            <.dictation_control
              id={"dictation-builder-#{@run.id}"}
              editor="builder-composer-body"
              compact={true}
            />
          </div>

          <div class="flex min-w-0 items-center gap-1.5">
            <span
              id="run-builder-model-badge"
              class="max-w-[140px] truncate rounded-[5px] bg-canvas px-1.5 py-0.5 font-mono text-[10.5px] text-muted"
              title={"Locked to active run's Builder model (#{@model})"}
            >
              {@model}
            </span>
            <button
              id="builder-composer-send"
              type="submit"
              phx-disable-with="Sending…"
              class={[
                "inline-flex h-[29px] shrink-0 cursor-pointer items-center gap-1 rounded-[7px] px-3 text-[12.5px] font-semibold transition-colors disabled:cursor-wait disabled:opacity-60",
                @primary_cta == :builder_send &&
                  "bg-cta text-white shadow-[0_1px_3px_rgba(25,100,86,0.25)] hover:bg-cta-hover",
                @primary_cta != :builder_send &&
                  "border border-hairline-med bg-white text-ink shadow-[0_1px_2px_rgba(19,32,48,0.04)] hover:bg-canvas"
              ]}
            >
              <span>Send</span>
            </button>
          </div>
        </div>
      </div>

      <div
        :if={@error}
        id="builder-composer-error"
        role="alert"
        class="flex items-center justify-between gap-2 border-l-[3px] border-l-error-fg bg-error-bg/70 px-3 py-1.5 text-[12px] font-medium text-error-fg"
      >
        <span class="min-w-0 flex-1">{@error}</span>
        <button
          id="dismiss-builder-error-btn"
          type="button"
          phx-click="dismiss_builder_error"
          aria-label="Dismiss error"
          class="inline-flex h-6 shrink-0 cursor-pointer items-center gap-1 rounded-badge px-1.5 text-[11px] font-semibold text-error-fg hover:bg-white/60"
        >
          <span>Dismiss</span>
        </button>
      </div>
    </form>
    """
  end

  # --- Footer pieces ---

  attr :thread, :map, default: nil
  attr :run, :map, required: true
  attr :data, :map, default: nil
  attr :run_active?, :boolean, default: false
  attr :planner_active?, :boolean, default: false
  attr :latest_result_id, :integer, default: nil
  attr :primary_cta, :atom, required: true

  def resume_form(assigns) do
    pr_open? =
      assigns.thread &&
        ((is_binary(assigns.thread.pr_url) and assigns.thread.pr_url != "") or
           assigns.thread.status in ["pr_open", "merged"])

    files = if assigns.data, do: assigns.data.files || [], else: []

    can_open_pr_anyway? =
      assigns.run.status == "blocked" and not pr_open? and not assigns.run_active? and
        not assigns.planner_active? and not is_nil(assigns.latest_result_id) and files != []

    assigns =
      assigns
      |> assign(:can_open_pr_anyway?, can_open_pr_anyway?)
      |> assign(:builder_model, Helpers.short_model_name(assigns.run.builder_model))

    ~H"""
    <div class="space-y-2">
      <form
        id="resume-run-form"
        phx-hook="RunComposer"
        data-input-id="resume-run-message"
        phx-submit="resume_run"
        class="rounded-[12px] border border-hairline-med bg-white shadow-[0_2px_10px_rgba(19,32,48,0.05)] transition-all focus-within:border-pine/55 focus-within:shadow-[0_2px_12px_rgba(25,100,86,0.10)]"
      >
        <input type="hidden" name="resume[run_id]" value={@run.id} />
        <input type="hidden" name="resume[result_id]" value={@latest_result_id} />
        <div class="px-3.5 pt-2.5 pb-1">
          <label for="resume-run-message" class="sr-only">
            Optional follow-up instruction before resuming
          </label>
          <input
            id="resume-run-message"
            name="resume[message]"
            type="text"
            placeholder="Optional follow-up instruction before resuming…"
            class="block w-full border-0 bg-transparent text-[13.5px] leading-[1.45] text-ink placeholder:text-muted/80 outline-none"
          />
        </div>
        <div class="flex items-center justify-between gap-2 px-2 pb-2 pt-1">
          <div class="flex items-center gap-0.5">
            <button
              type="button"
              data-run-composer-trigger="#"
              title="Reference file or context"
              aria-label="Attach or reference context"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[7px] text-muted transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.7"
                stroke-linecap="round"
                aria-hidden="true"
              >
                <path d="M8 3.5v9M3.5 8h9" />
              </svg>
            </button>
            <button
              type="button"
              data-run-composer-trigger="@"
              title="Mention file or symbol"
              aria-label="Mention file or symbol"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[7px] text-muted transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.6"
                stroke-linecap="round"
                stroke-linejoin="round"
                aria-hidden="true"
              >
                <circle cx="8" cy="8" r="2.5" />
                <path d="M10.5 8v.75a1.75 1.75 0 0 0 3.5 0V8a6 6 0 1 0-2.4 4.8" />
              </svg>
            </button>
            <button
              type="button"
              data-run-composer-trigger="/"
              title="Insert slash command"
              aria-label="Slash command"
              class="flex h-7 w-7 cursor-pointer items-center justify-center rounded-[7px] text-muted transition-colors hover:bg-canvas hover:text-ink"
            >
              <svg
                class="h-3.5 w-3.5 shrink-0"
                viewBox="0 0 16 16"
                fill="none"
                stroke="currentColor"
                stroke-width="1.7"
                stroke-linecap="round"
                aria-hidden="true"
              >
                <path d="M10.5 3 5.5 13" />
              </svg>
            </button>
          </div>

          <div class="flex min-w-0 items-center gap-1.5">
            <span
              class="max-w-[140px] truncate rounded-[5px] bg-canvas px-1.5 py-0.5 font-mono text-[10.5px] text-muted"
              title={"Locked to run's Builder model (#{@builder_model})"}
            >
              {@builder_model}
            </span>
            <button
              type="submit"
              phx-disable-with="Resuming…"
              class={[
                "inline-flex h-[29px] shrink-0 cursor-pointer items-center rounded-[7px] px-3 text-[12.5px] font-semibold transition-colors disabled:cursor-wait disabled:opacity-60",
                @primary_cta in [:thread_resume_run, :resume_run] &&
                  "bg-cta text-white shadow-[0_1px_3px_rgba(25,100,86,0.25)] hover:bg-cta-hover",
                @primary_cta not in [:thread_resume_run, :resume_run] &&
                  "border border-hairline-med bg-white text-ink shadow-[0_1px_2px_rgba(19,32,48,0.04)] hover:bg-canvas"
              ]}
            >
              Resume run
            </button>
          </div>
        </div>
      </form>
      <div
        :if={@can_open_pr_anyway? or (@thread != nil and Helpers.needs_attention?(@thread))}
        class="flex flex-wrap items-center gap-2"
      >
        <button
          :if={@can_open_pr_anyway?}
          type="button"
          phx-click="start_open_pr"
          phx-value-run_id={@run.id}
          phx-value-result_id={@latest_result_id}
          phx-value-allow_blocked="true"
          phx-value-location="pane"
          class="inline-flex h-8 cursor-pointer items-center rounded-[7px] border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-canvas"
        >
          Open PR anyway
        </button>
        <button
          :if={@thread != nil and Helpers.needs_attention?(@thread)}
          id="run-pane-clear-alert"
          type="button"
          phx-click="clear_thread_alert"
          phx-value-revision={@thread.alert_revision}
          phx-value-id={@thread.id}
          phx-disable-with="Clearing…"
          class="inline-flex h-8 cursor-pointer items-center rounded-[7px] border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink-2 transition-colors hover:bg-canvas hover:text-ink disabled:opacity-60"
        >
          Clear alert
        </button>
      </div>
    </div>
    """
  end

  attr :thread, :map, required: true
  attr :run, :map, required: true
  attr :data, :map, default: nil
  attr :pr_exists?, :boolean, default: false
  attr :latest_result_id, :integer, default: nil
  attr :primary_cta, :atom, required: true
  attr :pr_form_open, :boolean, default: false
  attr :pr_form, :map, default: %{}
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"

  def finished_footer(assigns) do
    files = if assigns.data, do: assigns.data.files || [], else: []
    no_pr_changed? = not assigns.pr_exists? and files != []

    assigns =
      assigns
      |> assign(:files, files)
      |> assign(:no_pr_changed?, no_pr_changed?)
      |> assign(
        :can_open_pr?,
        not assigns.pr_exists? and not is_nil(assigns.latest_result_id) and
          assigns.run.status == "finished"
      )
      |> assign(
        :can_open_pr_anyway?,
        can_open_blocked?(assigns.run, assigns.data, assigns.pr_exists?)
      )
      |> assign(:reason_text, footer_reason_text(assigns.data))
      |> assign(:pr_url, assigns.thread.pr_url)

    ~H"""
    <%= if @pr_form_open and (@primary_cta == :confirm_open_pr or not is_nil(@pr_form["run_id"])) do %>
      <.pane_pr_form
        run={@run}
        pr_form={@pr_form}
        primary_cta={@primary_cta}
        drafting_pr_copy?={@drafting_pr_copy?}
        utility_model_label={@utility_model_label}
      />
    <% else %>
      <div class="space-y-2">
        <p class="font-medium text-ink">
          {if @data, do: @data.outcome_label, else: Helpers.outcome_label(@run.status)}
          <span :if={@reason_text} class="font-normal text-ink-2"> · {@reason_text}</span>
        </p>

        <div class="flex flex-wrap items-center gap-2">
          <button
            :if={@can_open_pr?}
            type="button"
            phx-click="start_open_pr"
            phx-value-run_id={@run.id}
            phx-value-result_id={@latest_result_id}
            phx-value-location="pane"
            class={[
              "inline-flex h-9 items-center rounded-control px-3 text-[13px] font-semibold",
              @primary_cta == :thread_open_pr && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :thread_open_pr &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            Open pull request
          </button>
          <button
            :if={@can_open_pr_anyway?}
            type="button"
            phx-click="start_open_pr"
            phx-value-run_id={@run.id}
            phx-value-result_id={@latest_result_id}
            phx-value-allow_blocked="true"
            phx-value-location="pane"
            class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
          >
            Open PR anyway
          </button>
          <a
            :if={@pr_exists? and is_binary(@pr_url) and @pr_url != ""}
            href={@pr_url}
            target="_blank"
            rel="noreferrer"
            class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-pine-fg hover:bg-surface"
          >
            View pull request ↗
          </a>
          <button
            id="start-follow-up-run-btn"
            type="button"
            phx-click="start_follow_up_run"
            phx-value-run_id={@run.id}
            phx-value-result_id={@latest_result_id}
            class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink hover:bg-surface"
          >
            Start follow-up run
          </button>
          <button
            :if={@thread != nil and Helpers.needs_attention?(@thread)}
            id="run-pane-clear-alert"
            type="button"
            phx-click="clear_thread_alert"
            phx-value-revision={@thread.alert_revision}
            phx-value-id={@thread.id}
            phx-disable-with="Clearing…"
            class="inline-flex h-8 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[12.5px] font-semibold text-ink-2 transition-colors hover:bg-surface hover:text-ink disabled:opacity-60"
          >
            Clear alert
          </button>
        </div>

        <form
          id="run-thread-quick-follow-up"
          phx-submit="submit_follow_up_run"
          class="flex items-center gap-1.5 pt-1"
        >
          <input type="hidden" name="follow_up[run_id]" value={@run.id} />
          <input type="hidden" name="follow_up[result_id]" value={@latest_result_id} />
          <label for={"quick-follow-up-#{@run.id}"} class="sr-only">
            Message Builder for a follow-up run
          </label>
          <input
            id={"quick-follow-up-#{@run.id}"}
            name="follow_up[prompt]"
            type="text"
            placeholder="Message Builder to start a follow-up run…"
            class="h-8 min-w-0 flex-1 rounded-control border border-input-border bg-white px-2.5 text-[12.5px] text-ink placeholder:text-muted/80 focus:border-pine focus:outline-none"
          />
          <button
            type="submit"
            phx-disable-with="Starting…"
            class="inline-flex h-8 shrink-0 cursor-pointer items-center rounded-control border border-border-strong bg-white px-2.5 text-[12px] font-semibold text-ink hover:bg-canvas disabled:cursor-wait disabled:opacity-60"
          >
            Send
          </button>
        </form>

        <p :if={@no_pr_changed?} class="text-[12px] text-muted">
          Starts from the repository's current commit. Run #{@run.id}'s changes are not included. After it starts, you can no longer open a pull request for run #{@run.id} here.
        </p>
      </div>
    <% end %>
    """
  end

  attr :run, :map, required: true
  attr :pr_form, :map, default: %{}
  attr :primary_cta, :atom, required: true
  attr :drafting_pr_copy?, :boolean, default: false
  attr :utility_model_label, :string, default: "HY4.1 Flash"

  defp pane_pr_form(assigns) do
    ~H"""
    <form id="open-pr-form" phx-change="pr_form_change" phx-submit="confirm_open_pr" class="space-y-2">
      <div
        :if={@pr_form["allow_blocked"] == true}
        role="status"
        class="rounded-control border border-caution-border bg-caution-bg px-3 py-2 text-[12.5px] text-caution-fg"
      >
        Opening a pull request from a blocked run. Verify the diff before merging.
      </div>
      <input type="hidden" name="pr[run_id]" value={@pr_form["run_id"] || @run.id} />
      <input type="hidden" name="pr[result_id]" value={@pr_form["result_id"]} />
      <input
        type="hidden"
        name="pr[allow_blocked]"
        value={if @pr_form["allow_blocked"] == true, do: "true", else: "false"}
      />
      <div>
        <div class="flex items-center justify-between gap-2">
          <label for="pr-title-input" class="block text-[12.5px] font-semibold text-ink">
            Pull request title
          </label>
          <button
            id="draft-pr-copy-btn"
            type="button"
            phx-click="draft_pr_copy"
            disabled={@drafting_pr_copy?}
            class="inline-flex h-7 items-center gap-1 rounded-control border border-border-strong bg-white px-2 text-[11.5px] font-medium text-ink-2 hover:bg-surface disabled:cursor-wait"
          >
            {if @drafting_pr_copy?,
              do: "Drafting…",
              else: "Draft with #{@utility_model_label}"}
          </button>
        </div>
        <input
          id="pr-title-input"
          name="pr[title]"
          type="text"
          required
          value={@pr_form["title"]}
          class="mt-1 h-9 w-full rounded-control border border-input-border bg-white px-3 text-[13px] text-ink focus:border-pine focus:outline-none"
        />
      </div>
      <div>
        <label for="pr-body-input" class="block text-[12.5px] font-semibold text-ink">
          Description
        </label>
        <textarea
          id="pr-body-input"
          name="pr[body]"
          rows="3"
          class="mt-1 block w-full rounded-control border border-input-border bg-white px-3 py-2 font-mono text-[12px] text-ink focus:border-pine focus:outline-none"
        >{@pr_form["body"]}</textarea>
      </div>
      <div class="flex items-center gap-2">
        <button
          type="submit"
          class={[
            "inline-flex h-9 items-center rounded-control px-3.5 text-[13px] font-semibold",
            @primary_cta == :confirm_open_pr && "bg-cta text-white hover:bg-cta-hover",
            @primary_cta != :confirm_open_pr &&
              "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          Create pull request
        </button>
        <button
          type="button"
          phx-click="cancel_open_pr"
          class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
        >
          Cancel
        </button>
      </div>
    </form>
    """
  end

  attr :run, :map, required: true
  attr :data, :map, default: nil
  attr :pr_exists?, :boolean, default: false
  attr :prompt, :string, default: ""
  attr :latest_result_id, :integer, default: nil
  attr :primary_cta, :atom, required: true

  defp pane_follow_up_form(assigns) do
    files = if assigns.data, do: assigns.data.files || [], else: []
    no_pr_changed? = not assigns.pr_exists? and files != []

    assigns = assign(assigns, :no_pr_changed?, no_pr_changed?)

    ~H"""
    <form
      id="follow-up-run-form"
      phx-change="follow_up_form_change"
      phx-submit="submit_follow_up_run"
      class="space-y-2"
    >
      <input type="hidden" name="follow_up[run_id]" value={@run.id} />
      <input type="hidden" name="follow_up[result_id]" value={@latest_result_id} />
      <div class="flex items-center justify-between gap-2">
        <label for="follow-up-run-prompt" class="font-medium text-ink">
          Start follow-up run
        </label>
        <.dictation_control id={"dictation-follow-up-#{@run.id}"} editor="follow-up-run-prompt" />
      </div>
      <textarea
        id="follow-up-run-prompt"
        name="follow_up[prompt]"
        rows="2"
        placeholder="Optional follow-up instruction (leave blank to run spec.md fresh)..."
        class="block w-full resize-none rounded-control border border-input-border bg-white px-3 py-2 text-[13px] text-ink outline-none focus:border-pine"
      >{@prompt}</textarea>
      <p :if={@no_pr_changed?} class="text-[12.5px] text-muted">
        Starts from the repository's current commit. Run #{@run.id}'s changes are not included. After it starts, you can no longer open a pull request for run #{@run.id} here.
      </p>
      <div class="flex flex-wrap items-center gap-2">
        <button
          id="submit-follow-up-run-btn"
          type="submit"
          class={[
            "inline-flex h-9 items-center rounded-control px-3.5 text-[13px] font-semibold",
            @primary_cta == :submit_follow_up_run && "bg-cta text-white hover:bg-cta-hover",
            @primary_cta != :submit_follow_up_run &&
              "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          Run now
        </button>
        <button
          id="cancel-follow-up-run-btn"
          type="button"
          phx-click="cancel_follow_up_run"
          class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
        >
          Cancel
        </button>
      </div>
    </form>
    """
  end

  attr :run, :map, required: true
  attr :thread, :map, required: true
  attr :data, :map, default: nil
  attr :latest_result_id, :integer, default: nil
  attr :primary_cta, :atom, required: true
  attr :pr_exists?, :boolean, default: false

  defp pane_action_buttons(assigns) do
    files = if assigns.data, do: assigns.data.files || [], else: []

    assigns =
      assigns
      |> assign(
        :can_open_pr?,
        can_open_pr_finished?(assigns.run, assigns.pr_exists?, assigns.latest_result_id)
      )
      |> assign(
        :can_open_pr_anyway?,
        can_open_blocked?(assigns.run, assigns.data, assigns.pr_exists?)
      )
      |> assign(:no_pr_changed?, not assigns.pr_exists? and files != [])
      |> assign(:retryable_non_resumable?, assigns.run.status in ["error", "cancelled"])

    ~H"""
    <div class="space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <button
          :if={@can_open_pr?}
          type="button"
          phx-click="start_open_pr"
          phx-value-run_id={@run.id}
          phx-value-result_id={@latest_result_id}
          phx-value-location="pane"
          class={[
            "inline-flex h-9 items-center rounded-control px-3 text-[13px] font-semibold",
            @primary_cta == :thread_open_pr && "bg-cta text-white hover:bg-cta-hover",
            @primary_cta != :thread_open_pr &&
              "border border-border-strong bg-white text-ink hover:bg-surface"
          ]}
        >
          Open pull request
        </button>
        <button
          :if={@can_open_pr_anyway?}
          type="button"
          phx-click="start_open_pr"
          phx-value-run_id={@run.id}
          phx-value-result_id={@latest_result_id}
          phx-value-allow_blocked="true"
          phx-value-location="pane"
          class="inline-flex h-9 items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
        >
          Open PR anyway
        </button>
        <%= if @retryable_non_resumable? do %>
          <button
            id="retry-run-btn"
            type="button"
            phx-click="retry_run"
            phx-value-run_id={@run.id}
            phx-value-result_id={@latest_result_id}
            class={[
              "inline-flex h-9 items-center rounded-control px-3 text-[13px] font-semibold",
              @primary_cta == :pane_retry_run && "bg-cta text-white hover:bg-cta-hover",
              @primary_cta != :pane_retry_run &&
                "border border-border-strong bg-white text-ink hover:bg-surface"
            ]}
          >
            Retry run
          </button>
        <% else %>
          <button
            id="start-follow-up-run-btn"
            type="button"
            phx-click="start_follow_up_run"
            phx-value-run_id={@run.id}
            phx-value-result_id={@latest_result_id}
            class="inline-flex h-9 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink hover:bg-surface"
          >
            Start follow-up run
          </button>
        <% end %>
        <button
          :if={@thread != nil and Helpers.needs_attention?(@thread)}
          id="run-pane-clear-alert"
          type="button"
          phx-click="clear_thread_alert"
          phx-value-revision={@thread.alert_revision}
          phx-value-id={@thread.id}
          phx-disable-with="Clearing…"
          class="inline-flex h-9 cursor-pointer items-center rounded-control border border-border-strong bg-white px-3 text-[13px] font-semibold text-ink-2 transition-colors hover:bg-surface hover:text-ink disabled:opacity-60"
        >
          Clear alert
        </button>
      </div>
      <p :if={@no_pr_changed?} class="text-[12.5px] text-muted">
        Starts from the repository's current commit. Run #{@run.id}'s changes are not included. After it starts, you can no longer open a pull request for run #{@run.id} here.
      </p>
    </div>
    """
  end

  # --- Stream entries ---

  attr :item, :map, required: true
  attr :custom_emojis, :list, required: true
  attr :run, :map, required: true
  attr :latest_run, :map, default: nil
  attr :active_decision_id, :integer, default: nil
  attr :primary_cta, :atom, required: true
  attr :profile_versions, :map, default: %{}
  attr :viewer_profile_id, :string, default: nil

  defp stream_item(assigns) do
    msg = assigns.item.message

    active_decision? =
      assigns.item.type == :decision and msg.id == assigns.active_decision_id and
        Helpers.pending_decision?(msg, assigns.latest_run)

    assigns =
      assigns
      |> assign(:msg, msg)
      |> assign(:active_decision?, active_decision?)
      |> assign(:scopes, scopes_string(assigns.item.scopes))
      |> assign(:display_author, Helpers.display_author(msg, assigns.viewer_profile_id))
      |> assign(
        :profile_version,
        if(assigns.item.type == :user_chat,
          do: Helpers.profile_image_version(msg, assigns.profile_versions || %{}),
          else: nil
        )
      )

    ~H"""
    <%= if @item.type == :tool_segment do %>
      <%= for entry <- @item.entries do %>
        <%= if entry.kind == :summary do %>
          <.tool_summary_row text={entry.text} />
        <% else %>
          <%= if entry.kind == :step do %>
            <.tool_step_row step={entry.step} eligible={entry.eligible} scopes={entry.scopes} />
          <% else %>
            <.exploration_tree entry={entry} />
          <% end %>
        <% end %>
      <% end %>
    <% else %>
      <%= case @item.type do %>
        <% :decision -> %>
          <div
            class="min-w-0 border-l-2 border-term-amber bg-term-surface px-2.5 py-2 tabular-nums"
            data-rs-entry
            data-rs-scope={@scopes}
            data-rs-exempt={if @active_decision?, do: "true", else: "false"}
            data-rs-decision-key={
              if @active_decision?, do: "#{@item.decision_data.request_id}:#{@msg.id}", else: nil
            }
            title={"#{@msg.author} · #{@msg.role}"}
          >
            <span class="sr-only select-none" data-rs-sr>{@msg.author} {@msg.role}</span>
            <.pane_decision_card
              message={@msg}
              latest_run={@latest_run}
              active_id={@active_decision_id}
              primary_cta={@primary_cta}
            />
          </div>
        <% :result -> %>
          <div
            class="min-w-0 bg-term-surface tabular-nums"
            data-rs-entry
            data-rs-scope={@scopes}
            title={"#{@msg.author} · #{@msg.role}"}
          >
            <span class="sr-only select-none" data-rs-sr>{@msg.author} {@msg.role}</span>
            <.pane_result_card message={@msg} run={@run} data={@item.result_data} />
          </div>
        <% :error -> %>
          <div
            class="grid min-w-0 grid-cols-[20px_minmax(0,1fr)] items-baseline gap-x-2 border-l-2 border-term-coral bg-term-del px-2.5 py-1.5 text-[12.5px] leading-[1.375] tabular-nums"
            data-rs-entry
            data-rs-row
            data-rs-scope={@scopes}
            title={"#{@msg.author} · #{@msg.role}"}
          >
            <span
              class="inline-block min-w-0 select-none font-bold text-term-coral"
              aria-hidden="true"
            >
              ✕
            </span>
            <div class="min-w-0 text-term-coral">
              <span class="sr-only select-none" data-rs-sr>{@msg.author} {@msg.role} error</span>
              <div
                class="whitespace-pre-wrap [overflow-wrap:anywhere]"
                data-rs-literal
                phx-no-format
              >{error_body(@msg)}</div>
            </div>
          </div>
        <% type when type in [:user_chat, :assistant_chat] -> %>
          <div
            class={[
              "group grid min-w-0 grid-cols-[20px_minmax(0,1fr)_auto] items-baseline gap-x-2 px-2.5 text-[13.5px] tabular-nums @max-[26rem]:grid-cols-[20px_minmax(0,1fr)]",
              type == :user_chat &&
                ["border-l-2 bg-term-surface py-1.5 font-medium", delivery_border_class(@msg)],
              type == :assistant_chat && "border-l-0 py-0.5 font-normal"
            ]}
            data-rs-entry
            data-rs-row
            data-rs-scope={@scopes}
            title={
              if type == :user_chat,
                do: "#{@display_author} · #{@msg.role}",
                else: "#{@msg.author} · #{@msg.role}"
            }
          >
            <%= if type == :user_chat do %>
              <span
                id={"stream-avatar-#{@msg.id}"}
                phx-hook="ProfileImage"
                data-profile-image-fallback={@profile_version}
                class="relative inline-flex h-5 w-5 min-w-0 select-none items-center justify-center overflow-hidden font-bold"
                aria-hidden="true"
              >
                <span
                  data-profile-image-fallback-text
                  class={delivery_glyph_class(@msg)}
                >❯</span>
                <img
                  :if={@profile_version}
                  data-profile-image-img
                  data-version={@profile_version}
                  src={"/profile-images/#{@profile_version}"}
                  alt=""
                  class="absolute inset-0 hidden h-5 w-5 object-cover"
                />
              </span>
            <% else %>
              <span
                class="inline-block min-w-0 select-none font-bold text-term-green"
                aria-hidden="true"
              >
                ✦
              </span>
            <% end %>
            <div class="min-w-0 [overflow-wrap:anywhere]">
              <span
                :if={type == :user_chat}
                class="sr-only select-none"
                data-rs-sr
              >{@display_author} {@msg.role}</span>
              <span
                :if={type != :user_chat}
                class="sr-only select-none"
                data-rs-sr
              >{@msg.author} {@msg.role}</span>
              <span
                :if={delivery_label(@msg)}
                class={[
                  "mb-0.5 block select-none text-[11px] font-semibold leading-[1.35]",
                  delivery_label_class(@msg)
                ]}
              >
                {delivery_label(@msg)}
              </span>
              <%= if type == :user_chat and blank_body?(@msg) do %>
                <span class="italic text-term-dim">(empty prompt)</span>
              <% else %>
                <div class="min-w-0" data-rs-copy-source>
                  <.stream_chat_body message={@msg} custom_emojis={@custom_emojis} />
                </div>
              <% end %>
            </div>
            <div class="flex select-none items-baseline justify-end gap-2 whitespace-nowrap text-[11.5px] text-term-dim @max-[26rem]:col-start-2 @max-[26rem]:row-start-2 @max-[26rem]:mt-0.5 @max-[26rem]:justify-self-start">
              <button
                :if={
                  (type == :user_chat and not blank_body?(@msg)) or
                    (type == :assistant_chat and chat_copyable?(@msg))
                }
                type="button"
                class="cursor-pointer select-none rounded-[5px] bg-transparent px-1.5 py-0.5 text-[11px] leading-[1.45] text-term-dim opacity-0 transition-[opacity,background-color,color] duration-120 hover:bg-term-hover hover:text-term-ink group-hover:opacity-100 group-focus-within:opacity-100 focus-visible:opacity-100"
                data-rs-copy-row
              >
                Copy
              </button>
              <time
                :if={time_text(@msg) != ""}
                class="select-none text-[11.5px] tabular-nums text-term-dim"
                data-rs-time
                data-iso={iso_time(@msg.inserted_at)}
              >
                {time_text(@msg)}
              </time>
              <span :if={@msg.role == "reviewer"} class="select-none text-[11.5px] text-term-dim">
                Reviewer
              </span>
            </div>
          </div>
        <% :warning -> %>
          <div
            class="min-w-0 border-l-2 border-term-amber bg-term-surface px-2.5 py-1.5 text-[12px] leading-[1.375] text-term-amber tabular-nums"
            data-rs-entry
            data-rs-scope={@scopes}
            title={"#{@msg.author} · #{@msg.role}"}
          >
            <span class="sr-only select-none" data-rs-sr>{@msg.author} {@msg.role} warning</span>
            <div class="whitespace-pre-wrap [overflow-wrap:anywhere]" data-rs-literal phx-no-format>{literal_body(@msg)}</div>
          </div>
        <% :divider -> %>
          <div
            class="flex min-w-0 items-center gap-3 px-2.5 py-0.5 text-[12px] leading-[1.375] text-term-dim tabular-nums"
            data-rs-entry
            data-rs-scope={@scopes}
            title={"#{@msg.author} · #{@msg.role}"}
          >
            <span class="sr-only select-none" data-rs-sr>{@msg.author} {@msg.role}</span>
            <span class="h-px min-w-2 flex-1 bg-term-border" aria-hidden="true"></span>
            <span
              class="min-w-0 whitespace-pre-wrap text-center [overflow-wrap:anywhere]"
              data-rs-literal
              phx-no-format
            >{literal_body(@msg)}</span>
            <span class="h-px min-w-2 flex-1 bg-term-border" aria-hidden="true"></span>
          </div>
        <% _ -> %>
          <div
            class="grid min-w-0 grid-cols-[20px_minmax(0,1fr)_auto] items-baseline gap-x-2 px-2.5 py-0.5 tabular-nums"
            data-rs-entry
            data-rs-row
            data-rs-scope={@scopes}
            title={"#{@msg.author} · #{@msg.role}"}
          >
            <span class="inline-block min-w-0 select-none text-term-dim" aria-hidden="true">→</span>
            <div class="min-w-0 text-term-ink">
              <span class="sr-only select-none" data-rs-sr>{@msg.author} {@msg.role}</span>
              <div
                class="whitespace-pre-wrap [overflow-wrap:anywhere]"
                data-rs-literal
                phx-no-format
              >{literal_body(@msg)}</div>
            </div>
          </div>
      <% end %>
    <% end %>
    """
  end

  attr :text, :string, required: true

  defp tool_summary_row(assigns) do
    ~H"""
    <div
      class="grid min-w-0 grid-cols-[20px_minmax(0,1fr)_auto] items-baseline gap-x-2 px-2.5 py-0.5 tabular-nums hover:bg-term-surface"
      data-rs-entry
      data-rs-row
      data-rs-scope="tools"
    >
      <span class="inline-block min-w-0 select-none text-term-dim" aria-hidden="true">→</span>
      <div class="block min-w-0 truncate">{@text}</div>
      <div class="select-none"></div>
    </div>
    """
  end

  attr :step, :map, required: true
  attr :eligible, :boolean, default: false
  attr :scopes, :list, required: true

  defp tool_step_row(assigns) do
    view = tool_step_view(assigns.step, assigns.eligible)
    assigns = assigns |> assign(:view, view) |> assign(:scopes, scopes_string(assigns.scopes))

    ~H"""
    <div
      class={[
        "grid min-w-0 grid-cols-[20px_minmax(0,1fr)_auto] items-baseline gap-x-2 px-2.5 py-0.5 tabular-nums",
        @view.row_class
      ]}
      data-rs-entry
      data-rs-row
      data-rs-scope={@scopes}
    >
      <span class={["inline-block min-w-0 select-none", @view.glyph_class]} aria-hidden="true">
        {@view.glyph}
      </span>
      <div class="block min-w-0 truncate">
        <span class="sr-only select-none" data-rs-sr>{@view.sr}</span>
        <span class={@view.name_class}>{@view.name}</span>
      </div>
      <span class={[
        "justify-self-end whitespace-nowrap text-[11.5px] leading-[1.45]",
        @view.status_class
      ]}>
        {@view.status}
      </span>
    </div>
    """
  end

  defp tool_step_view(step, eligible?) do
    state = step["state"]
    name = step["name"]
    down = String.downcase(name)

    cond do
      state == "error" ->
        %{
          glyph: "✕",
          glyph_class: "text-term-coral font-bold",
          row_class: "hover:bg-term-surface",
          name: name,
          name_class: "text-term-ink font-semibold",
          status: "error",
          status_class: "text-term-coral font-semibold",
          sr: "error #{name}"
        }

      state == "started" and eligible? ->
        %{
          glyph: "●",
          glyph_class: "text-term-amber font-bold animate-pulse",
          row_class: "bg-term-surface",
          name: name,
          name_class: "text-term-ink font-semibold",
          status: "running",
          status_class: "text-term-amber",
          sr: "running #{name}"
        }

      state == "started" or state == "unknown" ->
        %{
          glyph: "→",
          glyph_class: "text-term-dim",
          row_class: "hover:bg-term-surface",
          name: name,
          name_class: "text-term-ink font-semibold",
          status: nil,
          status_class: "",
          sr: "#{state} #{name}"
        }

      state == "ok" and Helpers.exploration_tool?(step) ->
        %{
          glyph: "→",
          glyph_class: "text-term-dim",
          row_class: "hover:bg-term-surface",
          name: down,
          name_class: "text-term-dim font-medium",
          status: nil,
          status_class: "",
          sr: "ok #{down}"
        }

      state == "ok" and down == "write" ->
        %{
          glyph: "+",
          glyph_class: "text-term-green font-bold",
          row_class: "hover:bg-term-surface",
          name: name,
          name_class: "text-term-ink font-semibold",
          status: nil,
          status_class: "",
          sr: "ok #{name}"
        }

      true ->
        %{
          glyph: "✓",
          glyph_class: "text-term-green font-bold",
          row_class: "hover:bg-term-surface",
          name: name,
          name_class: "text-term-ink font-semibold",
          status: nil,
          status_class: "",
          sr: "ok #{name}"
        }
    end
  end

  attr :entry, :map, required: true

  defp exploration_tree(assigns) do
    count = length(assigns.entry.items)
    counts = Helpers.exploration_counts(assigns.entry.items)

    assigns =
      assigns
      |> assign(:count, count)
      |> assign(:counts, counts)
      |> assign(:last_idx, max(count - 1, 0))

    ~H"""
    <details
      class="group min-w-0 tabular-nums"
      data-rs-entry
      data-rs-scope="tools"
      data-rs-tree
      data-tree-key={@entry.key}
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary
        class="grid min-w-0 cursor-pointer list-none grid-cols-[20px_minmax(0,1fr)] items-baseline gap-x-2 px-2.5 py-0.5 hover:bg-term-surface [&::-webkit-details-marker]:hidden [&::marker]:content-['']"
        data-rs-tree-summary
      >
        <span class="inline-block min-w-0 select-none text-term-dim" aria-hidden="true">✱</span>
        <span class="block min-w-0 truncate" data-rs-tree-title>
          <span class="font-medium text-term-ink">
            explored {@count} {if @count == 1, do: "item", else: "items"}
          </span>
          <span :if={@counts != ""} class="ml-1.5 text-term-dim">· {@counts}</span>
          <span
            class="ml-2 text-[11.5px] font-normal text-term-blue group-open:hidden"
            data-rs-hint
          >
            expand tree
          </span>
        </span>
      </summary>
      <div
        class="mb-1 ml-7 mt-0.5 flex flex-col gap-0.5 text-[12.5px] leading-[1.45]"
        data-rs-tree-children
      >
        <div
          :for={{item, idx} <- Enum.with_index(@entry.items)}
          class="flex min-w-0 items-baseline gap-1.5 px-1.5 py-0.5"
          data-rs-tree-child
        >
          <span class="flex-none select-none text-term-faint" aria-hidden="true">
            {if idx == @last_idx, do: "└─", else: "├─"}
          </span>
          <span class="min-w-0 font-semibold text-term-muted [overflow-wrap:anywhere]">
            {String.downcase(item["name"])}
          </span>
        </div>
      </div>
    </details>
    """
  end

  attr :message, :map, required: true

  attr :custom_emojis, :any, default: %{}

  defp stream_chat_body(assigns) do
    ~H"""
    <.chat_body message={@message} terminal custom_emojis={@custom_emojis} />
    """
  end

  # --- Pane message cards ---

  attr :message, :map, required: true
  attr :latest_run, :map, default: nil
  attr :active_id, :integer, default: nil
  attr :primary_cta, :atom, required: true

  defp pane_decision_card(assigns) do
    data = Helpers.decision_data(assigns.message, assigns.latest_run)

    pending? =
      Helpers.pending_decision?(assigns.message, assigns.latest_run) and
        assigns.message.id == assigns.active_id

    assigns =
      assigns
      |> assign(:data, data)
      |> assign(:pending?, pending?)

    ~H"""
    <section>
      <p class="m-0 text-[13.5px] font-semibold leading-[1.45] text-term-ink">{@data.headline}</p>
      <div :if={@data.situation} class="mt-1.5">
        <Markdown.markdown content={@data.situation} terminal />
      </div>

      <%= cond do %>
        <% @data.answered? -> %>
          <div class="mt-1.5 text-[12.5px] font-medium text-term-green">
            Answered: {@data.answer_summary || "Submitted"}
          </div>
        <% @pending? -> %>
          <form
            id={"decision-form-#{@message.id}"}
            phx-submit="submit_decision"
            class="mt-2 flex flex-col gap-2"
            data-rs-decision-form
            data-rs-decision-key={"#{@data.request_id}:#{@message.id}"}
          >
            <input type="hidden" name="decision[message_id]" value={@message.id} />
            <input type="hidden" name="decision[request_id]" value={@data.request_id} />
            <fieldset class="m-0 flex min-w-0 flex-col gap-1.5 border-0 p-0">
              <legend class="sr-only select-none" data-rs-sr>{@data.headline}</legend>
              <label
                :for={alt <- @data.alternatives}
                class="flex cursor-pointer items-start gap-2 rounded-[8px] border border-term-border bg-term-surface/70 px-2.5 py-2 text-[12.5px] leading-[1.45] text-term-ink transition-colors hover:border-term-muted/60 has-[:checked]:border-term-blue has-[:checked]:bg-term-surface"
                data-rs-decision-option
              >
                <input
                  type="radio"
                  name="decision[choice]"
                  value={alt.index}
                  checked={@data.default_choice == alt.index}
                  class="mt-[3px] shrink-0 accent-term-blue"
                />
                <span class="min-w-0 flex-1">
                  <span class="font-medium text-term-ink">{alt.label}</span>
                  <span
                    :if={alt.recommended?}
                    class="ml-1.5 rounded bg-term-add px-1.5 py-0.5 text-[10.5px] font-medium text-term-green"
                  >
                    Recommended
                  </span>
                  <span
                    :if={alt.detail != ""}
                    class="mt-0.5 block text-[11.5px] text-term-muted"
                  >
                    {alt.detail}
                  </span>
                </span>
              </label>
              <label for={"decision-note-#{@message.id}"} class="sr-only select-none" data-rs-sr>
                Optional note with your decision
              </label>
              <input
                id={"decision-note-#{@message.id}"}
                name="decision[text]"
                type="text"
                placeholder="Optional note or custom instruction..."
                class="w-full rounded-[5px] border border-term-border bg-term-bg px-2 py-1 text-[12px] leading-[1.45] text-term-ink outline-none placeholder:text-term-faint focus:border-term-blue"
              />
            </fieldset>
            <button
              type="submit"
              class={stream_btn_class(@primary_cta == :decision_answer)}
            >
              Send answer
            </button>
          </form>
        <% true -> %>
          <p class="mb-0 mt-1.5 text-[12.5px] text-term-dim">No longer pending</p>
      <% end %>
    </section>
    """
  end

  attr :message, :map, required: true
  attr :run, :map, required: true
  attr :data, :map, default: nil

  defp pane_result_card(assigns) do
    ~H"""
    <section id={"thread-result-card-#{@message.id}"} class="min-w-0">
      <div class="border-b border-term-border bg-term-bar px-2.5 py-1.5" data-rs-result-bar>
        <h4 class="m-0 text-[12.5px] font-semibold leading-[1.45] text-term-ink">
          {@data.outcome_label} · {Helpers.format_cost(@data.cost_usd)}
        </h4>
      </div>
      <%= if @data.reason do %>
        <%= if @data.reason_format == :plain do %>
          <p
            class="min-w-0 whitespace-pre-wrap px-2.5 py-2 [overflow-wrap:anywhere]"
            data-rs-result-reason
            data-rs-literal
            phx-no-format
          >{@data.reason}</p>
        <% else %>
          <div class="min-w-0 px-2.5 py-2" data-rs-result-reason>
            <Markdown.markdown content={@data.reason} terminal />
          </div>
        <% end %>
      <% end %>
      <ul :if={@data.findings != []} class="m-0 list-none px-2.5 pb-2" data-rs-findings>
        <li
          :for={f <- @data.findings}
          class="grid grid-cols-[auto_minmax(0,1fr)] items-baseline gap-x-2 py-0.5"
          data-rs-finding
        >
          <span class="text-[11.5px] font-semibold text-term-amber">{f.severity}</span>
          <div class="min-w-0">
            <Markdown.markdown content={f.summary} terminal />
          </div>
        </li>
      </ul>
      <ul :if={@data.files != []} class="m-0 list-none px-2.5 pb-2" data-rs-files>
        <li
          :for={file <- @data.files}
          class="grid grid-cols-[16px_minmax(0,1fr)_auto_auto] items-baseline gap-x-2 py-0.5 text-[11.5px] leading-[1.45]"
          data-rs-file-row
        >
          <span class="select-none text-term-green" aria-hidden="true">±</span>
          <span class="text-term-blue [overflow-wrap:anywhere]">{file.path}</span>
          <span class="text-term-green">+{file.additions}</span>
          <span class="text-term-coral">−{file.deletions}</span>
        </li>
      </ul>
      <div class="flex gap-1.5 px-2.5 pb-2">
        <button
          type="button"
          phx-click="open_diff"
          phx-value-run_id={@run.id}
          class={stream_btn_class(false)}
        >
          View diff
        </button>
      </div>
    </section>
    """
  end

  # --- Helpers ---

  defp scopes_string(scopes) when is_list(scopes) do
    scopes |> Enum.map(&to_string/1) |> Enum.join(" ")
  end

  defp scopes_string(_), do: ""

  defp stream_message_type(%{kind: "decision"}), do: :decision
  defp stream_message_type(%{kind: "result"}), do: :result
  defp stream_message_type(%{kind: "error"}), do: :error
  defp stream_message_type(%{kind: "chat", role: "user"}), do: :user_chat

  defp stream_message_type(%{kind: "chat", role: role}) when role in ["builder", "reviewer"],
    do: :assistant_chat

  defp stream_message_type(%{kind: "progress", metadata: meta} = msg) when is_map(meta) do
    cond do
      Map.has_key?(meta, "warning") ->
        :warning

      meta["phase"] in ["review_start", "resume"] ->
        :divider

      msg.role == "builder" and positive_integer?(meta["tool_count"]) and blank_phase?(meta) ->
        :tool_segment

      true ->
        :plain
    end
  end

  defp stream_message_type(_), do: :plain

  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp blank_phase?(%{} = meta) do
    case meta["phase"] do
      nil -> true
      value when is_binary(value) -> String.trim(value) == ""
      _ -> false
    end
  end

  defp blank_phase?(_), do: true

  defp message_scopes(msg, :result, data) do
    outcome = if data, do: data.outcome, else: nil

    scopes = []
    scopes = if data && data.files != [], do: [:diffs | scopes], else: scopes

    scopes =
      if to_string(outcome) not in ["finished", "passed"] and result_error_outcome?(outcome),
        do: [:errors | scopes],
        else: scopes

    scopes = if failed_delivery?(msg), do: [:errors | scopes], else: scopes
    Enum.uniq(scopes)
  end

  defp message_scopes(msg, type, _data) do
    scopes = []
    scopes = if type == :error, do: [:errors | scopes], else: scopes

    scopes =
      if separated_reviewer_diagnostic?(msg), do: [:errors | scopes], else: scopes

    scopes = if failed_delivery?(msg), do: [:errors | scopes], else: scopes
    Enum.uniq(scopes)
  end

  defp result_error_outcome?(outcome) do
    case FactoryHarnessUi.Runtime.RunServer.map_outcome_statuses(outcome) do
      {"error", _} -> true
      _ -> false
    end
  end

  defp separated_reviewer_diagnostic?(%{role: "reviewer"} = msg) do
    case Helpers.chat_parts(msg) do
      {_content, diagnostic} -> visible_text?(diagnostic)
    end
  end

  defp separated_reviewer_diagnostic?(_), do: false

  defp failed_delivery?(msg) do
    meta = msg.metadata || %{}
    is_map(meta) and Helpers.delivery_state_label(meta["delivery_state"]) == "Not delivered"
  end

  defp delivery_label(msg) do
    meta = msg.metadata || %{}
    if is_map(meta), do: Helpers.delivery_state_label(meta["delivery_state"]), else: nil
  end

  defp scope_btn_class do
    "inline-flex cursor-pointer items-center gap-1 rounded-[5px] border border-transparent bg-transparent px-2 py-0.5 text-[11.5px] font-normal leading-[1.45] text-term-dim hover:bg-term-hover hover:text-term-ink aria-pressed:bg-term-hover aria-pressed:font-medium aria-pressed:text-term-ink"
  end

  defp action_btn_class(kind) do
    base =
      "inline-flex h-6 cursor-pointer items-center justify-center gap-1 whitespace-nowrap rounded-[5px] border border-term-border bg-term-bg px-2 text-[11.5px] leading-none text-term-muted hover:enabled:border-term-faint hover:enabled:text-term-ink disabled:cursor-not-allowed"

    case kind do
      :bulk ->
        base <> " aria-pressed:border-term-blue/50 aria-pressed:text-term-ink disabled:opacity-60"

      :follow ->
        base <>
          " aria-pressed:border-term-green/40 aria-pressed:bg-term-add aria-pressed:font-medium aria-pressed:text-term-green"

      :thinking ->
        base <> " disabled:text-term-faint disabled:opacity-70"

      _ ->
        base
    end
  end

  defp stream_btn_class(true) do
    "inline-flex h-6 cursor-pointer items-center justify-center self-start rounded-[5px] border border-term-blue/50 bg-term-hover px-2 text-[11.5px] font-medium leading-none text-term-ink hover:border-term-faint"
  end

  defp stream_btn_class(false) do
    "inline-flex h-6 cursor-pointer items-center justify-center self-start rounded-[5px] border border-term-border bg-term-surface px-2 text-[11.5px] leading-none text-term-muted hover:border-term-faint hover:bg-term-hover hover:text-term-ink"
  end

  defp delivery_label_class(msg) do
    case delivery_label(msg) do
      "Queued" -> "text-term-amber uppercase"
      "Sent to harness" -> "text-term-green"
      "Not delivered" -> "text-term-coral"
      _ -> ""
    end
  end

  defp delivery_border_class(msg) do
    case delivery_label(msg) do
      "Queued" -> "border-term-amber"
      _ -> "border-term-blue"
    end
  end

  defp delivery_glyph_class(msg) do
    case delivery_label(msg) do
      "Queued" -> "text-term-amber"
      _ -> "text-term-blue"
    end
  end

  defp blank_body?(msg) do
    body = Map.get(msg, :body)
    not (is_binary(body) and String.trim(body) != "")
  end

  defp visible_text?(value), do: is_binary(value) and String.trim(value) != ""

  defp chat_copyable?(msg) do
    {content, diagnostic} = Helpers.chat_parts(msg)
    visible_text?(content) or visible_text?(diagnostic)
  end

  defp literal_body(msg) do
    body = Map.get(msg, :body)

    cond do
      is_binary(body) and String.trim(body) != "" -> body
      true -> author_or_harness(msg)
    end
  end

  defp error_body(msg) do
    body = Map.get(msg, :body)
    if is_binary(body) and String.trim(body) != "", do: body, else: "Error"
  end

  defp author_or_harness(msg) do
    author = Map.get(msg, :author)
    if is_binary(author) and String.trim(author) != "", do: author, else: "Harness"
  end

  defp time_text(msg) do
    Helpers.format_time(Map.get(msg, :inserted_at))
  end

  defp iso_time(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp iso_time(%NaiveDateTime{} = ndt), do: NaiveDateTime.to_iso8601(ndt)
  defp iso_time(_), do: nil

  defp footer_kind(assigns, live?, _label, result_data, pr_exists?) do
    cond do
      not (not is_nil(assigns.latest_run) and assigns.latest_run.id == assigns.run.id) ->
        :not_latest

      assigns.pr_form_open and assigns.pr_form_location == :pane ->
        :pr_form

      live? and assigns.run.status == "starting" ->
        :starting

      live? and assigns.run.status in ["working", "waiting_decision"] ->
        :builder

      assigns.run_active? ->
        :process_ending

      assigns.follow_up_form_open ->
        :follow_up_form

      Helpers.resumable_run?(assigns.run, false, false) ->
        if assigns.planner_active?, do: :planning, else: :resumable

      assigns.run.status == "finished" ->
        if pr_exists? or has_open_pr_action?(assigns, result_data), do: :finished, else: :finished

      true ->
        :other
    end
  end

  defp has_open_pr_action?(_assigns, _result_data), do: false

  defp can_open_pr_finished?(%{status: "finished"}, false, result_id), do: not is_nil(result_id)
  defp can_open_pr_finished?(_, _, _), do: false

  defp can_open_blocked?(%{status: "blocked"}, %{files: files}, false)
       when is_list(files) and files != [],
       do: true

  defp can_open_blocked?(_, _, _), do: false

  defp outcome_reason(%{status: "waiting_decision"}, _data) do
    "This run's process has stopped, so it cannot receive an answer."
  end

  defp outcome_reason(%{status: "error"} = run, data) do
    Helpers.plain_preview_line(run.error_message) ||
      Helpers.plain_preview_line(data && data.reason) ||
      Helpers.run_stop_reason(run, []) ||
      Helpers.outcome_label(run.status)
  end

  defp outcome_reason(run, data) do
    Helpers.markdown_preview_line(run.error_message) ||
      footer_reason_text(data) ||
      Helpers.run_stop_reason(run, []) ||
      Helpers.outcome_label(run.status)
  end

  defp footer_reason_text(%{reason: reason, reason_format: :plain}),
    do: Helpers.plain_preview_line(reason)

  defp footer_reason_text(%{reason: reason}), do: Helpers.markdown_preview_line(reason)
  defp footer_reason_text(_), do: nil

  defp display_step_status(%{"status" => "running"}, false), do: "Stopped"
  defp display_step_status(%{"status" => status}, _live?), do: status
  defp display_step_status(_, _), do: "pending"

  defp step_duration(entry, now) do
    started = parse_iso(entry["started_at"])

    finished =
      parse_iso(entry["finished_at"]) || if(entry["status"] == "running", do: now, else: nil)

    if started && finished do
      Helpers.format_duration_ms(max(DateTime.diff(finished, started, :millisecond), 0)) || ""
    else
      ""
    end
  end

  defp parse_iso(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> dt
      _ -> nil
    end
  end

  defp parse_iso(value), do: value
end
