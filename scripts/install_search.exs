# Preinstall on the target operating system and architecture before going offline.
case FactoryHarnessUi.LocalSearch.Runtime.install() do
  :ok -> IO.puts("Installed local search in " <> FactoryHarnessUi.LocalSearch.Runtime.directory())
  {:error, reason} -> raise "Search installation failed (#{inspect(reason)})"
end
