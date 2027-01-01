defmodule FactoryHarnessUi.Journeys.SurfacePolish do
  @moduledoc """
  Read-only verification of canonical surface polish published for a merge commit.

  Checks the canonical on-disk owner (`surfaces/<slug>/surface.json`) and derived
  index (`surfaces/index.json`) through confined `Journeys.Store` reads and
  classifies each surface as:

    * `:published` — owner names this refinement + merge commit, `polish.state == "polished"`,
      `polish.dirty_since == nil`, and the index row agrees (`"polished"`).
    * `:absent` — the surface is still in an unpolished pre-merge state, or only the
      owner moved without the index agreeing yet.
    * `:contradicted` — the surface was polished by another refinement/commit, or
      dirtied by a newer change, or has mismatched identity.
    * `{:error, :unavailable | :invalid_record}` — the root or JSON record could not
      be read cleanly.
  """

  alias FactoryHarnessUi.Journeys
  alias FactoryHarnessUi.Journeys.Store
  alias FactoryHarnessUi.Workspaces.Workspace

  @index_rel "surfaces/index.json"
  @max_index_bytes 1_048_576
  @max_owner_bytes 262_144
  @max_rows 512
  @max_surfaces 16

  @slug_re ~r/\A[a-z0-9][a-z0-9-]{0,63}\z/
  @screen_re ~r/\ASCRN-[0-9]{3,}\z/
  @refinement_re ~r/\A[a-zA-Z0-9._-]{4,64}\z/
  @sha_re ~r/\A[0-9a-f]{40}\z/
  @digest_re ~r/\A[0-9a-f]{64}\z/

  @unpolished_states [nil, "planned", "needs_polish", "in_refinement", "not_needed"]

  @type reason :: :stale | :absent | :unavailable | :invalid_record

  @doc """
  Compares current canonical owner bytes on disk with expected SHA-256 digests.

  Each entry in `surfaces` is `%{surface_id: "SCRN-###", expected_digest: sha256}`.
  Returns `:ok` if every owner matches, `{:error, :stale}` if any owner moved,
  `{:error, :absent}` if a surface is missing from the index, or
  `{:error, :invalid_record | :unavailable}`.
  """
  @spec expectations(Workspace.t() | pos_integer(), [map()]) :: :ok | {:error, reason()}
  def expectations(ws_or_id, surfaces) when is_list(surfaces) do
    with {:ok, root} <- Journeys.root_dir(ws_or_id),
         {:ok, rows} <- read_index(root),
         {:ok, checks} <- expectation_checks(rows, surfaces) do
      Enum.reduce_while(checks, :ok, fn {slug, expected}, :ok ->
        case read_owner(root, slug) do
          {:ok, owner} ->
            if sha256(owner.bytes) == expected,
              do: {:cont, :ok},
              else: {:halt, {:error, :stale}}

          {:error, :absent} ->
            {:halt, {:error, :stale}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)
    else
      {:error, reason} when reason in [:stale, :absent, :unavailable, :invalid_record] ->
        {:error, reason}

      _ ->
        {:error, :unavailable}
    end
  end

  def expectations(_, _), do: {:error, :invalid_record}

  @doc """
  Verifies that `merge_sha` published canonical polish for `refinement_id` across
  every `SCRN-###` in `surface_ids`.

  Returns `{:ok, paths}` listing the verified index and owner relative paths when
  every surface classifies as `:published`.
  """
  @spec verify(Workspace.t() | pos_integer(), term(), [String.t()], term()) ::
          {:ok, [String.t()]} | {:error, reason()}
  def verify(ws_or_id, refinement_id, surface_ids, merge_sha) when is_list(surface_ids) do
    with {:ok, refinement} <- validate_refinement_id(refinement_id),
         {:ok, merge} <- validate_commit_sha(merge_sha),
         {:ok, root} <- Journeys.root_dir(ws_or_id),
         {:ok, rows} <- read_index(root),
         {:ok, located} <- locate(rows, surface_ids),
         {:ok, verdicts} <- owner_verdicts(root, located, refinement, merge) do
      combine(verdicts, located)
    else
      {:error, reason} when reason in [:stale, :absent, :unavailable, :invalid_record] ->
        {:error, reason}

      _ ->
        {:error, :unavailable}
    end
  end

  def verify(_, _, _, _), do: {:error, :invalid_record}

  @doc """
  Reads bounded canonical surface index rows from `surfaces/index.json`.
  """
  @spec index_rows(Workspace.t() | pos_integer()) ::
          {:ok, [%{screen_id: String.t(), slug: String.t() | nil, index_state: String.t() | nil}]}
          | {:error, :absent | :unavailable | :invalid_record}
  def index_rows(ws_or_id) do
    case Journeys.root_dir(ws_or_id) do
      {:ok, root} -> index_rows_at(root)
      _ -> {:error, :unavailable}
    end
  end

  # --- Index & Owner Reads ------------------------------------------------

  defp index_rows_at(root) do
    case read_confined_bytes(root, @index_rel, @max_index_bytes) do
      {:ok, bytes} -> decode_index(bytes)
      {:error, :not_found} -> {:error, :absent}
      {:error, reason} -> {:error, read_reason(reason)}
    end
  end

  defp read_index(root) do
    case index_rows_at(root) do
      {:ok, rows} -> {:ok, rows}
      {:error, :absent} -> {:error, :unavailable}
      {:error, reason} -> {:error, reason}
    end
  end

  defp decode_index(bytes) do
    case Jason.decode(bytes, strings: :copy) do
      {:ok, %{"surfaces" => rows}} when is_list(rows) and length(rows) <= @max_rows ->
        {:ok, Enum.flat_map(rows, &index_row/1)}

      _ ->
        {:error, :invalid_record}
    end
  end

  defp index_row(%{"screen_id" => screen} = row) when is_binary(screen) do
    slug = row["slug"] || row["id"]
    state = row["polish_state"]

    if Regex.match?(@screen_re, screen) do
      [
        %{
          screen_id: screen,
          slug: if(is_binary(slug) and Regex.match?(@slug_re, slug), do: slug),
          index_state: if(is_binary(state), do: state)
        }
      ]
    else
      []
    end
  end

  defp index_row(_), do: []

  defp locate(rows, surface_ids) do
    if surface_ids != [] and length(surface_ids) <= @max_surfaces and
         Enum.all?(surface_ids, &(is_binary(&1) and Regex.match?(@screen_re, &1))) do
      located =
        Enum.map(surface_ids, fn screen ->
          case Enum.find(rows, &(&1.screen_id == screen)) do
            %{} = row -> %{screen_id: screen, slug: row.slug, index_state: row.index_state}
            nil -> %{screen_id: screen, slug: nil, index_state: nil}
          end
        end)

      {:ok, located}
    else
      {:error, :invalid_record}
    end
  end

  defp expectation_checks(rows, surfaces) do
    if length(surfaces) in 1..@max_surfaces do
      surfaces
      |> Enum.reduce_while({:ok, []}, fn surface, {:ok, acc} ->
        with {:ok, screen} <- attr(surface, :surface_id, &validate_screen_id/1),
             {:ok, expected} <- attr(surface, :expected_digest, &validate_digest/1),
             {:ok, slug} <- fetch_slug(rows, screen) do
          {:cont, {:ok, [{slug, expected} | acc]}}
        else
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, checks} -> {:ok, Enum.reverse(checks)}
        {:error, _} = error -> error
      end
    else
      {:error, :invalid_record}
    end
  end

  defp fetch_slug(rows, screen) do
    case Enum.find(rows, &(&1.screen_id == screen)) do
      %{slug: slug} when is_binary(slug) -> {:ok, slug}
      _ -> {:error, :absent}
    end
  end

  defp owner_verdicts(root, located, refinement, merge) do
    located
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, acc} ->
      case owner_verdict(root, entry, refinement, merge) do
        {:ok, verdict} -> {:cont, {:ok, [verdict | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, verdicts} -> {:ok, Enum.reverse(verdicts)}
      {:error, _} = error -> error
    end
  end

  defp owner_verdict(_root, %{slug: nil}, _refinement, _merge), do: {:ok, :absent}

  defp owner_verdict(root, entry, refinement, merge) do
    case read_owner(root, entry.slug) do
      {:ok, owner} -> {:ok, classify(owner.document, entry, refinement, merge)}
      {:error, :absent} -> {:ok, :absent}
      {:error, reason} -> {:error, reason}
    end
  end

  defp classify(document, entry, refinement, merge) do
    polish = Map.get(document, "polish")
    doc_slug = Map.get(document, "slug") || Map.get(document, "id")

    cond do
      doc_slug != entry.slug or Map.get(document, "screen_id") != entry.screen_id ->
        :contradicted

      not is_map(polish) ->
        unresolved(entry.index_state)

      polish["last_polished_commit"] == merge and polish["state"] == "polished" and
        is_nil(polish["dirty_since"]) and polish["last_refinement_id"] == refinement ->
        if entry.index_state == "polished", do: :published, else: :absent

      is_nil(polish["last_polished_commit"]) and polish["state"] in @unpolished_states ->
        unresolved(entry.index_state)

      true ->
        :contradicted
    end
  end

  defp unresolved("polished"), do: :contradicted
  defp unresolved(_), do: :absent

  defp read_owner(root, slug) do
    case read_confined_bytes(root, owner_path(slug), @max_owner_bytes) do
      {:ok, bytes} ->
        case Jason.decode(bytes, strings: :copy) do
          {:ok, document} when is_map(document) -> {:ok, %{bytes: bytes, document: document}}
          _ -> {:error, :invalid_record}
        end

      {:error, :not_found} ->
        {:error, :absent}

      {:error, reason} ->
        {:error, read_reason(reason)}
    end
  end

  defp read_confined_bytes(root, rel, max_bytes) do
    with {:ok, path} <- Store.resolve_asset_path(root, rel),
         {:ok, %{size: size}} when size <= max_bytes <- File.stat(path),
         {:ok, bytes} when byte_size(bytes) <= max_bytes <- File.read(path) do
      {:ok, bytes}
    else
      {:ok, %{size: _}} -> {:error, :file_too_large}
      {:ok, _} -> {:error, :file_too_large}
      {:error, reason} -> {:error, reason}
    end
  end

  defp combine(verdicts, located) do
    cond do
      :contradicted in verdicts ->
        {:error, :stale}

      :absent in verdicts ->
        {:error, :absent}

      true ->
        paths = [@index_rel | Enum.map(located, &owner_path(&1.slug))]
        {:ok, Enum.sort(paths)}
    end
  end

  # --- Validation ---------------------------------------------------------

  defp attr(surface, key, validator) when is_map(surface) do
    validator.(Map.get(surface, key, Map.get(surface, Atom.to_string(key))))
  end

  defp attr(_, _, _), do: {:error, :invalid_record}

  defp validate_screen_id(v) when is_binary(v) do
    if Regex.match?(@screen_re, v), do: {:ok, v}, else: {:error, :invalid_record}
  end

  defp validate_screen_id(_), do: {:error, :invalid_record}

  defp validate_digest(v) when is_binary(v) do
    if Regex.match?(@digest_re, v), do: {:ok, v}, else: {:error, :invalid_record}
  end

  defp validate_digest(_), do: {:error, :invalid_record}

  defp validate_refinement_id(v) when is_binary(v) do
    if Regex.match?(@refinement_re, v), do: {:ok, v}, else: {:error, :invalid_record}
  end

  defp validate_refinement_id(_), do: {:error, :invalid_record}

  defp validate_commit_sha(v) when is_binary(v) do
    if Regex.match?(@sha_re, v), do: {:ok, v}, else: {:error, :invalid_record}
  end

  defp validate_commit_sha(_), do: {:error, :invalid_record}

  defp owner_path(slug), do: "surfaces/#{slug}/surface.json"

  defp read_reason(:forbidden), do: :invalid_record
  defp read_reason(:file_too_large), do: :invalid_record
  defp read_reason(_), do: :unavailable

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
