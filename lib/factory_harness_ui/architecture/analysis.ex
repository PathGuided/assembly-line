defmodule FactoryHarnessUi.Architecture.Analysis do
  @moduledoc "Reconcile file ownership and regenerate changed components and their consumers."

  require Logger

  alias FactoryHarnessUi.{Reasoning, UtilityModel, Workspaces}
  alias FactoryHarnessUi.Architecture.{Citations, Publication, Snapshot, Store}

  @map_skill Path.expand("../../../priv/skills/architecture-map/SKILL.md", __DIR__)
  @component_skill Path.expand("../../../priv/skills/architecture-component/SKILL.md", __DIR__)
  @external_resource @map_skill
  @external_resource @component_skill
  @map File.read!(@map_skill)
  @component File.read!(@component_skill)

  def run(c, source, consent, authorize, progress) do
    previous = Publication.current(c)

    with {:ok, revision} <- snapshot_result(Snapshot.tip(c, source)) do
      revision = Map.put(revision, "consent", consent)

      if previous && Map.take(previous, Map.keys(revision)) == revision do
        :current
      else
        progress.(:mapping)

        with {:ok, dir, files} <- snapshot_result(Snapshot.files(c, source, revision)) do
          context = %{
            checkout: c,
            dir: dir,
            authorize: authorize,
            progress: progress,
            revision: revision
          }

          prior = if previous["consent"] == consent, do: previous
          manifest = reconcile(context, prior, files)
          authorize.()
          Publication.publish(c, manifest.stage, revision, manifest.data)
          Publication.prune(c, previous)
          File.rm_rf(Path.join(Publication.root(c), "resume"))
          :published
        end
      end
    end
  catch
    {:analysis, reason} -> {:error, reason}
  end

  # Only snapshot timeouts are safe to repeat on the maintenance poll.
  defp snapshot_result({:error, :timeout}), do: {:error, :snapshot}
  defp snapshot_result(result), do: result

  defp reconcile(ctx, previous, files) do
    old = Publication.manifest(previous)
    owned = Map.new(old["targets"], fn {slug, target} -> {slug, target["files"]} end)
    known = Enum.reduce(Map.values(owned), %{}, &Map.merge/2)

    # Only inspect changed blobs for generated/binary content. Unchanged files
    # retain their assignment, even if another part of the tree is reorganized.
    excluded =
      for {path, oid} <- files,
          known[path] != oid,
          old["excluded"][path] == oid or is_nil(Snapshot.excerpt(ctx.dir, path, oid)),
          into: %{},
          do: {path, oid}

    files = Map.drop(files, Map.keys(excluded))
    if is_nil(previous) and map_size(files) == 0, do: fail(:no_sources)

    kept =
      for {slug, paths} <- owned,
          subset = Map.take(files, Map.keys(paths)),
          map_size(subset) > 0,
          into: %{},
          do: {slug, %{"files" => subset, "name" => old["targets"][slug]["name"]}}

    targets =
      files
      |> Map.drop(Map.keys(known))
      |> Map.keys()
      |> Enum.sort()
      |> Enum.chunk_every(60)
      |> Enum.reduce(kept, fn paths, targets -> assign_paths(ctx, targets, paths, files) end)

    changed =
      (Map.keys(owned) ++ Map.keys(targets))
      |> Enum.filter(&(owned[&1] != targets[&1]["files"]))
      |> MapSet.new()

    affected = affected(old["targets"], changed)
    Publication.prune(ctx.checkout, previous)
    stage = {_, dest} = Publication.stage(ctx.checkout)
    active = Enum.sort(targets)
    total = length(active)

    result =
      for {{slug, target}, i} <- Enum.with_index(active, 1), into: %{} do
        ctx.progress.({:analyzing, i, total})
        path = Publication.file(slug)

        data =
          if MapSet.member?(affected, slug) do
            deps = old["targets"][slug]["dependencies"] || []

            changed_deps =
              for dep <- deps, MapSet.member?(affected, dep), into: %{} do
                {dep, dependency_changes(ctx, owned[dep], targets[dep])}
              end

            analyze(ctx, slug, targets, Path.join(dest, path), changed_deps)
          else
            File.cp!(Path.join(previous["dir"], path), Path.join(dest, path))
            old["targets"][slug]
          end

        {slug, Map.merge(target, data)}
      end

    %{stage: stage, data: %{"targets" => result, "excluded" => excluded}}
  end

  defp affected(old, changed) do
    more =
      for {slug, target} <- old,
          Enum.any?(target["dependencies"], &MapSet.member?(changed, &1)),
          into: changed,
          do: slug

    if more == changed, do: changed, else: affected(old, more)
  end

  defp catalog(targets) do
    Map.new(targets, fn {slug, t} ->
      {slug, %{name: t["name"], examples: Map.keys(t["files"]) |> Enum.sort() |> Enum.take(3)}}
    end)
  end

  defp assign_paths(ctx, targets, paths, files) do
    input = %{catalog: catalog(targets), files: Enum.with_index(paths, &%{id: &2, path: &1})}

    groups =
      request(
        ctx,
        @map,
        input,
        [reasoning: "none", max_tokens: 8_192, timeout_ms: 90_000],
        fn response ->
          with %{"targets" => groups} when is_list(groups) <- response,
               true <- Enum.all?(groups, &valid_group?/1),
               true <- Enum.uniq_by(groups, & &1["slug"]) == groups,
               true <-
                 Enum.sort(Enum.flat_map(groups, & &1["files"])) ===
                   Enum.to_list(0..(length(paths) - 1)) do
            groups
          else
            _ -> fail(:invalid_map)
          end
        end
      )

    Enum.reduce(groups, targets, fn group, acc ->
      slug = group["slug"]
      assigned = Map.take(files, Enum.map(group["files"], &Enum.at(paths, &1)))

      Map.update(acc, slug, %{"name" => group["name"], "files" => assigned}, fn target ->
        Map.update!(target, "files", &Map.merge(&1, assigned))
      end)
    end)
  end

  defp valid_group?(%{"slug" => slug, "name" => name, "files" => [_ | _] = ids})
       when is_binary(slug) and is_binary(name) and is_list(ids) do
    slug != "index" and FactoryHarnessUi.WorkspaceFiles.Paths.allowed?(slug <> ".md") == :ok and
      byte_size(slug) <= 64 and Regex.match?(~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, slug) and
      byte_size(name) <= 100 and String.trim(name) != "" and
      not String.contains?(name, ["\n", "\r"])
  end

  defp valid_group?(_), do: false

  # Give consumers evidence of upstream interface changes. Restrict citations
  # to their own component, and keep the supplemental material bounded.
  defp dependency_changes(_, _, nil), do: :removed

  defp dependency_changes(ctx, old, target) do
    current = target["files"]
    changed = current |> Enum.reject(fn {file, oid} -> old[file] == oid end) |> Enum.sort()

    examples =
      for {file, oid} <- Enum.take(changed, 2) do
        source = Snapshot.excerpt(ctx.dir, file, oid)
        %{path: file, prefix: String.slice(source["text"], 0, 800)}
      end

    # A path can disappear because it is now ignored. Keep its name out of prompts.
    removed_count = Enum.count(old, fn {path, _} -> not Map.has_key?(current, path) end)
    %{removed_count: removed_count, changes: examples}
  end

  defp analyze(ctx, slug, targets, path, changes) do
    target = targets[slug]

    parts =
      target["files"]
      |> Enum.sort()
      |> Stream.map(fn {file, oid} -> Snapshot.excerpt(ctx.dir, file, oid) end)
      |> Stream.chunk_while({[], 0}, &pack/2, fn {items, _} ->
        {:cont, Enum.reverse(items), nil}
      end)
      |> Enum.map(fn excerpts ->
        limits = Map.new(excerpts, &{&1["path"], length(String.split(&1["text"], "\n"))})

        input = %{
          component: slug,
          catalog: catalog(targets),
          files: excerpts,
          dependency_changes: changes
        }

        request(
          ctx,
          @component,
          input,
          [max_tokens: 16_384, timeout_ms: 120_000],
          fn
            %{"guide" => text, "dependencies" => deps}
            when is_binary(text) and byte_size(text) <= 16_384 and is_list(deps) ->
              if Citations.extract(text, limits) == [], do: fail(:invalid_guide)

              if not Enum.all?(
                   deps,
                   &(is_binary(&1) and &1 != slug and Map.has_key?(targets, &1))
                 ),
                 do: fail(:invalid_guide)

              %{
                guide: text,
                limits: limits,
                deps: deps,
                trimmed: Enum.count(excerpts, & &1["trimmed"])
              }

            _ ->
              fail(:invalid_guide)
          end
        )
      end)

    content = ["# ", target["name"], "\n\n", Enum.map_join(parts, "\n\n", & &1.guide), "\n"]
    if IO.iodata_length(content) > 1_048_576, do: fail(:too_large)
    File.write!(path, content)

    %{
      "limits" => Enum.reduce(parts, %{}, &Map.merge(&1.limits, &2)),
      "dependencies" => Enum.flat_map(parts, & &1.deps) |> Enum.uniq(),
      "trimmed" => Enum.sum(Enum.map(parts, & &1.trimmed))
    }
  end

  defp pack(file, {items, size}) do
    bytes = byte_size(file["text"])

    if size + bytes > 48_000 or length(items) >= 32 do
      {:cont, Enum.reverse(items), {[file], bytes}}
    else
      {:cont, {[file | items], size + bytes}}
    end
  end

  # Resume interrupted generations at validated response boundaries without
  # persisting source prompts or reusing work across revisions or approvals.
  defp request(ctx, instructions, input, opts, validate) do
    ws = ctx.authorize.()
    prompt = Jason.encode!(input)
    if byte_size(prompt) > 180_000, do: fail(:too_large)
    key = Store.digest({ctx.revision, instructions, prompt})
    dir = Path.join(Publication.root(ctx.checkout), "resume")
    path = Path.join(dir, key)

    case File.read(path) do
      {:ok, raw} ->
        validate.(Jason.decode!(raw))

      _ ->
        case complete_with_fallback(ctx, ws, instructions, prompt, opts) do
          {:ok, %{content: raw}} when byte_size(raw) <= 65_536 ->
            raw =
              raw
              |> String.trim()
              |> String.replace_prefix("```json", "")
              |> String.replace_prefix("```", "")
              |> String.replace_suffix("```", "")
              |> String.trim()

            with {:ok, json} <- Jason.decode(raw) do
              result = validate.(json)
              File.mkdir_p!(dir)
              File.write!(path <> ".tmp", raw)
              File.rename!(path <> ".tmp", path)
              result
            else
              _ -> fail(:invalid_response)
            end

          {:ok, _oversized} ->
            fail(:invalid_response)

          {:error, {:missing_api_key, _}} ->
            fail(:missing_api_key)

          {:error, {:http_error, status, _}} when status in [401, 403] ->
            fail(:missing_api_key)

          {:error, reason} when reason in [:invalid_response, :empty_response] ->
            Logger.warning("Architecture analysis utility response rejected: #{inspect(reason)}")
            fail(:invalid_response)

          {:error, {:request_failed, detail}} ->
            Logger.warning("Architecture analysis utility request failed")

            if is_binary(detail) and String.contains?(String.downcase(detail), "timeout") do
              fail(:timeout)
            else
              fail(:provider_unavailable)
            end

          {:error, {:http_error, status, _}} when is_integer(status) ->
            Logger.warning("Architecture analysis utility returned HTTP #{status}")
            fail(:provider_unavailable)

          {:error, _} ->
            Logger.warning("Architecture analysis utility call failed")
            fail(:provider_unavailable)
        end
    end
  end

  # Reasoning models can exhaust max_tokens on hidden reasoning and return
  # finish_reason: "length" (mapped to :invalid_response) or empty content.
  # Retry once without reasoning only when reasoning was actually enabled and
  # the model supports "none", re-checking authorization before the retry.
  defp complete_with_fallback(ctx, ws, instructions, prompt, opts) do
    case UtilityModel.complete(ws, instructions, prompt, opts) do
      {:error, reason} when reason in [:invalid_response, :empty_response] ->
        if reasoning_fallback_available?(ws, opts) do
          ws = ctx.authorize.()

          retry_opts =
            opts
            |> Keyword.put(:reasoning, "none")
            |> Keyword.update(:max_tokens, 16_384, &max(&1, 16_384))

          UtilityModel.complete(ws, instructions, prompt, retry_opts)
        else
          {:error, reason}
        end

      other ->
        other
    end
  end

  defp reasoning_fallback_available?(ws, opts) do
    requested =
      if Keyword.has_key?(opts, :reasoning),
        do: Keyword.get(opts, :reasoning),
        else: Workspaces.effective_utility_reasoning(ws)

    model = Workspaces.effective_utility_model(ws)

    case Reasoning.support(:utility, model) do
      {:selectable, levels} ->
        is_binary(requested) and requested not in ["", "none"] and "none" in levels

      _ ->
        false
    end
  end

  defp fail(reason), do: throw({:analysis, reason})
end
