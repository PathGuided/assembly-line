defmodule FactoryHarnessUi.Qa do
  @moduledoc """
  Unified QA domain facade for PAL (`Qa.Site`, `Qa.Suite`, `Qa.Run`,
  `Qa.ScenarioResult`, pure `Qa.Triage`, and encrypted `Qa.AuthProfile`).

  All mutating operations reload the workspace from SQLite and verify
  `DocBridge.writable?/1` plus cross-workspace ownership before writing.
  """

  import Ecto.Query

  alias FactoryHarnessUi.Repo

  alias FactoryHarnessUi.Qa.{
    AuthProfile,
    Handoffs,
    Run,
    Runner,
    ScenarioResult,
    Site,
    Suite,
    Triage,
    Write
  }

  alias FactoryHarnessUi.Workspaces.Workspace

  # --- Pure Triage & Auth Delegations -------------------------------------

  defdelegate png_dimensions(binary), to: Triage
  defdelegate grade_pillars(pillars, opts \\ []), to: Triage
  defdelegate summarize_run(results), to: Triage
  defdelegate verified_pins(detail, preview), to: Triage
  defdelegate order_suites(entries), to: Triage
  defdelegate focal_selection(entries), to: Triage
  defdelegate scenario_selection(rows, selection), to: Triage
  defdelegate open_p1_count(runs), to: Triage
  defdelegate group_failures(results), to: Triage
  defdelegate failure_group_key(row), to: Triage

  defdelegate auth_profile_exists?(site, opts \\ []), to: AuthProfile, as: :exists?

  defdelegate put_auth_profile(workspace, site, storage_state, opts \\ []),
    to: AuthProfile,
    as: :put_storage_state

  defdelegate load_auth_profile(ws_or_id, site, opts \\ []),
    to: AuthProfile,
    as: :load_storage_state

  defdelegate delete_auth_profile(workspace, site, opts \\ []),
    to: AuthProfile,
    as: :delete_storage_state

  defdelegate with_ephemeral_auth_profile(ws_or_id, site, opts \\ [], fun),
    to: AuthProfile,
    as: :with_ephemeral_storage_state

  defdelegate check_site_sign_in(workspace, site, opts \\ []), to: AuthProfile, as: :check_sign_in

  defdelegate start_run(workspace, suite, opts \\ []), to: Runner
  defdelegate run_sync(workspace, suite, opts \\ []), to: Runner
  defdelegate cancel_run(run_or_id), to: Runner
  defdelegate run_active?(run_id), to: Runner, as: :active?
  defdelegate reconcile_orphan_runs(), to: Runner, as: :reconcile_orphans

  defdelegate spawn_fix_for_result(workspace, run, result, opts \\ []), to: Handoffs
  defdelegate spawn_fix_for_group(workspace, run, group_key, opts \\ []), to: Handoffs

  # --- Sites --------------------------------------------------------------

  @spec list_sites(Workspace.t() | pos_integer()) :: [Site.t()]
  def list_sites(ws_or_id) do
    ws_id = workspace_id(ws_or_id)

    from(s in Site, where: s.workspace_id == ^ws_id, order_by: [asc: s.slug])
    |> Repo.all()
  end

  @spec get_site(Workspace.t() | pos_integer(), pos_integer()) :: Site.t() | nil
  def get_site(ws_or_id, site_id) when is_integer(site_id) and site_id > 0 do
    ws_id = workspace_id(ws_or_id)
    Repo.get_by(Site, id: site_id, workspace_id: ws_id)
  end

  def get_site(_, _), do: nil

  @spec get_site_by_slug(Workspace.t() | pos_integer(), String.t()) :: Site.t() | nil
  def get_site_by_slug(ws_or_id, slug) when is_binary(slug) do
    ws_id = workspace_id(ws_or_id)
    Repo.get_by(Site, slug: String.downcase(String.trim(slug)), workspace_id: ws_id)
  end

  def get_site_by_slug(_, _), do: nil

  @spec create_site(Workspace.t(), map()) :: {:ok, Site.t()} | {:error, term()}
  def create_site(%Workspace{} = ws, attrs) when is_map(attrs) do
    Write.transact(ws.id, fn ->
      %Site{}
      |> Site.changeset(put_workspace_id(attrs, ws.id))
      |> Repo.insert()
    end)
  end

  @spec update_site(Workspace.t(), Site.t(), map()) :: {:ok, Site.t()} | {:error, term()}
  def update_site(%Workspace{} = ws, %Site{} = site, attrs) when is_map(attrs) do
    Write.transact(ws.id, fn ->
      with {:ok, current} <- Write.current(ws.id, site) do
        current
        |> Site.changeset(Map.drop(attrs, [:workspace_id, "workspace_id"]))
        |> Repo.update()
      end
    end)
  end

  @spec delete_site(Workspace.t(), Site.t(), keyword()) :: {:ok, Site.t()} | {:error, term()}
  def delete_site(%Workspace{} = ws, %Site{} = site, opts \\ []) do
    Write.transact(ws.id, fn ->
      with {:ok, current} <- Write.current(ws.id, site),
           {:ok, deleted} <- Repo.delete(current),
           :ok <- AuthProfile.remove_file_only(deleted.id, opts) do
        {:ok, deleted}
      end
    end)
  end

  # --- Suites -------------------------------------------------------------

  @spec list_suites(Workspace.t() | pos_integer()) :: [Suite.t()]
  def list_suites(ws_or_id) do
    ws_id = workspace_id(ws_or_id)

    from(s in Suite,
      where: s.workspace_id == ^ws_id,
      preload: [:site],
      order_by: [asc: s.slug]
    )
    |> Repo.all()
  end

  @spec list_verification_suites(Workspace.t() | pos_integer(), [String.t()]) :: [Suite.t()]
  def list_verification_suites(ws_or_id, surface_ids) when is_list(surface_ids) do
    ws_id = workspace_id(ws_or_id)
    target_set = MapSet.new(surface_ids)

    from(s in Suite,
      where: s.workspace_id == ^ws_id and s.include_in_verification == true,
      preload: [:site],
      order_by: [asc: s.slug]
    )
    |> Repo.all()
    |> Enum.filter(fn suite ->
      suite_surfaces = suite_surface_ids(suite)
      Enum.any?(suite_surfaces, &MapSet.member?(target_set, &1))
    end)
  end

  @spec get_suite(Workspace.t() | pos_integer(), pos_integer()) :: Suite.t() | nil
  def get_suite(ws_or_id, suite_id) when is_integer(suite_id) and suite_id > 0 do
    ws_id = workspace_id(ws_or_id)

    from(s in Suite, where: s.id == ^suite_id and s.workspace_id == ^ws_id, preload: [:site])
    |> Repo.one()
  end

  def get_suite(_, _), do: nil

  @spec get_suite_by_slug(Workspace.t() | pos_integer(), String.t()) :: Suite.t() | nil
  def get_suite_by_slug(ws_or_id, slug) when is_binary(slug) do
    ws_id = workspace_id(ws_or_id)

    from(s in Suite,
      where: s.slug == ^String.downcase(String.trim(slug)) and s.workspace_id == ^ws_id,
      preload: [:site]
    )
    |> Repo.one()
  end

  def get_suite_by_slug(_, _), do: nil

  @spec create_suite(Workspace.t(), map()) :: {:ok, Suite.t()} | {:error, term()}
  def create_suite(%Workspace{} = ws, attrs) when is_map(attrs) do
    Write.transact(ws.id, fn ->
      changeset = Suite.changeset(%Suite{}, put_workspace_id(attrs, ws.id))
      with :ok <- validate_site(ws.id, changeset), do: Repo.insert(changeset)
    end)
  end

  @spec update_suite(Workspace.t(), Suite.t(), map()) :: {:ok, Suite.t()} | {:error, term()}
  def update_suite(%Workspace{} = ws, %Suite{} = suite, attrs) when is_map(attrs) do
    Write.transact(ws.id, fn ->
      with {:ok, current} <- Write.current(ws.id, suite),
           changeset = Suite.changeset(current, Map.drop(attrs, [:workspace_id, "workspace_id"])),
           :ok <- validate_site(ws.id, changeset) do
        Repo.update(changeset)
      end
    end)
  end

  @spec delete_suite(Workspace.t(), Suite.t()) :: {:ok, Suite.t()} | {:error, term()}
  def delete_suite(%Workspace{} = ws, %Suite{} = suite) do
    Write.transact(ws.id, fn ->
      with {:ok, current} <- Write.current(ws.id, suite), do: Repo.delete(current)
    end)
  end

  # --- Runs & Scenario Results --------------------------------------------

  @spec list_runs(Workspace.t() | pos_integer(), keyword()) :: [Run.t()]
  def list_runs(ws_or_id, opts \\ []) do
    ws_id = workspace_id(ws_or_id)
    limit = Keyword.get(opts, :limit, 50)
    suite_id = Keyword.get(opts, :suite_id)

    base =
      from(r in Run,
        where: r.workspace_id == ^ws_id,
        preload: [:suite, :site],
        order_by: [desc: r.inserted_at, desc: r.id],
        limit: ^limit
      )

    query =
      if is_integer(suite_id),
        do: from(r in base, where: r.suite_id == ^suite_id),
        else: base

    Repo.all(query)
  end

  @spec get_run(Workspace.t() | pos_integer(), pos_integer()) :: Run.t() | nil
  def get_run(ws_or_id, run_id) when is_integer(run_id) and run_id > 0 do
    ws_id = workspace_id(ws_or_id)

    from(r in Run,
      where: r.id == ^run_id and r.workspace_id == ^ws_id,
      preload: [:suite, :site, scenario_results: ^ordered_results_query()]
    )
    |> Repo.one()
  end

  def get_run(_, _), do: nil

  @spec latest_run_for_suite(pos_integer()) :: Run.t() | nil
  def latest_run_for_suite(suite_id) when is_integer(suite_id) and suite_id > 0 do
    from(r in Run,
      where: r.suite_id == ^suite_id,
      order_by: [desc: r.inserted_at, desc: r.id],
      limit: 1
    )
    |> Repo.one()
  end

  @spec list_suite_triage_entries(Workspace.t() | pos_integer()) :: [map()]
  def list_suite_triage_entries(ws_or_id) do
    ws_id = workspace_id(ws_or_id)
    suites = list_suites(ws_id)

    suites
    |> Enum.map(fn suite ->
      %{
        id: suite.id,
        slug: suite.slug,
        title: suite.title,
        suite: suite,
        latest_run: latest_run_for_suite(suite.id)
      }
    end)
    |> Triage.order_suites()
  end

  @spec create_run(Workspace.t(), Suite.t(), map()) :: {:ok, Run.t()} | {:error, term()}
  def create_run(%Workspace{} = ws, %Suite{} = suite, attrs \\ %{}) when is_map(attrs) do
    Write.transact(ws.id, fn ->
      with {:ok, current} <- Write.current(ws.id, suite) do
        attrs =
          attrs
          |> put_workspace_id(ws.id)
          |> Map.put("suite_id", current.id)
          |> Map.put("site_id", current.site_id)

        changeset = %Run{} |> Run.changeset(attrs) |> validate_links(ws.id)

        # Bind execution to the same suite revision that supplied the recorded site.
        with {:ok, run} <- Repo.insert(changeset), do: {:ok, %{run | suite: current}}
      end
    end)
  end

  @spec update_run(Run.t(), map()) :: {:ok, Run.t()} | {:error, term()}
  def update_run(%Run{} = run, attrs) when is_map(attrs) do
    Write.transact(run.workspace_id, fn ->
      with {:ok, current} <- Write.current(run.workspace_id, run) do
        attrs =
          Map.drop(attrs, [
            :workspace_id,
            "workspace_id",
            :suite_id,
            "suite_id",
            :site_id,
            "site_id"
          ])

        current |> Run.changeset(attrs) |> validate_links(current.workspace_id) |> Repo.update()
      end
    end)
  end

  @spec record_scenario_result(Run.t(), map()) :: {:ok, ScenarioResult.t()} | {:error, term()}
  def record_scenario_result(%Run{} = run, attrs) when is_map(attrs) do
    Write.transact(run.workspace_id, fn ->
      with {:ok, current} <- Write.current(run.workspace_id, run) do
        merged =
          attrs
          |> Map.new(fn {k, v} -> {to_string(k), v} end)
          |> Map.put("qa_run_id", current.id)

        %ScenarioResult{} |> ScenarioResult.changeset(merged) |> Repo.insert()
      end
    end)
  end

  @spec recent_results_for_surface(Workspace.t() | pos_integer(), String.t(), keyword()) :: [
          ScenarioResult.t()
        ]
  def recent_results_for_surface(ws_or_id, screen_id, opts \\ []) when is_binary(screen_id) do
    ws_id = workspace_id(ws_or_id)
    limit = Keyword.get(opts, :limit, 5)

    from(res in ScenarioResult,
      join: run in Run,
      on: res.qa_run_id == run.id,
      where: run.workspace_id == ^ws_id and res.screen_id == ^screen_id,
      order_by: [desc: res.inserted_at, desc: res.id],
      limit: ^limit,
      preload: [qa_run: [:suite]]
    )
    |> Repo.all()
  end

  # --- Helpers ------------------------------------------------------------

  defp ordered_results_query do
    from(r in ScenarioResult, order_by: [asc: r.id])
  end

  defp suite_surface_ids(%Suite{surface_ids_json: top, scenarios_json: scenarios}) do
    from_scenarios =
      (scenarios || [])
      |> Enum.map(& &1["screen_id"])
      |> Enum.filter(&is_binary/1)

    Enum.uniq((top || []) ++ from_scenarios)
  end

  defp validate_site(workspace_id, changeset) do
    if get_site(workspace_id, Ecto.Changeset.get_field(changeset, :site_id)),
      do: :ok,
      else: {:error, :site_not_found}
  end

  defp validate_links(changeset, workspace_id) do
    changeset
    |> Ecto.Changeset.validate_change(:verification_id, fn field, id ->
      query =
        from v in FactoryHarnessUi.Threads.Verification,
          join: t in assoc(v, :thread),
          where: v.id == ^id and t.workspace_id == ^workspace_id

      if Repo.exists?(query), do: [], else: [{field, "not found in this workspace"}]
    end)
    |> Ecto.Changeset.validate_change(:frozen_run_id, fn field, id ->
      query =
        from r in FactoryHarnessUi.FrozenData.Run,
          where: r.id == ^id and r.workspace_id == ^workspace_id

      if Repo.exists?(query), do: [], else: [{field, "not found in this workspace"}]
    end)
  end

  defp put_workspace_id(attrs, workspace_id) do
    attrs
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.put("workspace_id", workspace_id)
  end

  defp workspace_id(%Workspace{id: id}), do: id
  defp workspace_id(id) when is_integer(id) and id > 0, do: id
end
