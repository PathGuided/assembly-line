defmodule FactoryHarnessUi.LocalSearch.Runtime do
  @moduledoc "Installs the pinned Bun executable and search dependencies from a release or checkout."
  alias FactoryHarnessUi.{LocalSearch.Server, RuntimeConfig}

  @version "1.3.14"
  # SHA-512 of the platform archives in the @oven npm distribution.
  @digests %{
    "darwin-aarch64" =>
      "Omj20SuiHBOUjUBIyqtkNjSUIjOtEOJwmbix/ZyFH4BaQ6OZTaaRWIR4TjHVz0yadHgli6lLTiAh1uarnvD49A==",
    "linux-aarch64" =>
      "X5SsPZHs+iYO8R/efIcRtc7gT2Q2DgPfliCxEkx4cXBumwkw0c/EsHMNwH3EgGpCDaZ7IYVPhpCG/xBOQHEwZw==",
    "linux-x64" =>
      "7OVTAKvwfPmSbIV1HpdOoVVx5VRc427GuPPne93N6vk4eQBPId9nXmZDh9/zGaKPdbVjVtQSZafWQoUjx38Utw=="
  }

  def root, do: Path.join(Application.fetch_env!(:factory_harness_ui, :state_dir), "local-search")
  def data, do: Path.join(root(), "data")
  defp source, do: Application.app_dir(:factory_harness_ui, "priv/local_search/engine")
  def bun, do: Path.join(directory(), "bun")
  def cli, do: Path.join(directory(), "client/cli.mjs")
  def directory, do: :persistent_term.get(__MODULE__)

  def platform(arch \\ to_string(:erlang.system_info(:system_architecture))) do
    cond do
      String.starts_with?(arch, "aarch64-apple-darwin") ->
        "darwin-aarch64"

      String.starts_with?(arch, "aarch64-") and String.contains?(arch, "linux-gnu") ->
        "linux-aarch64"

      String.starts_with?(arch, "x86_64-") and String.contains?(arch, "linux-gnu") ->
        "linux-x64"

      true ->
        nil
    end
  end

  @required ~w(bun.lock package.json src/main.ts contracts/v1/validate.mjs contracts/v1/contract.json contracts/v1/schema.json client/cli.mjs client/index.mjs)
  @bundled ~w(bun.lock package.json src contracts client)
  @smoke """
  if (Bun.version !== "#{@version}") throw Error("Unexpected Bun version")
  await import('@lancedb/lancedb')
  const { startSearchService } = await import('./src/main.ts')
  const { reconcile } = await import('./client/index.mjs')
  const { search } = await import('./client/cli.mjs')
  const { chunksFor } = await import('./client/chunk.mjs')
  const { schemaSelfCheck } = await import('./contracts/v1/validate.mjs')
  if (![startSearchService, reconcile, search].every(fn => typeof fn === 'function')
      || !schemaSelfCheck().ok || !(await chunksFor('probe.ts', 'const probe = 1')).length) {
    throw Error("Incomplete search runtime")
  }
  """

  def install(repair \\ false), do: install_from(source(), platform(), repair, &fetch_bun!/2)

  @doc false
  def install_from(source, target, repair, fetch) when is_map_key(@digests, target) do
    files = files!(source, @bundled)
    [] = @required -- files
    digest = digest!(source, files)
    parent = RuntimeConfig.ensure_state_dir!(Path.join(root(), "runtime"))
    dir = Path.join(parent, "#{target}-#{@version}-#{digest}")

    :global.trans(
      {{__MODULE__, dir}, self()},
      fn ->
        recover!(dir, digest)

        if repair or not valid?(dir, digest) do
          prepare!(dir, source, files, digest, target, fetch)
        end

        :persistent_term.put(__MODULE__, dir)
        :ok
      end,
      [node()]
    )
  rescue
    e -> {:error, {:install_failed, e.__struct__}}
  end

  def install_from(_, _, _, _), do: {:error, :unsupported}

  # Only a fully checked stage replaces the active directory. The backup has
  # a predictable name so startup can recover a crash between the two renames.
  defp recover!(dir, digest) do
    backup = dir <> ".previous"

    if File.dir?(backup) do
      cond do
        not File.exists?(dir) ->
          File.rename!(backup, dir)

        valid?(dir, digest) ->
          File.rm_rf!(backup)

        valid?(backup, digest) ->
          File.rm_rf!(dir)
          File.rename!(backup, dir)

        true ->
          :ok
      end
    end

    File.rm_rf!(dir <> ".installing")
  end

  defp prepare!(dir, source, files, digest, target, fetch) do
    stage = RuntimeConfig.ensure_state_dir!(dir <> ".installing")

    try do
      for file <- files do
        out = Path.join(stage, file)
        File.mkdir_p!(Path.dirname(out))
        File.cp!(Path.join(source, file), out)
      end

      fetch.(stage, target)
      run!(stage, ["install", "--frozen-lockfile", "--ignore-scripts", "--no-progress"])
      true = digest == digest!(stage, files!(stage, @bundled))
      true = File.regular?(Path.join(stage, "node_modules/@lancedb/lancedb/package.json"))
      run!(stage, ["--no-install", "--no-env-file", "-e", @smoke])
      File.write!(Path.join(stage, ".complete"), dependencies!(stage))
      activate!(dir, stage)
    after
      File.rm_rf(stage)
    end
  end

  defp activate!(dir, stage) do
    backup = dir <> ".previous"
    File.rm_rf!(backup)
    if File.exists?(dir), do: File.rename!(dir, backup)

    case File.rename(stage, dir) do
      :ok ->
        File.rm_rf(backup)

      {:error, _} ->
        if File.exists?(backup), do: File.rename!(backup, dir)
        raise "Could not activate local search"
    end
  end

  defp valid?(dir, digest) do
    with {:ok, %{type: :directory}} <- File.lstat(dir),
         {:ok, expected} <- File.read(Path.join(dir, ".complete")) do
      digest == digest!(dir, files!(dir, @bundled)) and expected == dependencies!(dir)
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  # Check actual bytes on offline restart, including the platform's native
  # modules. A completion marker alone cannot detect an interrupted copy.
  defp dependencies!(dir) do
    %{type: :regular, mode: mode} = File.lstat!(Path.join(dir, "bun"))
    true = Bitwise.band(mode, 0o100) != 0
    digest!(dir, files!(dir, ~w(bun node_modules)))
  end

  defp files!(dir, paths) do
    Enum.flat_map(paths, fn path ->
      file = Path.join(dir, path)

      case File.lstat!(file).type do
        :regular ->
          [path]

        :directory ->
          entries = File.ls!(file) |> Enum.sort() |> Enum.map(&Path.join(path, &1))
          files!(dir, entries)

        # Bun creates convenience links in .bin. The engine never calls them.
        :symlink ->
          if Path.basename(Path.dirname(path)) == ".bin", do: [], else: raise("Unexpected link")

        _ ->
          raise "Unexpected runtime file"
      end
    end)
  end

  defp digest!(dir, files) do
    entries =
      Enum.map(files, fn file ->
        path = Path.join(dir, file)
        [file, 0, file_digest!(path)]
      end)

    :crypto.hash(:sha256, entries) |> Base.encode16(case: :lower)
  end

  defp file_digest!(path) do
    if File.stat!(path).size <= 1_048_576 do
      :crypto.hash(:sha256, File.read!(path))
    else
      path
      |> File.stream!(1_048_576)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
    end
  end

  defp fetch_bun!(dir, target) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)
    url = ~c"https://registry.npmjs.org/@oven/bun-#{target}/-/bun-#{target}-#{@version}.tgz"

    tls = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    {:ok, {{_, 200, _}, _, bytes}} =
      :httpc.request(:get, {url, []}, [timeout: 120_000, autoredirect: false, ssl: tls],
        body_format: :binary
      )

    true = :crypto.hash(:sha512, bytes) == Base.decode64!(Map.fetch!(@digests, target))

    {:ok, [{_, binary}]} =
      :erl_tar.extract({:binary, bytes}, [:compressed, :memory, files: [~c"package/bin/bun"]])

    file = Path.join(dir, "bun")
    File.write!(file, binary)
    File.chmod!(file, 0o700)
  end

  defp run!(dir, args) do
    env =
      Server.port_env(%{"HOME" => dir, "BUN_INSTALL_CACHE_DIR" => Path.join(dir, ".cache")})
      |> Enum.map(fn {k, v} -> {to_string(k), if(v, do: to_string(v))} end)

    {_, 0} = System.cmd(Path.join(dir, "bun"), args, cd: dir, stderr_to_stdout: true, env: env)
    File.rm_rf(Path.join(dir, ".cache"))
  end
end
