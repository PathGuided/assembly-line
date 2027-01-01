defmodule FactoryHarnessUi.EvidenceArtifacts do
  @moduledoc """
  Normalizes, validates, and safely serves `verification-planning.evidence.v1`
  multi-modal verification evidence (app screenshots, diff test coverage,
  InfoSec/Casework audits, performance telemetry, and migration rehearsals)
  along with canonical epistemic receipt types and human review sign-offs.
  """

  alias FactoryHarnessUi.{Repo, Threads}
  alias FactoryHarnessUi.Threads.Verification

  @receipt_types %{
    "tried-to-break-it" => %{
      id: "tried-to-break-it",
      label: "Tried to break it",
      short: "InfoSec",
      rank: 0,
      shows: "The named abuse or failure condition is refused.",
      limit: "Abuses or failures nobody named."
    },
    "compared-it" => %{
      id: "compared-it",
      label: "Compared it",
      short: "Compare",
      rank: 1,
      shows: "Agreement with an independent answer on the cases compared.",
      limit: "Cases not compared, or cases where both answers are wrong."
    },
    "rehearsed-it" => %{
      id: "rehearsed-it",
      label: "Rehearsed it",
      short: "Migration",
      rank: 2,
      shows: "The procedure works on a disposable copy.",
      limit: "That it was run for real, or works on data unlike the copy."
    },
    "used-it" => %{
      id: "used-it",
      label: "Used it",
      short: "E2E",
      rank: 3,
      shows: "The path works end to end in that environment.",
      limit: "Cases the path did not visit."
    },
    "ran-it" => %{
      id: "ran-it",
      label: "Ran it",
      short: "Coverage",
      rank: 4,
      shows: "The behavior for the cases in the check.",
      limit: "That the running application reaches that code."
    },
    "measured-it" => %{
      id: "measured-it",
      label: "Measured it",
      short: "Perf",
      rank: 5,
      shows: "The measurement, on that machine and data.",
      limit: "Behavior under other load."
    },
    "read-it" => %{
      id: "read-it",
      label: "Read it",
      short: "Static",
      rank: 6,
      shows: "The named concern was looked for in named code and not found.",
      limit: "Concerns not named."
    },
    "looked-at-it" => %{
      id: "looked-at-it",
      label: "Looked at it",
      short: "Visual",
      rank: 7,
      shows: "What appeared, in the states captured.",
      limit: "That anything was saved, permitted, or correct underneath."
    },
    "watched-it" => %{
      id: "watched-it",
      label: "Watched it",
      short: "Watch",
      rank: 8,
      shows: "What happened after release.",
      limit: "Anything until the change is released and observed."
    }
  }

  @kind_defaults %{
    "visual" => "looked-at-it",
    "coverage" => "ran-it",
    "security" => "tried-to-break-it",
    "performance" => "measured-it",
    "migration" => "rehearsed-it",
    "generic" => "ran-it"
  }

  @allowed_extensions %{
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".webp" => "image/webp",
    ".gif" => "image/gif",
    ".json" => "application/json",
    ".txt" => "text/plain; charset=utf-8"
  }

  @doc "Returns the canonical map of `verification-planning` epistemic receipt types."
  def receipt_types, do: @receipt_types

  @doc "Looks up epistemic metadata (`label`, `short`, `shows`, `limit`) for a receipt type."
  def receipt_type(type_id) when is_binary(type_id) do
    Map.get(@receipt_types, type_id, @receipt_types["ran-it"])
  end

  def receipt_type(_), do: @receipt_types["ran-it"]

  @doc """
  Normalizes a gate into a presentation-ready evidence view model combining
  verdict gate fields, plan gate fields, and any `verification-planning.evidence.v1`
  artifact embedded in the gate or its receipt file.
  """
  def gate_evidence(verdict_gate, plan_gate \\ nil, verification \\ nil) do
    vg = verdict_gate || %{}
    pg = plan_gate || %{}

    raw_evidence =
      cond do
        is_map(vg["evidence"]) -> vg["evidence"]
        is_map(pg["evidence"]) -> pg["evidence"]
        true -> load_evidence_from_receipt(vg["receipt_path"], verification)
      end

    receipt_type_id =
      (raw_evidence && raw_evidence["receiptType"]) ||
        vg["type"] ||
        pg["type"] ||
        Map.get(@kind_defaults, raw_evidence && raw_evidence["kind"], "ran-it")

    rt = receipt_type(receipt_type_id)

    kind =
      cond do
        is_binary(raw_evidence && raw_evidence["kind"]) -> raw_evidence["kind"]
        receipt_type_id == "looked-at-it" -> "visual"
        receipt_type_id == "measured-it" -> "performance"
        receipt_type_id in ["tried-to-break-it", "read-it"] -> "security"
        receipt_type_id in ["rehearsed-it", "watched-it"] -> "migration"
        true -> "generic"
      end

    epistemic =
      case raw_evidence && raw_evidence["epistemic"] do
        %{"label" => _, "shows" => _, "limit" => _} = ep ->
          ep

        _ ->
          %{
            "label" => rt.label,
            "shows" => rt.shows,
            "limit" => vg["boundary"] || pg["boundary"] || rt.limit
          }
      end

    %{
      kind: kind,
      receipt_type: receipt_type_id,
      receipt_meta: rt,
      epistemic: epistemic,
      structured?: is_map(raw_evidence),
      summary: (raw_evidence && raw_evidence["summary"]) || vg["proof"] || pg["proof"],
      digest: vg["evidence_digest"] || (raw_evidence && raw_evidence["sha256"]),
      data: (raw_evidence && raw_evidence["data"]) || %{},
      raw: raw_evidence
    }
  end

  @doc "Joins plan and result rows by gate ID, retaining phases not run locally."
  def gates(plan, verdict) do
    planned = plan["gates"] || []
    results = verdict["gates"] || []
    by_id = Map.new(results, &{&1["id"], &1})
    ids = MapSet.new(planned, & &1["id"])

    Enum.map(planned, fn gate ->
      result = Map.get(by_id, gate["id"], %{})

      gate
      |> Map.drop(["signed", "receipt_path"])
      |> Map.merge(result, fn _key, old, new -> if is_nil(new), do: old, else: new end)
    end) ++ Enum.reject(results, &MapSet.member?(ids, &1["id"]))
  end

  @doc "Computes readiness for each phase independently."
  def phase_readiness(%Verification{} = v) do
    grouped = gates(v.plan_json, v.verdict_json) |> Enum.group_by(&(&1["phase"] || "merge"))
    merge_gates = Map.get(grouped, "merge", [])
    deploy_gates = Map.get(grouped, "deploy", [])
    post_deploy_gates = Map.get(grouped, "post-deploy", [])

    %{
      merge: summarize_phase("merge", merge_gates, v.status),
      deploy: summarize_phase("deploy", deploy_gates, v.status),
      post_deploy: summarize_phase("post-deploy", post_deploy_gates, v.status)
    }
  end

  def phase_readiness(_),
    do: %{merge: %{label: "Merge: planned", tone: :neutral}, deploy: nil, post_deploy: nil}

  defp summarize_phase("merge", gates, status) do
    failed = Enum.count(gates, &(&1["status"] == "failed"))
    passed = Enum.count(gates, &(&1["status"] == "passed"))
    total = length(gates)

    cond do
      status == "unsafe" or failed > 0 ->
        %{label: "Merge: BLOCKED", tone: :error, passed: passed, total: total}

      status == "safe" ->
        %{label: "Merge: SAFE", tone: :success, passed: passed, total: total}

      status == "running" ->
        %{
          label: "Merge: RUNNING (#{passed}/#{total})",
          tone: :active,
          passed: passed,
          total: total
        }

      true ->
        %{
          label: "Merge: #{total} #{if total == 1, do: "gate", else: "gates"}",
          tone: :neutral,
          passed: passed,
          total: total
        }
    end
  end

  defp summarize_phase("deploy", [], _status), do: nil

  defp summarize_phase("deploy", gates, status) do
    failed = Enum.count(gates, &(&1["status"] == "failed"))
    passed = Enum.count(gates, &(&1["status"] == "passed"))
    total = length(gates)

    cond do
      failed > 0 ->
        %{label: "Deploy: FAILED", tone: :error, passed: passed, total: total}

      status == "unsafe" ->
        %{label: "Deploy: HELD", tone: :neutral, passed: passed, total: total}

      passed == total and total > 0 ->
        %{label: "Deploy: REHEARSED", tone: :success, passed: passed, total: total}

      true ->
        %{label: "Deploy: #{total} rehearsal", tone: :neutral, passed: passed, total: total}
    end
  end

  defp summarize_phase("post-deploy", [], _status), do: nil

  defp summarize_phase("post-deploy", gates, _status) do
    passed = Enum.count(gates, &(&1["status"] == "passed"))
    failed = Enum.count(gates, &(&1["status"] == "failed"))
    total = length(gates)

    cond do
      failed > 0 ->
        %{label: "Post-deploy: ALERT", tone: :error, passed: passed, total: total}

      passed == total and total > 0 ->
        %{label: "Post-deploy: WATCHED", tone: :success, passed: passed, total: total}

      true ->
        %{label: "Post-deploy: WATCH QUEUED", tone: :neutral, passed: passed, total: total}
    end
  end

  @doc """
  Safely resolves a relative artifact path (e.g. a captured PNG screenshot)
  within `verification`'s plan or receipts directory. Rejects absolute paths,
  `..` traversal, symlinks escaping the root, and disallowed file extensions.
  """
  def resolve_artifact_file(_, []), do: {:error, :invalid_path}

  def resolve_artifact_file(%Verification{} = v, rel_segments) when is_list(rel_segments) do
    rel_path = Path.join(rel_segments)
    resolve_artifact_file(v, rel_path)
  end

  def resolve_artifact_file(%Verification{} = v, rel_path) when is_binary(rel_path) do
    ext = rel_path |> Path.extname() |> String.downcase()

    cond do
      rel_path == "" or String.starts_with?(rel_path, "/") ->
        {:error, :invalid_path}

      String.contains?(rel_path, "..") ->
        {:error, :path_traversal}

      not Map.has_key?(@allowed_extensions, ext) ->
        {:error, :unsupported_type}

      true ->
        roots =
          [
            plan_dir(v),
            receipts_dir(v)
          ]
          |> Enum.filter(&(is_binary(&1) and &1 != ""))
          |> Enum.map(&Path.expand/1)
          |> Enum.uniq()

        Enum.find_value(roots, {:error, :not_found}, fn root ->
          if candidate = confined_file(root, rel_path) do
            {:ok, candidate, Map.fetch!(@allowed_extensions, ext)}
          else
            nil
          end
        end)
    end
  end

  def resolve_artifact_file(_, _), do: {:error, :invalid_path}

  defp plan_dir(%{plan_path: path}) when is_binary(path) and path != "", do: Path.dirname(path)
  defp plan_dir(_), do: nil

  # When receipts are nested under the plan, check the parent even if the
  # request resolves relative to the receipts directory itself.
  defp receipts_dir(%{receipts_dir: dir} = v) when is_binary(dir) and dir != "" do
    root = Path.expand(dir)
    parent = plan_dir(v)

    if is_nil(parent) or Path.dirname(root) != Path.expand(parent) or
         match?({:ok, %{type: :directory}}, File.lstat(parent)) do
      root
    end
  end

  defp receipts_dir(_), do: nil

  # The execution checkout is a sibling of the receipts, not a published artifact.
  defp confined_file(root, path) do
    candidate = Path.expand(path, root)
    relative = Path.relative_to(candidate, root)

    with true <- String.starts_with?(candidate, root <> "/"),
         [first | _] = parts <- Path.split(relative),
         false <- String.downcase(first) == "snapshot",
         true <- regular_file?(root, parts) do
      candidate
    else
      _ -> nil
    end
  end

  defp regular_file?(dir, [name | rest]) do
    with {:ok, %{type: :directory}} <- File.lstat(dir) do
      next = Path.join(dir, name)

      case rest do
        [] -> match?({:ok, %{type: :regular}}, File.lstat(next))
        _ -> regular_file?(next, rest)
      end
    else
      _ -> false
    end
  end

  def review_key(action, gate_id, target) when action in ["cover_lines", "accept_risk"],
    do: Jason.encode!([action, gate_id, target])

  def review_key(action, gate_id, _target), do: "#{action}:#{gate_id}"

  @doc "Apply the decision to the reviewed result without overwriting concurrent reviews."
  def record_review_action(%Verification{} = seen, gate_id, action, target)
      when is_binary(target) and is_binary(gate_id) do
    Repo.transact(
      fn ->
        with %Verification{} = current <- Threads.get_verification(seen.id),
             true <- current.status in ["safe", "unsafe", "incomplete"],
             true <- same_result?(seen, current),
             %{} = gate <-
               Enum.find(gates(current.plan_json, current.verdict_json), &(&1["id"] == gate_id)),
             true <- valid_target?(gate_evidence(gate, nil, current), action, target, gate_id) do
          key = review_key(action, gate_id, target)
          reviews = current.verdict_json["reviews"] || %{}

          value =
            action not in ["visual_approved", "accept_risk"] or
              seen.verdict_json["reviews"][key] != true

          verdict = Map.put(current.verdict_json, "reviews", Map.put(reviews, key, value))
          Threads.update_verification(current, %{verdict_json: verdict})
        else
          _ -> {:error, :invalid_review}
        end
      end,
      mode: :immediate
    )
  end

  def record_review_action(_, _, _, _), do: {:error, :invalid_review}

  defp same_result?(seen, current) do
    current.thread_id == seen.thread_id and current.status == seen.status and
      current.started_at == seen.started_at and current.finished_at == seen.finished_at and
      current.plan_json == seen.plan_json and is_map(current.verdict_json) and
      Map.delete(current.verdict_json, "reviews") ==
        Map.delete(seen.verdict_json || %{}, "reviews")
  end

  defp valid_target?(%{kind: "visual", structured?: true}, action, id, id),
    do: action in ["visual_approved", "visual_flagged"]

  defp valid_target?(%{kind: "coverage", data: data}, "cover_lines", path, _),
    do: Enum.any?(data["files"] || [], &(&1["path"] == path))

  defp valid_target?(%{kind: "security", data: data}, "accept_risk", id, _) do
    Enum.any?(data["findings"] || [], fn finding ->
      (finding["id"] || finding["rule"]) == id and
        String.downcase(finding["severity"] || "") in ["medium", "low"]
    end)
  end

  defp valid_target?(_, _, _, _), do: false

  @doc """
  Builds a crisp PR-ready `verification-planning` Markdown receipts block
  reflecting all phases, epistemic receipt types, evidence summaries, and limits.
  """
  def format_pr_receipts_markdown(%Verification{} = v) do
    plan = v.plan_json || %{}
    verdict = v.verdict_json || %{}
    phases = phase_readiness(v)
    gates = gates(plan, verdict)

    signed_note = if verdict["signed"] == true, do: " · Signed Ed25519", else: ""
    head_sha = verdict["headSha"] && String.slice(verdict["headSha"], 0, 8)
    verdict_code = verdict["verdict"] || String.upcase(v.status || "planned")

    header_lines =
      [
        "<!-- verification-planning:receipts -->",
        "### Verification Receipts — `#{verdict_code}`#{signed_note}",
        "",
        "- **Merge readiness:** `#{phases.merge.label}`",
        if(phases.deploy, do: "- **Deploy readiness:** `#{phases.deploy.label}`"),
        if(phases.post_deploy, do: "- **Post-deploy watch:** `#{phases.post_deploy.label}`"),
        if(head_sha, do: "- **Candidate commit:** `#{head_sha}`")
      ]
      |> Enum.reject(&is_nil/1)

    rows =
      Enum.map_join(gates, "\n", fn g ->
        ev = gate_evidence(g, g, v)
        st = String.upcase(to_string(g["status"] || "planned"))
        summary = sanitize_cell(ev.summary || g["command"] || "—")
        limit = sanitize_cell(ev.epistemic["limit"] || "")

        "| `#{g["id"]}` | #{g["phase"] || "merge"} | #{ev.epistemic["label"]} | #{st} | #{summary} *(Limit: #{limit})* |"
      end)

    exclusions = Map.get(plan, "excludedChecks", [])
    gaps = plan |> Map.get("capabilityGaps", []) |> Enum.filter(&(&1["status"] in [nil, "open"]))

    notes =
      Enum.map(exclusions, fn ex ->
        "- `#{ex["id"] || "EX"}` Excluded: #{ex["reason"] || ex["explanation"] || ex["category"]}"
      end) ++
        Enum.map(gaps, fn cg ->
          "- `#{cg["id"] || "CG"}` Open gap: #{cg["description"] || cg["impact"] || cg["capability"]}"
        end)

    notes_block =
      if notes == [] do
        ""
      else
        "\n\n**Honest Limits & Exclusions**\n" <> Enum.join(notes, "\n")
      end

    Enum.join(header_lines, "\n") <>
      "\n\n| Gate | Phase | How we know | Status | What was seen / Limits |\n| --- | --- | --- | --- | --- |\n" <>
      rows <> notes_block <> "\n\n<!-- /verification-planning:receipts -->"
  end

  defp load_evidence_from_receipt(path, %Verification{} = v)
       when is_binary(path) and path != "" do
    with dir when is_binary(dir) <- receipts_dir(v),
         file when is_binary(file) <- confined_file(dir, path),
         {:ok, body} <- File.read(file),
         {:ok, %{"evidence" => %{} = ev}} <- Jason.decode(body) do
      ev
    else
      _ -> nil
    end
  end

  defp load_evidence_from_receipt(_, _), do: nil

  defp sanitize_cell(val) do
    val
    |> to_string()
    |> String.replace(~r/\s+/, " ")
    |> String.replace("|", "\\|")
    |> String.trim()
    |> String.slice(0, 110)
  end
end
