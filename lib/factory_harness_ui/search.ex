defmodule FactoryHarnessUi.Search do
  @moduledoc """
  Local content search over thread titles, messages and spec Markdown files.
  """

  import Ecto.Query, warn: false
  require Logger

  alias FactoryHarnessUi.Repo
  alias FactoryHarnessUi.Search.{Chunk, Embedder, Indexer}
  alias FactoryHarnessUi.Threads.{Message, Run, Thread}

  @max_query_chars 500
  @max_excerpt_chars 240
  @chunk_limit 50
  @result_limit 20
  @rrf_k 60
  @status_table :factory_harness_ui_search_status
  @status_topic "search:status"
  @query_timeout_ms 2_000
  @marker_start <<1>>
  @marker_end <<2>>

  # --- Configuration ---

  def status_table, do: @status_table

  def config(key, default \\ nil) do
    settings = Application.get_env(:factory_harness_ui, :search, [])

    cond do
      is_list(settings) -> Keyword.get(settings, key, default)
      is_map(settings) -> Map.get(settings, key, Map.get(settings, to_string(key), default))
      true -> default
    end
  end

  def auto_index?, do: config(:auto_index, true) == true

  def window_ms do
    case config(:window_ms, 2_000) do
      value when is_integer(value) and value >= 0 -> value
      _ -> 2_000
    end
  end

  def marker_start, do: @marker_start
  def marker_end, do: @marker_end
  def max_query_chars, do: @max_query_chars
  def max_excerpt_chars, do: @max_excerpt_chars

  # --- Public API ---

  def subscribe do
    Phoenix.PubSub.subscribe(FactoryHarnessUi.PubSub, @status_topic)
  end

  def status do
    table = @status_table

    if :ets.whereis(table) == :undefined or
         Process.whereis(FactoryHarnessUi.Search.Supervisor) == nil do
      %{model: :stopped, indexing: false, pending: 0}
    else
      model = lookup_flag(table, :model, :not_downloaded)
      indexing = lookup_flag(table, :indexing, false)
      %{model: model, indexing: indexing, pending: pending_count()}
    end
  rescue
    _ -> %{model: :stopped, indexing: false, pending: 0}
  catch
    _, _ -> %{model: :stopped, indexing: false, pending: 0}
  end

  def reindex_thread(thread_id) do
    if auto_index?() do
      mark_indexing_requested()
      Indexer.request_thread(thread_id)
    else
      :ok
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def reindex_workspace(workspace_id) do
    if auto_index?() do
      mark_indexing_requested()
      Indexer.request_workspace(workspace_id)
    else
      :ok
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp mark_indexing_requested do
    table = @status_table

    if :ets.whereis(table) != :undefined do
      :ets.insert(table, {:indexing, true})
    end

    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def download_model do
    Embedder.download_model()
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def query(workspace_id, text, scope \\ "all") do
    if is_binary(text) do
      trimmed = String.trim(text)

      cond do
        trimmed == "" ->
          {:error, :empty_query}

        String.length(trimmed) > @max_query_chars ->
          {:error, :query_too_long}

        true ->
          do_query(workspace_id, trimmed, scope)
      end
    else
      {:error, :search_failed}
    end
  rescue
    _ -> {:error, :search_failed}
  catch
    _, _ -> {:error, :search_failed}
  end

  # --- Status helpers ---

  def broadcast_status do
    table = @status_table

    if :ets.whereis(table) != :undefined do
      current = status()

      previous =
        case :ets.lookup(table, :last_status) do
          [{:last_status, value}] -> value
          _ -> nil
        end

      if previous != current do
        :ets.insert(table, {:last_status, current})

        Phoenix.PubSub.broadcast(
          FactoryHarnessUi.PubSub,
          @status_topic,
          {:search_status, current}
        )
      end
    end

    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp lookup_flag(table, key, default) do
    case :ets.lookup(table, key) do
      [{^key, value}] -> value
      _ -> default
    end
  end

  defp pending_count do
    model_id = Embedder.model_id()

    Repo.one(
      from c in Chunk,
        where:
          is_nil(c.embedding) or is_nil(c.embedding_model) or
            c.embedding_model != ^model_id,
        select: count(c.id)
    )
  rescue
    _ -> 0
  catch
    _, _ -> 0
  end

  # --- Querying ---

  defp do_query(workspace_id, text, scope) do
    keyword_sources = keyword_sources(workspace_id, text, scope)

    {mode, semantic_sources} =
      cond do
        status().model == :ready ->
          case embed_with_timeout(text) do
            {:ok, vector} when is_list(vector) ->
              try do
                {:hybrid, semantic_sources(workspace_id, vector, scope)}
              rescue
                error ->
                  Logger.warning(
                    "search semantic ranking failed error=#{inspect(error.__struct__)}"
                  )

                  {:keyword, %{}}
              catch
                kind, _reason ->
                  Logger.warning("search semantic ranking failed error=#{kind}")
                  {:keyword, %{}}
              end

            {:error, reason} ->
              Logger.warning("search query embedding failed error=#{error_label(reason)}")
              {:keyword, %{}}

            _other ->
              Logger.warning("search query embedding failed error=invalid_result")
              {:keyword, %{}}
          end

        true ->
          {:keyword, %{}}
      end

    candidates = fuse(keyword_sources, semantic_sources)
    results = hydrate_and_rank(candidates, keyword_sources, semantic_sources)
    {:ok, %{mode: mode, results: results}}
  end

  defp embed_with_timeout(text) do
    parent = self()
    ref = make_ref()

    {pid, mon} =
      spawn_monitor(fn ->
        result =
          try do
            Embedder.embed_query(text)
          rescue
            error -> {:error, {:exception, error.__struct__}}
          catch
            kind, _reason -> {:error, {kind, :caught}}
          end

        send(parent, {:search_embed_result, ref, result})
      end)

    receive do
      {:search_embed_result, ^ref, result} ->
        Process.demonitor(mon, [:flush])
        normalize_embed_result(result)

      {:DOWN, ^mon, :process, ^pid, _reason} ->
        {:error, :embedder_down}
    after
      @query_timeout_ms ->
        Process.demonitor(mon, [:flush])
        Process.exit(pid, :kill)
        {:error, :timeout}
    end
  end

  defp normalize_embed_result({:ok, vector}) when is_list(vector), do: {:ok, vector}
  defp normalize_embed_result({:ok, _other}), do: {:error, :invalid_vector}
  defp normalize_embed_result({:error, reason}), do: {:error, reason}
  defp normalize_embed_result(_), do: {:error, :invalid_result}

  # --- Keyword list ---

  @doc false
  def fts_expression(text) when is_binary(text) do
    terms =
      text
      |> String.trim()
      |> String.split(~r/[\s\p{Cc}]+/u, trim: true)
      |> Enum.filter(fn term -> Regex.match?(~r/[\p{L}\p{N}]/u, term) end)

    case terms do
      [] ->
        nil

      _ ->
        last = List.last(terms)

        base =
          terms
          |> Enum.map(&quote_fts_term/1)
          |> Enum.join(" OR ")

        base <> " OR " <> quote_fts_term(last) <> "*"
    end
  end

  defp quote_fts_term(term) do
    escaped = String.replace(term, "\"", "\"\"")
    "\"" <> escaped <> "\""
  end

  defp source_filter("specs"), do: "AND c.source_type = 'file'"
  defp source_filter("threads"), do: "AND c.source_type IN ('thread', 'message')"
  defp source_filter(_), do: ""

  defp keyword_sources(workspace_id, text, scope) do
    case fts_expression(text) do
      nil ->
        %{}

      expression ->
        sql = """
        SELECT c.id AS chunk_id,
               c.thread_id AS thread_id,
               c.source_type AS source_type,
               c.source_key AS source_key,
               c.content AS content,
               highlight(search_chunks_fts, 0, char(1), char(2)) AS highlighted,
               c.source_updated_at AS source_updated_at
        FROM search_chunks_fts
        JOIN search_chunks c ON c.id = search_chunks_fts.rowid
        JOIN threads t ON t.id = c.thread_id
        WHERE search_chunks_fts MATCH ? AND t.workspace_id = ?
        #{source_filter(scope)}
        ORDER BY bm25(search_chunks_fts) ASC, c.id ASC
        LIMIT #{@chunk_limit}
        """

        result = Repo.query!(sql, [expression, workspace_id])
        rows = rows_to_maps(result)

        rows
        |> Enum.reduce(%{}, fn row, acc ->
          key = source_key_tuple(row["thread_id"], row["source_type"], row["source_key"])

          if Map.has_key?(acc, key) do
            acc
          else
            rank = map_size(acc) + 1

            Map.put(acc, key, %{
              rank: rank,
              chunk_id: row["chunk_id"],
              content: row["content"],
              highlighted: row["highlighted"],
              updated_at: row["source_updated_at"],
              source_type: row["source_type"],
              source_key: row["source_key"],
              thread_id: row["thread_id"]
            })
          end
        end)
    end
  end

  # --- Semantic list ---

  defp semantic_sources(workspace_id, query_vector, scope) do
    model_id = Embedder.model_id()

    sql = """
    SELECT c.id AS chunk_id,
           c.thread_id AS thread_id,
           c.source_type AS source_type,
           c.source_key AS source_key,
           c.content AS content,
           c.source_updated_at AS source_updated_at,
           c.embedding AS embedding
    FROM search_chunks c
    JOIN threads t ON t.id = c.thread_id
    WHERE t.workspace_id = ? AND c.embedding IS NOT NULL AND c.embedding_model = ?
    #{source_filter(scope)}
    """

    result = Repo.query!(sql, [workspace_id, model_id])
    rows = rows_to_maps(result)

    scored =
      rows
      |> Enum.map(fn row ->
        similarity = cosine_similarity(query_vector, row["embedding"])
        {similarity, row}
      end)
      |> Enum.sort_by(fn {similarity, row} -> {-similarity, row["chunk_id"]} end)
      |> Enum.take(@chunk_limit)

    scored
    |> Enum.reduce(%{}, fn {_similarity, row}, acc ->
      key = source_key_tuple(row["thread_id"], row["source_type"], row["source_key"])

      if Map.has_key?(acc, key) do
        acc
      else
        rank = map_size(acc) + 1

        Map.put(acc, key, %{
          rank: rank,
          chunk_id: row["chunk_id"],
          content: row["content"],
          updated_at: row["source_updated_at"],
          source_type: row["source_type"],
          source_key: row["source_key"],
          thread_id: row["thread_id"]
        })
      end
    end)
  end

  defp cosine_similarity(query_vector, embedding) when is_binary(embedding) do
    stored = Embedder.decode_embedding(embedding)
    query_norm = vector_norm(query_vector)
    stored_norm = vector_norm(stored)

    if query_norm > 0.0 and stored_norm > 0.0 do
      dot_product(query_vector, stored, 0.0) / (query_norm * stored_norm)
    else
      0.0
    end
  end

  defp cosine_similarity(_query_vector, _embedding), do: 0.0

  defp vector_norm(vector) when is_list(vector) do
    :math.sqrt(Enum.reduce(vector, 0.0, fn value, acc -> acc + value * value end))
  end

  defp vector_norm(_), do: 0.0

  defp dot_product([], [], acc), do: acc

  defp dot_product([a | rest_a], [b | rest_b], acc) do
    dot_product(rest_a, rest_b, acc + a * b)
  end

  defp dot_product(_a, _b, acc), do: acc

  # --- Fusion and hydration ---

  defp fuse(keyword_sources, semantic_sources) do
    keys =
      MapSet.union(
        MapSet.new(Map.keys(keyword_sources)),
        MapSet.new(Map.keys(semantic_sources))
      )

    Enum.map(keys, fn key ->
      keyword = Map.get(keyword_sources, key)
      semantic = Map.get(semantic_sources, key)

      score =
        score_rank(keyword) + score_rank(semantic)

      match =
        cond do
          keyword && semantic -> :both
          keyword -> :keyword
          true -> :semantic
        end

      %{
        key: key,
        score: score,
        match: match,
        keyword: keyword,
        semantic: semantic,
        updated_at_raw: (keyword && keyword.updated_at) || (semantic && semantic.updated_at)
      }
    end)
  end

  defp score_rank(nil), do: 0.0
  defp score_rank(%{rank: rank}), do: 1.0 / (@rrf_k + rank)

  defp hydrate_and_rank(candidates, keyword_sources, semantic_sources) do
    thread_ids =
      candidates
      |> Enum.map(fn candidate -> elem(candidate.key, 0) end)
      |> Enum.uniq()

    threads =
      if thread_ids == [] do
        %{}
      else
        Repo.all(from t in Thread, where: t.id in ^thread_ids)
        |> Map.new(fn thread -> {thread.id, thread} end)
      end

    message_ids =
      candidates
      |> Enum.filter(fn candidate -> elem(candidate.key, 1) == "message" end)
      |> Enum.map(fn candidate -> parse_int(elem(candidate.key, 2)) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    messages =
      if message_ids == [] do
        %{}
      else
        Repo.all(from m in Message, where: m.id in ^message_ids and is_nil(m.deleted_at))
        |> Map.new(fn message -> {message.id, message} end)
      end

    run_ids =
      messages
      |> Map.values()
      |> Enum.map(fn message ->
        parse_int(
          Map.get(message.metadata || %{}, "run_id") || Map.get(message.metadata || %{}, :run_id)
        )
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    runs =
      if run_ids == [] do
        %{}
      else
        Repo.all(from r in Run, where: r.id in ^run_ids)
        |> Map.new(fn run -> {{run.thread_id, run.id}, run} end)
      end

    candidates
    |> Enum.map(fn candidate ->
      build_result(candidate, threads, messages, runs, keyword_sources, semantic_sources)
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(fn {result, score} ->
      ts =
        case result.updated_at do
          %DateTime{} = dt -> DateTime.to_unix(dt, :microsecond)
          _ -> -1
        end

      {-score, -ts, -result.thread_id, Atom.to_string(result.source), result.source_key_for_sort}
    end)
    |> Enum.take(@result_limit)
    |> Enum.map(fn {result, _score} -> Map.delete(result, :source_key_for_sort) end)
  end

  defp build_result(candidate, threads, messages, runs, keyword_sources, semantic_sources) do
    {thread_id, source_type, source_key} = candidate.key

    thread = Map.get(threads, thread_id)

    if is_nil(thread) do
      nil
    else
      keyword_row = Map.get(keyword_sources, candidate.key)
      semantic_row = Map.get(semantic_sources, candidate.key)

      excerpt =
        if keyword_row do
          keyword_excerpt(keyword_row.highlighted, keyword_row.content)
        else
          semantic_excerpt(semantic_row.content)
        end

      base = %{
        source: source_type_atom(source_type),
        thread_id: thread_id,
        thread_title: thread.title,
        message_id: nil,
        message_kind: nil,
        run_id: nil,
        filename: nil,
        excerpt: excerpt,
        updated_at: nil,
        match: candidate.match
      }

      result =
        case source_type do
          "thread" ->
            %{base | updated_at: thread.updated_at}

          "message" ->
            message_id = parse_int(source_key)

            case message_id && Map.get(messages, message_id) do
              %Message{} = message ->
                if message.thread_id == thread_id do
                  run_id =
                    case parse_int(
                           Map.get(message.metadata || %{}, "run_id") ||
                             Map.get(message.metadata || %{}, :run_id)
                         ) do
                      nil ->
                        nil

                      candidate_run_id ->
                        if Map.has_key?(runs, {thread_id, candidate_run_id}),
                          do: candidate_run_id,
                          else: nil
                    end

                  %{
                    base
                    | message_id: message.id,
                      message_kind: message.kind,
                      run_id: run_id,
                      updated_at: message.inserted_at
                  }
                else
                  nil
                end

              _ ->
                nil
            end

          "file" ->
            %{
              base
              | filename: source_key,
                updated_at: parse_datetime(candidate.updated_at_raw)
            }

          _ ->
            nil
        end

      case result do
        nil ->
          nil

        result ->
          {Map.put(result, :source_key_for_sort, source_key), candidate.score}
      end
    end
  end

  defp source_type_atom("thread"), do: :thread
  defp source_type_atom("message"), do: :message
  defp source_type_atom("file"), do: :file
  defp source_type_atom(_), do: :file

  defp source_key_tuple(thread_id, source_type, source_key) do
    {thread_id, source_type, to_string(source_key || "")}
  end

  defp rows_to_maps(%{columns: columns, rows: rows}) do
    Enum.map(rows, fn row ->
      columns
      |> Enum.zip(row)
      |> Map.new()
    end)
  end

  # --- Excerpts ---

  defp keyword_excerpt(highlighted, content) do
    text =
      cond do
        is_binary(highlighted) -> highlighted
        is_binary(content) -> content
        true -> ""
      end

    {chars, flags} = collapse_with_markers(text)
    build_keyword_excerpt(chars, flags)
  end

  defp build_keyword_excerpt(chars, flags) do
    total = length(chars)

    cond do
      total == 0 ->
        ""

      total <= @max_excerpt_chars ->
        Enum.join(chars)

      true ->
        first_match = Enum.find_index(flags, fn flag -> flag end) || 0
        prefix? = first_match > 0
        prefix = if prefix?, do: "…", else: ""
        prefix_len = if prefix?, do: 1, else: 0
        remaining = total - first_match
        max_without_suffix = @max_excerpt_chars - prefix_len

        if remaining <= max_without_suffix do
          prefix <> slice_chars(chars, first_match, remaining)
        else
          content_len = max_without_suffix - 1
          prefix <> slice_chars(chars, first_match, content_len) <> "…"
        end
    end
  end

  defp semantic_excerpt(content) when is_binary(content) do
    chars = collapse_whitespace(content)

    cond do
      length(chars) <= @max_excerpt_chars ->
        Enum.join(chars)

      true ->
        slice_chars(chars, 0, @max_excerpt_chars - 1) <> "…"
    end
  end

  defp semantic_excerpt(_), do: ""

  defp slice_chars(_chars, _start, count) when count <= 0, do: ""

  defp slice_chars(chars, start, count) do
    chars
    |> Enum.slice(start, count)
    |> Enum.join()
  end

  defp collapse_with_markers(text) do
    text
    |> String.graphemes()
    |> Enum.reduce({[], [], false, false}, fn grapheme, {chars, flags, in_match, pending_space} ->
      cond do
        grapheme == @marker_start ->
          {chars, flags, true, pending_space}

        grapheme == @marker_end ->
          {chars, flags, false, pending_space}

        whitespace?(grapheme) ->
          if chars == [] do
            {chars, flags, in_match, false}
          else
            {chars, flags, in_match, true}
          end

        true ->
          {chars, flags} =
            if pending_space do
              {chars ++ [" "], flags ++ [false]}
            else
              {chars, flags}
            end

          {chars ++ [grapheme], flags ++ [in_match], in_match, false}
      end
    end)
    |> then(fn {chars, flags, _in_match, _pending} -> {chars, flags} end)
  end

  defp collapse_whitespace(text) when is_binary(text) do
    text
    |> String.graphemes()
    |> Enum.reduce({[], false}, fn grapheme, {chars, pending_space} ->
      cond do
        whitespace?(grapheme) ->
          if chars == [] do
            {chars, false}
          else
            {chars, true}
          end

        pending_space ->
          {chars ++ [" ", grapheme], false}

        true ->
          {chars ++ [grapheme], false}
      end
    end)
    |> then(fn {chars, _pending} -> chars end)
  end

  defp collapse_whitespace(_), do: []

  defp whitespace?(grapheme), do: Regex.match?(~r/^\s$/u, grapheme)

  # --- Misc helpers ---

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp parse_int(_), do: nil

  defp parse_datetime(nil), do: nil
  defp parse_datetime(%DateTime{} = dt), do: dt

  defp parse_datetime(%NaiveDateTime{} = ndt) do
    DateTime.from_naive!(ndt, "Etc/UTC")
  end

  defp parse_datetime(value) when is_binary(value) do
    normalized = String.replace(value, " ", "T")

    case DateTime.from_iso8601(normalized) do
      {:ok, dt, _offset} ->
        dt

      _ ->
        case NaiveDateTime.from_iso8601(normalized) do
          {:ok, ndt} ->
            DateTime.from_naive!(ndt, "Etc/UTC")

          _ ->
            case Ecto.Type.cast(:utc_datetime, value) do
              {:ok, dt} -> dt
              _ -> nil
            end
        end
    end
  end

  defp parse_datetime(_), do: nil

  defp error_label({:exception, mod}), do: inspect(mod)
  defp error_label({kind, detail}), do: "#{kind}:#{inspect(detail)}"
  defp error_label(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp error_label(_), do: "error"
end
