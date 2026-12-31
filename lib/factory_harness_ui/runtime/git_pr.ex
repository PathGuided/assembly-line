defmodule FactoryHarnessUi.Runtime.GitPr do
  @moduledoc """
  Git diff inspection and GitHub Pull Request creation for isolated Factory Harness runs.

  All Git operations run strictly inside `run.checkout_dir`, never mutating the
  user's original working tree. Supports injectable `:gh_cmd_fun` (via `opts` or
  `Application.get_env(:factory_harness_ui, :gh_cmd_fun)`) for deterministic tests.
  """

  alias FactoryHarnessUi.{Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Runtime.{PlannerRunner, RunServer, VerificationServer}
  alias FactoryHarnessUi.Threads.{Run, Thread}

  @gh_sync_timeout_ms 5_000

  @type diff_file :: %{
          path: String.t(),
          additions: non_neg_integer(),
          deletions: non_neg_integer()
        }

  @type checkout_info :: %{
          exists?: boolean(),
          isolation: String.t(),
          branch: String.t() | nil,
          start_commit: String.t() | nil,
          target_pr_branch: String.t() | nil,
          checkout_dir: String.t() | nil
        }

  @doc """
  Inspects a run's isolated checkout directory (read-only) and returns branch,
  commit, isolation mode, and target PR branch metadata. Safe when missing.
  """
  @spec checkout_info(Run.t() | nil, Thread.t() | nil) :: checkout_info()
  def checkout_info(run, thread \\ nil)

  def checkout_info(%Run{checkout_dir: checkout_dir} = run, thread) do
    target_branch = target_pr_branch(thread)

    if is_binary(checkout_dir) and checkout_dir != "" and File.dir?(checkout_dir) do
      %{
        exists?: true,
        isolation: detect_isolation(checkout_dir),
        branch: current_branch(checkout_dir),
        start_commit: resolve_short_start_commit(checkout_dir, run),
        target_pr_branch: target_branch,
        checkout_dir: checkout_dir
      }
    else
      %{
        exists?: false,
        isolation: "missing",
        branch: nil,
        start_commit: short_sha(extract_start_commit(run)),
        target_pr_branch: target_branch,
        checkout_dir: checkout_dir
      }
    end
  end

  def checkout_info(_nil_or_other, thread) do
    %{
      exists?: false,
      isolation: "missing",
      branch: nil,
      start_commit: nil,
      target_pr_branch: target_pr_branch(thread),
      checkout_dir: nil
    }
  end

  @doc """
  Computes per-file diff stats and unified diff text inside `run.checkout_dir`,
  including untracked files via `git add -N`.
  """
  @spec diff_summary(Run.t()) ::
          {:ok, %{files: [diff_file()], raw: binary()}} | {:error, term()}
  def diff_summary(%Run{checkout_dir: checkout_dir} = run) do
    with :ok <- validate_checkout(checkout_dir),
         :ok <- mark_untracked_files(checkout_dir),
         diff_base = resolve_diff_base(checkout_dir, run),
         {:ok, numstat_out} <- git(checkout_dir, ["diff", "--numstat", diff_base]),
         {:ok, raw_diff} <- git(checkout_dir, ["diff", diff_base]) do
      files = parse_numstat(numstat_out)
      {:ok, %{files: files, raw: raw_diff}}
    end
  end

  @doc "Lists changes for PR drafting without reading a patch or changing the index."
  def draft_summary(%Run{checkout_dir: dir} = run) do
    with :ok <- validate_checkout(dir),
         base = resolve_diff_base(dir, run),
         {:ok, stats} <- git(dir, ["diff", "--numstat", base]),
         {:ok, changes} <- git(dir, ["diff", "--name-status", "--diff-filter=AD", base]),
         {:ok, untracked} <- git(dir, ["ls-files", "--others", "--exclude-standard", "-z"]) do
      new_files =
        untracked
        |> String.split(<<0>>, trim: true)
        |> Enum.map(&%{path: &1, untracked: true})

      # Line counts alone cannot distinguish an append from a new file.
      statuses =
        for <<status, ?\t, path::binary>> <- String.split(changes, "\n", trim: true),
            into: %{},
            do: {path, <<status>>}

      tracked =
        Enum.map(parse_numstat(stats), &Map.put(&1, :status, Map.get(statuses, &1.path, "M")))

      {:ok, %{files: tracked ++ new_files}}
    end
  end

  @doc """
  Creates branch `spec/<slug>` in `run.checkout_dir`, commits all changes,
  pushes to `origin` (or `:remote` opt), invokes `gh pr create`, updates
  `thread` (`pr_url`, `pr_number`, `status: "pr_open"`), posts a `"pr"`
  message, and broadcasts updates.
  """
  @spec open_pr(Thread.t(), Run.t(), keyword()) ::
          {:ok, %{url: String.t(), number: integer() | nil, branch: String.t()}}
          | {:error, term()}
  def open_pr(%Thread{} = thread, %Run{checkout_dir: checkout_dir} = run, opts \\ []) do
    branch = Keyword.get(opts, :branch) || "spec/#{thread.slug}"
    remote = Keyword.get(opts, :remote, "origin")
    title = non_blank(Keyword.get(opts, :title)) || thread.title || "Spec: #{thread.slug}"
    base = non_blank(Keyword.get(opts, :base))

    with :ok <- validate_checkout(checkout_dir),
         :ok <- validate_run(thread, run, opts),
         {:ok, _} <- ensure_push_remote(thread, checkout_dir, remote),
         {:ok, _} <- ensure_git_identity(checkout_dir),
         body = non_blank(Keyword.get(opts, :body)) || default_pr_body(thread, run),
         {:ok, _} <- git(checkout_dir, ["checkout", "-B", branch]),
         {:ok, _} <- git(checkout_dir, ["add", "-A"]),
         :ok <- commit_staged_changes(checkout_dir, title, run, base),
         {:ok, _} <- git(checkout_dir, ["push", "-u", remote, branch]),
         {:ok, gh_output} <- run_gh_pr_create(checkout_dir, title, body, branch, base, opts),
         {:ok, {pr_url, pr_number}} <- parse_pr_output(gh_output),
         {:ok, updated_thread} <-
           Threads.update_thread(thread, %{
             pr_url: pr_url,
             pr_number: pr_number,
             status: "pr_open"
           }) do
      pr_label = if is_integer(pr_number), do: "##{pr_number}", else: ""

      _ =
        Threads.create_message(updated_thread, %{
          role: "system",
          author: "GitHub",
          kind: "pr",
          body: String.trim("Opened pull request #{pr_label}: #{title}\n#{pr_url}"),
          metadata: %{
            "run_id" => run.id,
            "url" => pr_url,
            "number" => pr_number,
            "branch" => branch,
            "title" => title,
            "allow_blocked" => Keyword.get(opts, :allow_blocked, false) == true
          }
        })

      Threads.broadcast_thread_updated(updated_thread)

      Workspaces.broadcast(
        updated_thread.workspace_id,
        {:workspace_updated, updated_thread.workspace_id}
      )

      {:ok, %{url: pr_url, number: pr_number, branch: branch}}
    end
  end

  @doc """
  Queries GitHub via `gh pr view <pr_number_or_url> --json state,mergedAt,url`
  and reconciles the thread's status (`"merged"`, `"closed"`, or `"pr_open"`).

  Skips threads without a PR, or already `"merged"` unless `force: true`.
  Never crashes when `gh` is unavailable or offline; returns `{:error, reason}`.
  """
  @spec sync_pr_status(Thread.t(), keyword()) ::
          {:ok, :unchanged | {:updated, Thread.t()}} | {:error, term()}
  def sync_pr_status(%Thread{} = thread, opts \\ []) do
    force? = Keyword.get(opts, :force, false)
    pr_url = non_blank(thread.pr_url)

    cond do
      is_nil(pr_url) and not is_integer(thread.pr_number) ->
        {:ok, :unchanged}

      thread.status == "merged" and not force? ->
        {:ok, :unchanged}

      true ->
        with {:ok, raw_json} <- run_gh_pr_view(thread, pr_url, opts),
             {:ok, %{} = data} <- decode_pr_view_json(raw_json) do
          apply_pr_state(thread, data)
        end
    end
  end

  @doc """
  Syncs GitHub PR status for all threads with a PR in `workspace_id`
  (skipping already `"merged"` threads unless `force: true`).
  """
  @spec sync_workspace_prs(integer(), keyword()) ::
          {:ok,
           %{
             checked: non_neg_integer(),
             updated: non_neg_integer(),
             merged: non_neg_integer(),
             closed: non_neg_integer(),
             unchanged: non_neg_integer(),
             errors: non_neg_integer()
           }}
  def sync_workspace_prs(workspace_id, opts \\ []) do
    force? = Keyword.get(opts, :force, false)

    targets =
      workspace_id
      |> Threads.list_threads()
      |> Enum.filter(fn t ->
        (is_integer(t.pr_number) or not is_nil(non_blank(t.pr_url))) and
          (force? or t.status != "merged")
      end)

    initial = %{checked: 0, updated: 0, merged: 0, closed: 0, unchanged: 0, errors: 0}

    summary =
      Enum.reduce(targets, initial, fn thread, acc ->
        acc = %{acc | checked: acc.checked + 1}

        case sync_pr_status(thread, opts) do
          {:ok, {:updated, %Thread{status: "merged"}}} ->
            %{acc | updated: acc.updated + 1, merged: acc.merged + 1}

          {:ok, {:updated, %Thread{status: "closed"}}} ->
            %{acc | updated: acc.updated + 1, closed: acc.closed + 1}

          {:ok, {:updated, _}} ->
            %{acc | updated: acc.updated + 1}

          {:ok, :unchanged} ->
            %{acc | unchanged: acc.unchanged + 1}

          {:error, _reason} ->
            %{acc | errors: acc.errors + 1}
        end
      end)

    {:ok, summary}
  end

  # --- Git helpers ---

  defp validate_run(%Thread{id: id}, %Run{thread_id: id, status: "finished"}, _opts), do: :ok

  defp validate_run(%Thread{id: id}, %Run{thread_id: id, status: "blocked"}, opts) do
    if Keyword.get(opts, :allow_blocked, false) == true, do: :ok, else: {:error, :invalid_run}
  end

  defp validate_run(_, _, _), do: {:error, :invalid_run}

  defp detect_isolation(checkout_dir) do
    git_path = Path.join(checkout_dir, ".git")

    cond do
      File.dir?(git_path) -> "isolated_clone"
      File.regular?(git_path) -> "worktree"
      true -> "missing"
    end
  end

  defp current_branch(checkout_dir) do
    case git(checkout_dir, ["rev-parse", "--abbrev-ref", "HEAD"]) do
      {:ok, out} -> non_blank(out)
      _ -> nil
    end
  end

  defp resolve_short_start_commit(checkout_dir, run) do
    case extract_start_commit(run) do
      ref when is_binary(ref) ->
        case git(checkout_dir, [
               "rev-parse",
               "--short=7",
               "--verify",
               "--end-of-options",
               "#{ref}^{commit}"
             ]) do
          {:ok, sha} -> non_blank(sha) || short_sha(ref)
          _ -> short_sha(ref)
        end

      nil ->
        case git(checkout_dir, ["rev-parse", "--short=7", "HEAD"]) do
          {:ok, sha} -> non_blank(sha)
          _ -> nil
        end
    end
  end

  defp extract_start_commit(%Run{result_json: %{"start_commit" => ref}}) when is_binary(ref) do
    non_blank(ref)
  end

  defp extract_start_commit(_), do: nil

  defp short_sha(sha) when is_binary(sha) do
    trimmed = String.trim(sha)

    if trimmed == "" do
      nil
    else
      String.slice(trimmed, 0, 7)
    end
  end

  defp short_sha(_), do: nil

  defp target_pr_branch(%Thread{slug: slug}) when is_binary(slug) do
    case non_blank(slug) do
      nil -> nil
      clean -> "spec/#{clean}"
    end
  end

  defp target_pr_branch(_), do: nil

  defp validate_checkout(checkout_dir) when is_binary(checkout_dir) and checkout_dir != "" do
    if File.dir?(checkout_dir) do
      :ok
    else
      {:error, :checkout_not_found}
    end
  end

  defp validate_checkout(_), do: {:error, :checkout_not_found}

  defp mark_untracked_files(checkout_dir) do
    case System.cmd(
           "git",
           ["-C", checkout_dir, "ls-files", "--others", "--exclude-standard", "-z"],
           stderr_to_stdout: true
         ) do
      {"", 0} ->
        :ok

      {output, 0} ->
        paths =
          output
          |> String.split(<<0>>, trim: true)
          |> Enum.reject(&(&1 == ""))

        paths
        |> Enum.chunk_every(100)
        |> Enum.reduce_while(:ok, fn chunk, :ok ->
          case git(checkout_dir, ["add", "-N", "--" | chunk]) do
            {:ok, _} -> {:cont, :ok}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)

      {out, code} ->
        {:error, {:git_failed, code, String.trim(out)}}
    end
  end

  # A run can contain both commits and pending edits. Review everything we would push.
  defp resolve_diff_base(checkout_dir, %Run{result_json: %{"start_commit" => ref}})
       when is_binary(ref) and ref != "" do
    case git(checkout_dir, ["rev-parse", "--verify", "--end-of-options", "#{ref}^{commit}"]) do
      {:ok, sha} -> String.trim(sha)
      _ -> "HEAD"
    end
  end

  defp resolve_diff_base(_, _), do: "HEAD"

  defp parse_numstat(output) when is_binary(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.flat_map(fn line ->
      case String.split(line, "\t", parts: 3) do
        [adds_str, dels_str, path] when path != "" ->
          [
            %{
              path: path,
              additions: parse_stat_int(adds_str),
              deletions: parse_stat_int(dels_str)
            }
          ]

        _ ->
          []
      end
    end)
  end

  defp parse_stat_int("-"), do: 0

  defp parse_stat_int(str) do
    case Integer.parse(str) do
      {n, ""} when n >= 0 -> n
      _ -> 0
    end
  end

  defp ensure_git_identity(checkout_dir) do
    name_ok? =
      match?(
        {_, 0},
        System.cmd("git", ["-C", checkout_dir, "config", "user.name"], stderr_to_stdout: true)
      )

    email_ok? =
      match?(
        {_, 0},
        System.cmd("git", ["-C", checkout_dir, "config", "user.email"], stderr_to_stdout: true)
      )

    with {:ok, _} <-
           if(name_ok?,
             do: {:ok, ""},
             else: git(checkout_dir, ["config", "user.name", "Factory Harness"])
           ),
         {:ok, _} <-
           if(email_ok?,
             do: {:ok, ""},
             else: git(checkout_dir, ["config", "user.email", "factory-harness@local"])
           ) do
      {:ok, :configured}
    end
  end

  defp ensure_push_remote(%Thread{repo_path: repo_path}, checkout_dir, "origin")
       when is_binary(repo_path) and repo_path != "" do
    # A local clone defaults to pushing into its source working repository.
    with {:ok, upstream_url} <- git(repo_path, ["remote", "get-url", "--push", "origin"]),
         url when url != "" <- String.trim(upstream_url),
         false <- Path.expand(url, repo_path) == Path.expand(repo_path),
         {:ok, _} <- git(checkout_dir, ["remote", "set-url", "origin", url]),
         {:ok, target} <- git(checkout_dir, ["remote", "get-url", "--push", "--all", "origin"]),
         true <- String.trim(target) == url do
      {:ok, :configured}
    else
      _ -> {:error, :missing_upstream}
    end
  end

  defp ensure_push_remote(_, _, "origin"), do: {:error, :missing_upstream}
  defp ensure_push_remote(_thread, _checkout_dir, _remote), do: {:ok, :unchanged}

  defp commit_staged_changes(checkout_dir, title, %Run{result_json: result_json}, base) do
    case System.cmd("git", ["-C", checkout_dir, "diff", "--cached", "--quiet"],
           stderr_to_stdout: true
         ) do
      {_, 1} ->
        case git(checkout_dir, ["commit", "-m", title]) do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end

      {_, 0} ->
        # Allow pushing only if branch already has commits ahead of start_commit or base
        start_commit = is_map(result_json) && non_blank(result_json["start_commit"])
        ref = start_commit || base

        if is_binary(ref) do
          case System.cmd("git", ["-C", checkout_dir, "rev-list", "--count", "#{ref}..HEAD"],
                 stderr_to_stdout: true
               ) do
            {count_str, 0} ->
              case Integer.parse(String.trim(count_str)) do
                {n, _} when n > 0 -> :ok
                _ -> {:error, :no_changes}
              end

            _ ->
              {:error, :no_changes}
          end
        else
          {:error, :no_changes}
        end

      {out, code} ->
        {:error, {:git_failed, code, String.trim(out)}}
    end
  end

  defp run_gh_pr_create(checkout_dir, title, body, branch, base, opts) do
    args =
      ["pr", "create", "--title", title, "--body", body, "--head", branch] ++
        if(is_binary(base), do: ["--base", base], else: [])

    gh_fun =
      Keyword.get(opts, :gh_cmd_fun) ||
        Application.get_env(:factory_harness_ui, :gh_cmd_fun)

    cmd_opts = [cd: checkout_dir, stderr_to_stdout: true]

    result =
      cond do
        is_function(gh_fun, 3) ->
          gh_fun.("gh", args, cmd_opts)

        is_function(gh_fun, 2) ->
          gh_fun.(args, cmd_opts)

        true ->
          case System.find_executable("gh") do
            nil -> {:error, :gh_not_found}
            gh_bin -> System.cmd(gh_bin, args, cmd_opts)
          end
      end

    case result do
      {:error, reason} ->
        {:error, reason}

      {output, 0} when is_binary(output) ->
        {:ok, output}

      {output, code} when is_binary(output) and is_integer(code) ->
        {:error, {:gh_failed, code, String.trim(output)}}

      other ->
        {:error, {:gh_unexpected_result, other}}
    end
  end

  defp parse_pr_output(output) when is_binary(output) do
    case Regex.run(~r{https?://[^\s]+/pull/(\d+)}, output) do
      [url, num_str] ->
        {:ok, {url, String.to_integer(num_str)}}

      nil ->
        case Regex.run(~r{https?://[^\s]+}, output) do
          [url] -> {:ok, {url, nil}}
          nil -> {:error, {:invalid_pr_output, String.trim(output)}}
        end
    end
  end

  def blocked_note(%Run{status: "blocked", result_json: result}) do
    if result && result["reviewed"] == true do
      "> This pull request comes from a blocked run."
    else
      "> This pull request comes from a blocked run that has not completed review."
    end
  end

  def blocked_note(_), do: nil

  defp default_pr_body(thread, run) do
    cost_line =
      if is_number(run.cost_usd) and run.cost_usd > 0 do
        "- Run cost: $#{:erlang.float_to_binary(run.cost_usd * 1.0, decimals: 4)}"
      else
        nil
      end

    files_section =
      case diff_summary(run) do
        {:ok, %{files: [_ | _] = files}} ->
          lines =
            Enum.map_join(files, "\n", fn f ->
              "- `#{f.path}` (+#{f.additions} / -#{f.deletions})"
            end)

          "### Changed files\n\n#{lines}"

        _ ->
          nil
      end

    verification_section =
      run.id
      |> Threads.latest_verification_for_run()
      |> VerificationServer.format_verification_markdown()

    [
      "Implemented spec `#{thread.slug}` via Factory Harness.",
      blocked_note(run),
      cost_line,
      files_section,
      verification_section
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp git(dir, args) do
    case System.cmd("git", ["-C", dir | args], stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      {output, code} -> {:error, {:git_failed, code, String.trim(output)}}
    end
  end

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil

  # --- PR sync helpers ---

  defp run_gh_pr_view(thread, pr_url, opts) do
    # A bare number is scoped to the checkout. Never resolve it in the server's cwd.
    case validate_checkout(thread.repo_path) do
      :ok ->
        ref = pr_url || Integer.to_string(thread.pr_number)
        gh_pr_view(ref, [cd: thread.repo_path, stderr_to_stdout: true], opts)

      _ when is_binary(pr_url) ->
        gh_pr_view(pr_url, [stderr_to_stdout: true], opts)

      error ->
        error
    end
  end

  defp gh_pr_view(pr_ref, cmd_opts, opts) do
    args = ["pr", "view", pr_ref, "--json", "state,mergedAt,url"]

    gh_fun =
      Keyword.get(opts, :gh_cmd_fun) ||
        Application.get_env(:factory_harness_ui, :gh_cmd_fun)

    timeout_ms = Keyword.get(opts, :timeout_ms, @gh_sync_timeout_ms)

    result =
      cond do
        is_function(gh_fun, 3) ->
          safe_invoke_gh(fn -> gh_fun.("gh", args, cmd_opts) end)

        is_function(gh_fun, 2) ->
          safe_invoke_gh(fn -> gh_fun.(args, cmd_opts) end)

        true ->
          case System.find_executable("gh") do
            nil ->
              {:error, :gh_not_found}

            gh_bin ->
              run_cmd_with_timeout(
                fn -> System.cmd(gh_bin, args, cmd_opts) end,
                timeout_ms
              )
          end
      end

    case result do
      {:error, reason} ->
        {:error, reason}

      {output, 0} when is_binary(output) ->
        {:ok, output}

      {output, code} when is_binary(output) and is_integer(code) ->
        {:error, {:gh_failed, code, String.trim(output)}}

      other ->
        {:error, {:gh_unexpected_result, other}}
    end
  end

  defp safe_invoke_gh(fun) do
    fun.()
  rescue
    e -> {:error, {:gh_exception, Exception.message(e)}}
  end

  defp run_cmd_with_timeout(fun, timeout_ms) do
    task =
      Task.async(fn ->
        try do
          fun.()
        rescue
          e -> {:error, {:gh_exception, Exception.message(e)}}
        end
      end)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, :gh_timeout}
    end
  end

  defp decode_pr_view_json(raw) when is_binary(raw) do
    case Jason.decode(String.trim(raw)) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> {:error, {:invalid_pr_json, String.trim(raw)}}
    end
  end

  defp apply_pr_state(thread, data) do
    state = data["state"] |> to_string() |> String.upcase() |> String.trim()

    # Boot, mount and manual refresh can overlap. Acquire SQLite's writer lock
    # before reloading the thread and checking for an existing merge message.
    result =
      Repo.transact(
        fn ->
          case Threads.get_thread(thread.id) do
            %Thread{} = current
            when current.pr_number == thread.pr_number and current.pr_url == thread.pr_url and
                   current.repo_path == thread.repo_path and
                   (current.status == thread.status or state == "MERGED") ->
              persist_pr_state(current, state, data)

            _ ->
              {:ok, :unchanged}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, {:updated, updated}} -> broadcast_pr_sync_update(updated)
      _ -> :ok
    end

    result
  end

  defp persist_pr_state(thread, state, data) do
    pr_url = non_blank(thread.pr_url) || non_blank(data["url"])
    merged_at = non_blank(data["mergedAt"])

    next_status =
      case state do
        "MERGED" ->
          "merged"

        "CLOSED" ->
          "closed"

        "OPEN" when thread.status in ["working", "closed"] ->
          unless RunServer.active?(thread.id) or PlannerRunner.active?(thread.id), do: "pr_open"

        _ ->
          nil
      end

    cond do
      is_nil(next_status) ->
        {:ok, :unchanged}

      thread.status == next_status and thread.pr_url == pr_url ->
        with :ok <- maybe_post_merged_message(thread, pr_url, merged_at),
             do: {:ok, :unchanged}

      true ->
        with {:ok, updated} <-
               thread |> Thread.changeset(%{status: next_status, pr_url: pr_url}) |> Repo.update(),
             :ok <- maybe_post_merged_message(updated, pr_url, merged_at) do
          {:ok, {:updated, updated}}
        end
    end
  end

  defp maybe_post_merged_message(%Thread{status: status}, _, _) when status != "merged", do: :ok

  defp maybe_post_merged_message(%Thread{} = thread, pr_url, merged_at) do
    already_posted? =
      thread.id
      |> Threads.list_messages()
      |> Enum.any?(fn msg ->
        msg.kind == "pr" and is_map(msg.metadata) and msg.metadata["event"] == "merged" and
          ((is_integer(thread.pr_number) and msg.metadata["number"] == thread.pr_number) or
             (is_binary(pr_url) and msg.metadata["url"] == pr_url) or
             (is_nil(thread.pr_number) and is_nil(pr_url)))
      end)

    if already_posted? do
      :ok
    else
      body =
        if is_integer(thread.pr_number) do
          "Pull request ##{thread.pr_number} was merged."
        else
          "Pull request was merged."
        end

      metadata =
        %{"event" => "merged", "merged_at" => merged_at}
        |> then(fn m -> if pr_url, do: Map.put(m, "url", pr_url), else: m end)
        |> then(fn m ->
          if is_integer(thread.pr_number), do: Map.put(m, "number", thread.pr_number), else: m
        end)

      with {:ok, _} <-
             Threads.create_message(thread, %{
               role: "system",
               author: "GitHub",
               kind: "pr",
               body: body,
               metadata: metadata
             }),
           do: :ok
    end
  end

  defp broadcast_pr_sync_update(%Thread{} = thread) do
    Threads.broadcast_thread_updated(thread)
    Workspaces.broadcast(thread.workspace_id, {:workspace_updated, thread.workspace_id})
    :ok
  end
end
