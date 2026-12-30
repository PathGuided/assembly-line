defmodule FactoryHarnessUi.Architecture do
  @moduledoc """
  Repository documents, published architecture and on-demand module guides.
  """
  alias FactoryHarnessUi.{UtilityModel, WorkspaceFiles, Workspaces}
  alias FactoryHarnessUi.Architecture.{Citations, Publication, Store}

  @skill Path.expand("../../priv/skills/architecture/SKILL.md", __DIR__)
  @external_resource @skill
  @instructions File.read!(@skill)
  @source_extensions ~w(.ex .exs .erl .ts .tsx .js .jsx .mjs .cjs .vue .svelte .rs .py .go .rb .java .kt .swift .c .h .cpp .cs .php .scala .clj .dart .lua .hs)
  @max_files 8
  @max_bytes 2_000

  def model(checkout) do
    checkout.workspace_id |> Workspaces.get_workspace() |> provider()
  end

  def list(checkout) do
    with {:ok, files} <- WorkspaceFiles.entries(checkout) do
      documents =
        for {path, _} <- files, document?(path) do
          %{id: "doc:" <> path, title: path, path: path, status: :existing}
        end

      selected_model = model(checkout)

      modules =
        for {name, sources} <- modules(files), do: entry(checkout, name, sources, selected_model)

      {:ok,
       Publication.entries(checkout) ++
         Enum.sort_by(documents, & &1.path) ++ Enum.sort_by(modules, & &1.title)}
    end
  end

  def read(checkout, %{id: id}) do
    with {:ok, files} <- WorkspaceFiles.entries(checkout) do
      allowed = Map.new(files, fn {path, _} -> {path, :unbounded} end)

      case id do
        "component:" <> slug ->
          Publication.read(checkout, slug, allowed)

        "doc:" <> path ->
          with true <- document?(path) and Map.has_key?(allowed, path),
               {:ok, %{kind: :text, content: content}} <- WorkspaceFiles.read(checkout, path) do
            {:ok, %{content: content, citations: Citations.extract(content, allowed, path)}}
          else
            _ -> {:error, :unavailable}
          end

        "module:" <> name ->
          with true <- Map.has_key?(modules(files), name),
               %{"content" => content, "limits" => limits} <- Store.load(checkout, id) do
            approved = Map.take(limits, Map.keys(allowed))
            {:ok, %{content: content, citations: Citations.extract(content, approved)}}
          else
            _ -> {:error, :missing}
          end

        _ ->
          {:error, :unavailable}
      end
    end
  end

  def refresh(checkout, %{id: "module:" <> name} = selected) do
    # Re-evaluate both the selection and provider inside the lock. Two tabs
    # requesting the same guide should share one successful generation.
    lock = {__MODULE__, checkout.id, name}

    :global.trans(
      {lock, self()},
      fn ->
        with :ok <- confirmed_branch(checkout),
             {:ok, files} <- WorkspaceFiles.entries(checkout),
             %{id: _} = ws <- Workspaces.get_workspace(checkout.workspace_id),
             sources when is_list(sources) <- modules(files)[name],
             current = entry(checkout, name, sources, provider(ws)),
             true <- selected[:consent] == current.consent do
          if current.status == :current do
            :ok
          else
            generate(checkout, ws, current, sources)
          end
        else
          _ -> {:error, :scope_changed}
        end
      end,
      [node()]
    )
  end

  def refresh(_, _), do: {:error, :unavailable}

  def search(checkout, query) do
    terms = String.downcase(query) |> String.split()

    with true <- terms != [] and File.dir?(Store.directory(checkout)),
         {:ok, files} <- WorkspaceFiles.entries(checkout) do
      for {name, sources} <- modules(files),
          id = "module:" <> name,
          %{"content" => content} = record when is_binary(content) <- [Store.load(checkout, id)],
          text = String.downcase(name <> " " <> content),
          Enum.all?(terms, &String.contains?(text, &1)) do
        %{
          id: id,
          title: name,
          status: status(checkout, record, sources),
          excerpt: String.slice(content, 0, 320)
        }
      end
      |> Enum.sort_by(& &1.title)
      |> Enum.take(20)
    else
      _ -> []
    end
  end

  def provider(ws) do
    model = Workspaces.effective_utility_model(ws)

    provider =
      case UtilityModel.provider_for(model) do
        :openrouter -> "OpenRouter"
        :subq -> "SubQ"
        :deepseek -> "DeepSeek"
        nil -> "Unavailable"
      end

    provider <> " · " <> model
  end

  defp document?(path),
    do: Regex.match?(~r/^(?:arch|architecture|readme|(?:docs|\.?specops)\/.+)\.md$/i, path)

  def source?(path), do: String.downcase(Path.extname(path)) in @source_extensions

  defp modules(files) do
    files
    |> Enum.filter(fn {path, _} -> source?(path) end)
    |> Enum.group_by(fn {path, _} ->
      case Path.split(path) do
        [_] -> "Repository root"
        [base, module, _ | _] when base in ~w(apps packages lib src) -> base <> "/" <> module
        [base | _] -> base
      end
    end)
    |> Map.new(fn {name, sources} -> {name, Enum.sort(sources)} end)
  end

  defp entry(checkout, name, sources, selected_model) do
    id = "module:" <> name
    count = length(sources)

    record = Store.load(checkout, id)
    paths = sample(sources, record && record["started"]) |> Enum.map(&elem(&1, 0))
    scope = "Up to #{@max_bytes} bytes from each listed file"

    %{
      id: id,
      title: name,
      path: nil,
      file_count: count,
      paths: paths,
      model: selected_model,
      scope: scope,
      consent:
        Store.digest(
          {checkout.id, checkout.branch, name, selected_model, Enum.sort(paths),
           Enum.map(sources, &elem(&1, 0))}
        ),
      status: status(checkout, record, sources)
    }
  end

  defp status(_, nil, _), do: :missing
  defp status(_, %{"failed" => true}, _), do: :failed

  defp status(checkout, record, sources) do
    if fingerprint(sources, record["hashes"]) == record["fingerprint"] and
         unchanged?(checkout, sources, record) do
      :current
    else
      :changed
    end
  end

  # File.Stat timestamps have second resolution. Verify same-second edits
  # against the exact bytes sampled for the guide.
  defp unchanged?(checkout, sources, record) do
    Enum.all?(sources, fn {path, stat} ->
      sample = record["hashes"][path]

      if sample && (stat.ctime >= record["started"] or sample["stat"] != metadata(stat)) do
        hash = sample["hash"]
        match?({:ok, %{hash: ^hash}}, WorkspaceFiles.read(checkout, path))
      else
        true
      end
    end)
  end

  defp metadata(stat), do: [stat.inode, stat.size, stat.mtime, stat.ctime]

  defp fingerprint(sources, hashes) do
    sources
    |> Enum.map(fn {path, stat} -> {path, hashes[path] || metadata(stat)} end)
    |> Store.digest()
  end

  defp confirmed_branch(checkout) do
    if is_binary(checkout.branch) and WorkspaceFiles.validate_branch(checkout) == :ok,
      do: :ok,
      else: {:error, :scope_changed}
  end

  defp generate(checkout, ws, guide, sources) do
    # A cancelled process leaves a retryable marker and the previous guide.
    prior = Store.load(checkout, guide.id) || %{"fingerprint" => nil}
    started = System.system_time(:second)

    with :ok <- Store.save(checkout, guide.id, Map.put(prior, "failed", true)),
         {:ok, excerpts} <- excerpts(checkout, sources, guide.paths),
         :ok <- confirmed_branch(checkout),
         {:ok, content, limits} <- complete(ws, guide.title, excerpts) do
      hashes = Map.new(excerpts, &{&1.path, %{"hash" => &1.hash, "stat" => &1.stat}})

      record = %{
        "fingerprint" => fingerprint(sources, hashes),
        "hashes" => hashes,
        "started" => started,
        "content" => content,
        "limits" => limits,
        "failed" => false
      }

      Store.save(checkout, guide.id, record)
    end
  end

  defp sample(sources, previous) do
    # Keep module entry points in view and prioritize edits on later passes.
    sources
    |> Enum.sort_by(fn {path, stat} ->
      changed = is_integer(previous) and stat.ctime > previous

      main =
        Path.basename(Path.rootname(path)) in ~w(main index mod application router server __init__)

      {not changed, not main, length(Path.split(path)), path}
    end)
    |> Enum.take(@max_files)
  end

  defp excerpts(checkout, sources, paths) do
    stats = Map.new(sources)

    excerpts =
      for path <- paths,
          stat = stats[path],
          {:ok, %{kind: :text, content: text, hash: hash}} <- [
            WorkspaceFiles.read(checkout, path)
          ],
          text = truncate(text),
          String.trim(text) != "" do
        %{path: path, hash: hash, stat: metadata(stat), text: text}
      end

    if excerpts == [], do: {:error, :no_sources}, else: {:ok, excerpts}
  end

  defp truncate(text) when byte_size(text) <= @max_bytes, do: text

  defp truncate(text) do
    case :unicode.characters_to_binary(binary_part(text, 0, @max_bytes)) do
      {:incomplete, valid, _} -> valid
      valid when is_binary(valid) -> valid
    end
  end

  defp complete(ws, name, excerpts) do
    prompt =
      Jason.encode!(%{module: name, files: Enum.map(excerpts, &Map.take(&1, [:path, :text]))})

    limits = Map.new(excerpts, &{&1.path, length(String.split(&1.text, "\n"))})

    case UtilityModel.complete(ws, @instructions, prompt) do
      {:ok, %{content: content}} when byte_size(content) <= 32_768 ->
        if Citations.extract(content, limits) == [],
          do: {:error, :invalid_guide},
          else: {:ok, content, limits}

      {:ok, _} ->
        {:error, :invalid_guide}

      {:error, {:missing_api_key, _}} ->
        {:error, :missing_api_key}

      _ ->
        {:error, :provider_unavailable}
    end
  rescue
    _ -> {:error, :provider_unavailable}
  catch
    :exit, _ -> {:error, :provider_unavailable}
  end
end
