defmodule FactoryHarnessUiWeb.ThreadLive.WorkspaceReposComponents do
  @moduledoc """
  Editorial Settings → Repositories view for managing local Git repositories
  bound to a workspace (inspect health, add, replace with optional open-thread
  retargeting, and remove).
  """
  use FactoryHarnessUiWeb, :html

  attr :workspace, :map, required: true
  attr :repo_statuses, :list, default: []
  attr :repo_feedback, :map, default: nil
  attr :replacing_repo_path, :string, default: nil
  attr :replace_repo_form, :map, default: %{}
  attr :replace_repo_error, :string, default: nil
  attr :confirming_remove_path, :string, default: nil
  attr :add_repo_input, :string, default: ""
  attr :add_repo_error, :string, default: nil

  def workspace_repositories_view(assigns) do
    repo_count = length(assigns.repo_statuses)
    only_one_repo? = repo_count <= 1
    replace_open? = is_binary(assigns.replacing_repo_path)

    assigns =
      assigns
      |> assign(:editable?, assigns.workspace.sync_mode == "local")
      |> assign(:repo_count, repo_count)
      |> assign(:only_one_repo?, only_one_repo?)
      |> assign(:replace_open?, replace_open?)

    ~H"""
    <div
      id="workspace-repositories-view"
      class="flex min-h-0 min-w-0 flex-1 flex-col overflow-hidden bg-white"
    >
      <header class="shrink-0 border-b border-hairline bg-white">
        <div class="flex min-h-[54px] flex-wrap items-center justify-between gap-2.5 px-4 py-2.5 sm:px-6">
          <div class="flex min-w-0 flex-wrap items-center gap-2.5">
            <h1 class="font-display text-[17px] font-semibold leading-tight tracking-[-0.015em] text-ink sm:text-[18px]">
              Repositories
            </h1>
            <span class="truncate rounded-pill bg-canvas px-2.5 py-0.5 font-mono text-[11.5px] font-medium text-muted">
              {@workspace.name}
            </span>
            <span class="rounded-pill bg-surface px-2 py-0.5 font-mono text-[11px] font-medium text-ink-2 tabular-nums">
              {@repo_count} {if @repo_count == 1, do: "repository", else: "repositories"}
            </span>
          </div>

          <div class="flex w-full shrink-0 flex-wrap items-center gap-2 sm:w-auto">
            <.link
              id="repos-environment-link"
              patch={~p"/workspaces/#{@workspace.id}/environment"}
              class="inline-flex min-h-[40px] items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink sm:px-3 md:min-h-0 md:h-8"
            >
              <span>Environment</span>
            </.link>
            <.link
              id="repos-models-link"
              patch={~p"/models?workspace_id=#{@workspace.id}"}
              class="inline-flex min-h-[40px] items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink sm:px-3 md:min-h-0 md:h-8"
            >
              <span>Models</span>
            </.link>
            <.link
              id="repos-accounts-link"
              patch={~p"/accounts?workspace_id=#{@workspace.id}"}
              class="inline-flex min-h-[40px] items-center gap-1 rounded-control border border-hairline-med bg-white px-2.5 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink sm:px-3 md:min-h-0 md:h-8"
            >
              <span class="hidden sm:inline">Accounts &amp; keys</span>
              <span class="sm:hidden">Accounts</span>
            </.link>
          </div>
        </div>
      </header>

      <div
        :if={@repo_feedback}
        id="workspace-repos-feedback"
        role={if @repo_feedback.tone == :error, do: "alert", else: "status"}
        class={[
          "flex shrink-0 items-center justify-between gap-3 border-b border-l-[3px] px-4 py-2.5 text-[13px] sm:px-6",
          @repo_feedback.tone == :error &&
            "border-b-error-border border-l-error-fg bg-error-bg/80 text-error-fg",
          @repo_feedback.tone != :error &&
            "border-b-hairline border-l-pine bg-pine-bg/55 text-pine-fg"
        ]}
      >
        <p class="min-w-0 flex-1 font-medium">{@repo_feedback.message}</p>
        <button
          id="dismiss-repo-feedback-btn"
          type="button"
          phx-click="dismiss_repo_feedback"
          class="shrink-0 cursor-pointer text-[12px] font-semibold underline hover:no-underline"
        >
          Dismiss
        </button>
      </div>

      <div class="min-h-0 flex-1 overflow-y-auto">
        <div class="mx-auto w-full max-w-[920px] space-y-8 px-4 py-6 sm:px-6">
          <section aria-labelledby="linked-repos-heading">
            <div class="flex flex-wrap items-baseline justify-between gap-2 pb-3">
              <div class="min-w-0">
                <h2
                  id="linked-repos-heading"
                  class="font-display text-[15.5px] font-semibold tracking-[-0.01em] text-ink"
                >
                  Linked repositories
                </h2>
                <p class="mt-0.5 text-[13px] text-muted">
                  Local checkouts bound to <span class="font-medium text-ink-2">{@workspace.name}</span>.
                  <%= if @editable? do %>
                    Swap a moved or archived checkout to retarget open threads.
                  <% else %>
                    Repository paths are read-only while this workspace is linked to PathGuided.
                  <% end %>
                </p>
              </div>
              <button
                id="refresh-repo-statuses-btn"
                type="button"
                phx-click="refresh_repo_statuses"
                class="inline-flex min-h-[36px] shrink-0 cursor-pointer items-center gap-1.5 rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-medium text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink md:min-h-0 md:h-8"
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
                  <path d="M13 8a5 5 0 1 1-1.4-3.5M13 2.5v2.8h-2.8" />
                </svg>
                <span>Refresh status</span>
              </button>
            </div>

            <ul id="workspace-repos-list" class="divide-y divide-hairline border-y border-hairline">
              <li
                :for={{repo, idx} <- Enum.with_index(@repo_statuses)}
                id={"repo-row-#{idx}"}
                data-repo-path={repo.path}
                class="py-4"
              >
                <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
                  <div class="min-w-0 flex-1 space-y-1.5">
                    <div class="flex flex-col items-start gap-1 sm:flex-row sm:flex-wrap sm:items-center sm:gap-2">
                      <span class="font-display text-[15px] font-semibold text-ink">
                        {repo.basename}
                      </span>
                      <.repo_status_badge repo={repo} />
                    </div>

                    <p class="break-all font-mono text-[12.5px] leading-[1.45] text-ink-2">
                      {repo.path}
                    </p>

                    <div class="flex flex-wrap items-center gap-x-3 gap-y-1 text-[12px] text-muted">
                      <span class="font-medium text-ink-2 tabular-nums">
                        {repo.active_thread_count} {if repo.active_thread_count == 1,
                          do: "active thread",
                          else: "active threads"}
                        <span
                          :if={repo.total_thread_count > repo.active_thread_count}
                          class="font-normal text-muted"
                        >
                          ({repo.total_thread_count} total)
                        </span>
                      </span>
                      <span
                        :if={is_binary(repo.remote_url) and repo.remote_url != ""}
                        aria-hidden="true"
                      >
                        ·
                      </span>
                      <span
                        :if={is_binary(repo.remote_url) and repo.remote_url != ""}
                        class="break-all font-mono text-[11.5px] text-muted"
                      >
                        {repo.remote_url}
                      </span>
                    </div>
                  </div>

                  <div
                    :if={@editable?}
                    class="flex shrink-0 flex-col items-start gap-1.5 sm:items-end"
                  >
                    <div class="flex flex-wrap items-center gap-2">
                      <button
                        id={"repo-replace-toggle-#{idx}"}
                        type="button"
                        phx-click={
                          if @replacing_repo_path == repo.path,
                            do: "cancel_replace_repo",
                            else: "open_replace_repo"
                        }
                        phx-value-path={repo.path}
                        aria-expanded={to_string(@replacing_repo_path == repo.path)}
                        class={[
                          "inline-flex min-h-[40px] cursor-pointer items-center rounded-control border px-3 text-[12.5px] font-semibold transition-colors md:min-h-0 md:h-8",
                          @replacing_repo_path == repo.path &&
                            "border-pine-border bg-pine-bg text-pine-fg",
                          @replacing_repo_path != repo.path &&
                            "border-hairline-med bg-white text-ink-2 hover:border-border-strong hover:bg-surface hover:text-ink"
                        ]}
                      >
                        {if @replacing_repo_path == repo.path, do: "Close replace", else: "Replace"}
                      </button>

                      <button
                        id={"repo-remove-btn-#{idx}"}
                        type="button"
                        disabled={@only_one_repo?}
                        aria-describedby={if @only_one_repo?, do: "repo-last-hint-#{idx}", else: nil}
                        phx-click={unless @only_one_repo?, do: "request_remove_repo"}
                        phx-value-path={repo.path}
                        class={[
                          "inline-flex min-h-[40px] items-center rounded-control border px-3 text-[12.5px] font-semibold transition-colors md:min-h-0 md:h-8",
                          @only_one_repo? &&
                            "cursor-not-allowed border-hairline bg-canvas text-muted",
                          not @only_one_repo? &&
                            "cursor-pointer border-hairline-med bg-white text-error-fg hover:border-error-border hover:bg-error-bg/60"
                        ]}
                      >
                        Remove
                      </button>
                    </div>

                    <p
                      :if={@only_one_repo?}
                      id={"repo-last-hint-#{idx}"}
                      class="text-[11.5px] text-muted"
                    >
                      A workspace requires at least one repository.
                    </p>
                  </div>
                </div>

                <div
                  :if={@editable? and @replacing_repo_path == repo.path}
                  id="replace-repo-panel"
                  class="mt-4 border-l-[3px] border-l-pine bg-canvas/75 px-4 py-3.5"
                >
                  <form
                    id="replace-repo-form"
                    phx-submit="submit_replace_repo"
                    phx-change="change_replace_repo"
                    class="space-y-3"
                  >
                    <input type="hidden" name="replace[old_path]" value={repo.path} />

                    <div>
                      <label
                        for="replace-repo-new-path"
                        class="block text-[12.5px] font-semibold text-ink"
                      >
                        New local repository path
                      </label>
                      <input
                        id="replace-repo-new-path"
                        name="replace[new_path]"
                        type="text"
                        required
                        value={@replace_repo_form["new_path"] || ""}
                        placeholder="/path/to/replacement-repository"
                        class="mt-1.5 h-10 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
                      />
                    </div>

                    <div
                      :if={@replace_repo_error}
                      id="replace-repo-error"
                      role="alert"
                      class="border-l-[3px] border-l-error-fg bg-error-bg/80 px-3 py-2 text-[12.5px] font-medium text-error-fg"
                    >
                      {@replace_repo_error}
                    </div>

                    <div :if={repo.active_thread_count > 0} class="flex items-start gap-2 pt-0.5">
                      <input type="hidden" name="replace[retarget_threads]" value="false" />
                      <input
                        id="replace-repo-retarget"
                        type="checkbox"
                        name="replace[retarget_threads]"
                        value="true"
                        checked={@replace_repo_form["retarget_threads"] != "false"}
                        class="mt-0.5 h-4 w-4 accent-pine"
                      />
                      <label for="replace-repo-retarget" class="text-[13px] text-ink">
                        Retarget {repo.active_thread_count} open {if repo.active_thread_count == 1,
                          do: "thread",
                          else: "threads"} to the new repository
                      </label>
                    </div>

                    <div class="flex flex-wrap items-center gap-2 pt-1">
                      <button
                        id="save-replace-repo-btn"
                        type="submit"
                        phx-disable-with="Saving…"
                        class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60 md:min-h-0 md:h-9"
                      >
                        Save replacement
                      </button>
                      <button
                        id="cancel-replace-repo-btn"
                        type="button"
                        phx-click="cancel_replace_repo"
                        class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink-2 transition-colors hover:border-border-strong hover:bg-surface hover:text-ink md:min-h-0 md:h-9"
                      >
                        Cancel
                      </button>
                    </div>
                  </form>
                </div>

                <div
                  :if={@editable? and @confirming_remove_path == repo.path}
                  id="confirm-remove-repo-panel"
                  role="region"
                  aria-label="Confirm repository removal"
                  class="mt-4 border-l-[3px] border-l-caution-fg bg-caution-bg/70 px-4 py-3 text-[13px] text-ink"
                >
                  <p class="font-medium text-ink">
                    {repo.active_thread_count} open {if repo.active_thread_count == 1,
                      do: "thread points",
                      else: "threads point"} to <span class="font-mono font-semibold">{repo.basename}</span>.
                  </p>
                  <p class="mt-1 text-[12.5px] leading-[1.45] text-ink-2">
                    Removing this repository unbinds it from the workspace. Those open threads will remain intact and show an inline retarget notice until reassigned.
                  </p>
                  <div class="mt-3 flex flex-wrap items-center gap-2">
                    <button
                      id="confirm-remove-repo-btn"
                      type="button"
                      phx-click="confirm_remove_repo"
                      phx-value-path={repo.path}
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-error-border bg-white px-3.5 text-[12.5px] font-semibold text-error-fg transition-colors hover:bg-error-bg/70 md:min-h-0 md:h-8"
                    >
                      Remove repository
                    </button>
                    <button
                      id="cancel-remove-repo-btn"
                      type="button"
                      phx-click="cancel_remove_repo"
                      class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3 text-[12.5px] font-semibold text-ink-2 transition-colors hover:bg-surface hover:text-ink md:min-h-0 md:h-8"
                    >
                      Cancel
                    </button>
                  </div>
                </div>
              </li>
            </ul>
          </section>

          <section
            :if={@editable?}
            aria-labelledby="add-repo-heading"
            class="border-t border-hairline pt-6"
          >
            <h2
              id="add-repo-heading"
              class="font-display text-[15.5px] font-semibold tracking-[-0.01em] text-ink"
            >
              Add repository
            </h2>
            <p class="mt-0.5 text-[13px] text-muted">
              Bind another local directory to this workspace. Existing threads stay pointed at their current repository.
            </p>

            <form
              id="add-repo-form"
              phx-submit="add_workspace_repo"
              phx-change="change_add_repo"
              class="mt-4 space-y-3"
            >
              <div
                :if={@add_repo_error}
                id="add-repo-error"
                role="alert"
                class="border-l-[3px] border-l-error-fg bg-error-bg/80 px-3 py-2 text-[12.5px] font-medium text-error-fg"
              >
                {@add_repo_error}
              </div>

              <div class="flex flex-col gap-2.5 sm:flex-row sm:items-end">
                <div class="min-w-0 flex-1">
                  <label
                    for="add-repo-path-input"
                    class="block text-[12.5px] font-semibold text-ink"
                  >
                    Local repository path
                  </label>
                  <input
                    id="add-repo-path-input"
                    name="repo[path]"
                    type="text"
                    required
                    value={@add_repo_input}
                    placeholder="~/code/your-repository"
                    class="mt-1.5 h-10 w-full rounded-control border border-input-border bg-white px-3 font-mono text-[13px] text-ink placeholder:text-sublabel focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15"
                  />
                </div>

                <button
                  id="add-repo-submit-btn"
                  type="submit"
                  phx-disable-with="Adding…"
                  class={[
                    "inline-flex min-h-[40px] shrink-0 cursor-pointer items-center justify-center rounded-control px-4 text-[13px] font-semibold transition-colors disabled:opacity-60 sm:h-10",
                    not @replace_open? && "bg-cta text-white hover:bg-cta-hover",
                    @replace_open? &&
                      "border border-hairline-med bg-white text-ink hover:border-border-strong hover:bg-surface"
                  ]}
                >
                  Add repository
                </button>
              </div>
            </form>
          </section>
        </div>
      </div>
    </div>
    """
  end

  attr :repo, :map, required: true

  defp repo_status_badge(assigns) do
    ~H"""
    <%= cond do %>
      <% not @repo.exists? -> %>
        <span class="inline-flex max-w-full items-center truncate rounded-pill bg-error-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-error-fg">
          Missing on disk
        </span>
      <% not @repo.git_repo? -> %>
        <span class="inline-flex max-w-full items-center truncate rounded-pill bg-caution-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-caution-fg">
          Not a Git repo
        </span>
      <% is_nil(@repo.dirty?) -> %>
        <span class="inline-flex max-w-full items-center truncate rounded-pill bg-caution-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-caution-fg">
          Status unavailable{if @repo.branch, do: " · #{@repo.branch}", else: ""}
        </span>
      <% @repo.dirty? -> %>
        <span class="inline-flex max-w-full items-center truncate rounded-pill bg-caution-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-caution-fg">
          Uncommitted changes{if @repo.branch, do: " · #{@repo.branch}", else: ""}
        </span>
      <% true -> %>
        <span class="inline-flex max-w-full items-center truncate rounded-pill bg-pine-bg px-2 py-0.5 font-mono text-[11px] font-semibold text-pine-fg">
          Clean{if @repo.branch, do: " · #{@repo.branch}", else: ""}
        </span>
    <% end %>
    """
  end
end
