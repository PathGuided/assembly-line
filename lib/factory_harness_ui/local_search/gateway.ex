defmodule FactoryHarnessUi.LocalSearch.Gateway do
  @moduledoc "Resolves public v1 selectors and signs approved private operations."
  alias FactoryHarnessUi.LocalSearch.{Identity, Server, Settings}
  alias FactoryHarnessUi.Workspaces

  @routes %{
    {"GET", "manifest"} => "manifest",
    {"GET", "status"} => "read",
    {"POST", "search"} => "read",
    {"POST", "chunks:upsert"} => "base_write",
    {"POST", "chunks:delete"} => "base_write",
    {"POST", "checkpoint"} => "base_write"
  }

  def search(ws, id, selectors, query) do
    body = %{
      "selectors" => selectors,
      "contract_version" => 1,
      "query" => query,
      "mode" => "hybrid",
      "degraded_ok" => true,
      "limit" => 20
    }

    with :ready <- Server.status(),
         true <- Settings.enabled?(ws),
         ^id <- Identity.workspace_id(ws),
         {:ok, "read", params} <-
           resolve("POST", ["search"], body, Map.keys(Identity.repositories(ws))),
         {:ok, code, _, data} <- request("POST", id, ["search"], "read", params, 3000),
         {:ok, result} <- Jason.decode(data) do
      case {code, result} do
        {200, %{"workspace_id" => ^id, "hits" => _, "corpus_freshness" => _}} ->
          {:ok, result}

        {_, %{"error" => %{"reason" => reason}}}
        when reason in ["corpus_not_ready", "not_found"] ->
          :pending

        _ ->
          :unavailable
      end
    else
      _ -> :unavailable
    end
  end

  def proxy(conn, id, path) do
    writer = Server.authorized?(conn, :gateway)

    with true <- writer or Server.authorized?(conn, {:reader, id}),
         :ready <- Server.status(),
         %{} = workspace <-
           Enum.find(
             Workspaces.list_workspaces(),
             &(Identity.workspace_id(&1) == id and Settings.enabled?(&1))
           ),
         repos = Map.keys(Identity.repositories(workspace)),
         {:ok, scope, params} <- resolve(conn.method, path, conn.body_params, repos),
         :ok <- if(scope == "read" or writer, do: :ok, else: :forbidden) do
      request(conn.method, id, path, scope, params)
    else
      false -> :unauthorized
      nil -> :not_found
      reason when reason in [:forbidden, :invalid_request, :not_found] -> reason
      _ -> :service_unavailable
    end
  end

  def resolve("POST", ["search"], %{"selectors" => selectors} = body, repos)
      when is_list(selectors) and length(selectors) in 1..32 do
    selections = Enum.flat_map(selectors, &select(&1, repos))

    cond do
      :invalid in selections or Map.has_key?(body, "selections") -> :invalid_request
      :missing in selections -> :not_found
      true -> {:ok, "read", body |> Map.delete("selectors") |> Map.put("selections", selections)}
    end
  end

  def resolve(method, ["corpora", corpus, action], params, repos) do
    scope = Map.get(@routes, {method, action})

    allowed =
      corpus == "workspace_docs" or
        Enum.any?(repos, &(corpus in ["code~#{&1}~main", "architecture~#{&1}~main"]))

    if scope && allowed, do: {:ok, scope, params}, else: :not_found
  end

  def resolve(_, _, _, _), do: :invalid_request

  defp select(%{"corpus_kind" => kind} = selector, repos) do
    filters = Map.drop(selector, ["corpus_kind", "repo_id"])
    ids = if Map.has_key?(selector, "repo_id"), do: [selector["repo_id"]], else: repos

    cond do
      Map.has_key?(filters, "corpus_id") ->
        [:invalid]

      kind == "workspace_docs" and not Map.has_key?(selector, "repo_id") ->
        [Map.put(filters, "corpus_id", "workspace_docs")]

      kind not in ["code", "architecture"] or Map.has_key?(filters, "doc_kind") ->
        [:invalid]

      ids == [] or ids -- repos != [] ->
        [:missing]

      true ->
        Enum.map(ids, &Map.put(filters, "corpus_id", "#{kind}~#{&1}~main"))
    end
  end

  defp select(_, _), do: [:invalid]

  defp request(method, id, parts, scope, params, timeout \\ 38_000) do
    path = "/internal/search/v1/workspaces/" <> id <> "/" <> Enum.join(parts, "/")
    body = if method == "GET", do: "", else: Jason.encode!(params)
    url = to_charlist(Server.endpoint() <> path)

    headers = [
      {~c"x-search-auth", to_charlist(sign(Server.auth_secret(), id, scope, method, path, body))}
    ]

    {verb, req} =
      if method == "GET",
        do: {:get, {url, headers}},
        else: {:post, {url, headers, ~c"application/json", body}}

    # A persistent :httpc session queues interactive reads behind long index
    # writes. Give each loopback call a dedicated connection instead.
    case :httpc.request(
           verb,
           req,
           [version: ~c"HTTP/1.0", timeout: timeout, connect_timeout: 1000, autoredirect: false],
           body_format: :binary
         ) do
      {:ok, {{_, code, _}, headers, body}} -> {:ok, code, headers, body}
      _ -> :service_unavailable
    end
  end

  defp sign(secret, id, scope, method, path, body) do
    claims =
      Jason.encode!(%{workspace_id: id, scope: scope, exp: System.os_time(:second) + 60})
      |> Base.url_encode64(padding: false)

    digest = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)
    input = Enum.join(["v1", claims, method, path, digest], "\n")
    mac = :crypto.mac(:hmac, :sha256, secret, input) |> Base.url_encode64(padding: false)
    "v1.#{claims}.#{mac}"
  end
end
