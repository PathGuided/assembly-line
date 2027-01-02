defmodule FactoryHarnessUi.Architecture.Publication do
  @moduledoc "Publish complete, immutable sets of component guides with one atomic pointer change."
  alias FactoryHarnessUi.Architecture.{Citations, Store}
  alias FactoryHarnessUi.RuntimeConfig

  def root(c), do: Path.join(Store.directory(c), "components")

  def current(c) do
    with {:ok, bytes} <- File.read(Path.join(root(c), "current.json")),
         {:ok, %{"generation" => id} = pointer} <- Jason.decode(bytes),
         {:ok, ^id} <- Ecto.UUID.cast(id) do
      Map.put(pointer, "dir", Path.join(root(c), id))
    else
      _ -> nil
    end
  end

  def manifest(nil), do: %{"targets" => %{}, "excluded" => %{}}

  def manifest(pointer),
    do: Path.join(pointer["dir"], "targets.json") |> File.read!() |> Jason.decode!()

  def entries(c) do
    if pointer = current(c) do
      targets = manifest(pointer)["targets"] || %{}

      total_files =
        targets
        |> Map.values()
        |> Enum.reduce(0, fn t, acc -> acc + map_size(t["files"] || %{}) end)

      [
        %{
          id: "component:index",
          slug: "index",
          title: "System overview",
          file: file("index"),
          path: nil,
          status: :published,
          generation: pointer["generation"],
          component_count: map_size(targets),
          file_count: total_files,
          dependencies: []
        }
      ] ++
        for {slug, t} <- Enum.sort(targets),
            do: %{
              id: "component:" <> slug,
              slug: slug,
              title: t["name"],
              file: file(slug),
              path: nil,
              status: :published,
              generation: pointer["generation"],
              file_count: map_size(t["files"] || %{}),
              dependencies: t["dependencies"] || []
            }
    else
      []
    end
  rescue
    _ -> []
  end

  def read(c, slug, allowed) do
    with %{} = pointer <- current(c),
         targets = manifest(pointer)["targets"] || %{},
         %{} = target <- if(slug == "index", do: %{}, else: targets[slug]),
         {:ok, text} <- File.read(Path.join(pointer["dir"], file(slug))) do
      limits = Map.take(target["limits"] || %{}, Map.keys(allowed))

      links =
        for dep <- target["dependencies"] || [],
            targets[dep],
            do: %{id: "component:" <> dep, name: targets[dep]["name"]}

      components =
        if slug == "index" do
          for {comp_slug, t} <- Enum.sort(targets) do
            dep_names =
              for dep <- t["dependencies"] || [],
                  targets[dep],
                  do: targets[dep]["name"]

            %{
              id: "component:" <> comp_slug,
              slug: comp_slug,
              name: t["name"],
              file: file(comp_slug),
              file_count: map_size(t["files"] || %{}),
              dependencies: dep_names
            }
          end
        else
          []
        end

      {:ok,
       %{
         file: file(slug),
         content: text,
         citations: Citations.extract(text, limits),
         revision: pointer,
         dependencies: links,
         components: components,
         owned_files: Map.keys(target["files"] || %{}) |> Enum.sort(),
         trimmed: target["trimmed"] || 0
       }}
    else
      _ -> {:error, :unavailable}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  def file("index"), do: "index.md"
  def file(slug), do: "analysis/#{slug}.md"

  def stage(c) do
    id = Ecto.UUID.generate()
    dir = Path.join(root(c), id)
    RuntimeConfig.ensure_state_dir!(Path.join(dir, "analysis"))
    {id, dir}
  end

  def publish(c, {id, dir}, revision, manifest) do
    targets = manifest["targets"]

    index =
      for {slug, t} <- Enum.sort(targets) do
        dependencies = Enum.map_join(t["dependencies"], ", ", &targets[&1]["name"])
        paths = Map.keys(t["files"]) |> Enum.sort() |> Enum.map_join("\n", &"- `#{&1}`")

        [
          "\n## ",
          t["name"],
          "\n\n",
          paths,
          "\n\n",
          if(dependencies == "", do: "", else: "Depends on " <> dependencies <> ".\n\n"),
          "`",
          file(slug),
          "`\n"
        ]
      end

    File.write!(Path.join(dir, "targets.json"), Jason.encode!(manifest))

    overview = [
      "# System overview\n\n",
      revision["branch"],
      " · ",
      revision["commit"],
      "\n",
      index
    ]

    if IO.iodata_length(overview) > 1_048_576, do: throw({:analysis, :too_large})
    File.write!(Path.join(dir, "index.md"), overview)

    pointer =
      Map.merge(revision, %{
        "generation" => id,
        "count" => map_size(targets),
        "published" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      })

    tmp = Path.join(root(c), "next.json")
    File.write!(tmp, Jason.encode!(pointer))
    File.rename!(tmp, Path.join(root(c), "current.json"))
    :ok
  end

  # Keep the previous set for readers that pinned it just before publication.
  def prune(c, previous) do
    keep = [previous["generation"], current(c)["generation"]]

    for id <- File.ls!(root(c)), {:ok, ^id} <- [Ecto.UUID.cast(id)], id not in keep do
      File.rm_rf(Path.join(root(c), id))
    end
  end
end
