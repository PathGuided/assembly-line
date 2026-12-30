defmodule FactoryHarnessUiWeb.InternalEmbeddingController do
  use FactoryHarnessUiWeb, :controller

  alias FactoryHarnessUi.LocalSearch.Server
  alias FactoryHarnessUi.Search.Embedder

  def create(conn, params) do
    # Check ETS before calling the GenServer. Model loading can occupy it for
    # seconds, while the caller can immediately fall back to lexical search.
    cond do
      not Server.authorized?(conn, :embedding) ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})

      Embedder.model_state() != :ready ->
        unavailable(conn)

      true ->
        case embed(params) do
          {:ok, vectors} ->
            json(conn, %{
              model: Embedder.model_name(),
              dimensions: Embedder.embedding_dimensions(),
              embeddings: vectors
            })

          {:error, :invalid_inputs} ->
            conn |> put_status(400) |> json(%{error: "invalid_inputs"})

          {:error, :not_ready} ->
            unavailable(conn)

          {:error, _} ->
            conn |> put_status(503) |> json(%{error: "embedding_unavailable"})
        end
    end
  end

  defp embed(%{"kind" => "query", "inputs" => [text]})
       when is_binary(text) and byte_size(text) in 1..8192 do
    with {:ok, vector} <- Embedder.embed_query(text), do: {:ok, [vector]}
  end

  defp embed(%{"kind" => "document", "inputs" => texts}), do: Embedder.embed_documents(texts)
  defp embed(_), do: {:error, :invalid_inputs}

  defp unavailable(conn) do
    conn |> put_status(503) |> json(%{error: "model_not_ready", state: Embedder.model_state()})
  end
end
