# mix test test/factory_harness_ui/architecture_test.exs:<line>
defmodule FactoryHarnessUi.ArchitectureTest do
  use FactoryHarnessUi.DataCase, async: false

  alias FactoryHarnessUi.{Architecture, Credentials, Threads, WorkspaceFiles, Workspaces}

  alias FactoryHarnessUi.Architecture.{Maintenance, Publication}

  setup do
    assert Application.fetch_env!(:factory_harness_ui, :utility_offline)
    temp = Path.join(System.tmp_dir!(), "architecture-" <> Ecto.UUID.generate())
    root = Path.join(temp, "project")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(temp) end)

    env(:state_dir, Path.join(temp, "state"))
    env(:credential_store, {:local_file, Path.join(temp, "credentials.json")})
    {:ok, :local_file} = Credentials.put_key(:openrouter, "fixture-local-utility-key")

    env(:utility_http_fun, fn _, _, payload ->
      send(self(), {:request, payload})
      response("The catalog selects items in `lib/catalog/items.ex:2`.")
    end)

    {_, 0} = System.cmd("git", ["init", "-q", root])
    write(root, "lib/catalog/items.ex", "defmodule Items do\n  def item, do: :one\nend")
    write(root, "lib/billing/card.ex", "defmodule Card do\nend")
    write(root, ".gitignore", "lib/catalog/ignored.ex\n")
    write(root, "lib/catalog/ignored.ex", "ignored")
    {:ok, ws} = Workspaces.create_workspace(%{name: "Example", repo_paths: [root]})
    [checkout] = WorkspaceFiles.checkouts(ws.id)
    %{checkout: checkout, root: root, ws: ws}
  end

  # mix test test/factory_harness_ui/architecture_test.exs --only architecture_provider
  @tag :architecture_provider
  test "analysis consent identifies gateway and registered utility providers", %{ws: ws} do
    assert Architecture.provider(%{ws | default_utility: "opencode-go/hy4-flash"}) ==
             "OpenCode Go · opencode-go/hy4-flash"

    assert Architecture.provider(%{ws | default_utility: "groq:llama-3.3-70b-versatile"}) ==
             "Groq · groq:llama-3.3-70b-versatile"
  end

  test "existing guides resolve relative links and omit citations outside the checkout", %{
    checkout: checkout,
    root: root
  } do
    write(root, "docs/architecture/system.md", """
    See [items](../../lib/catalog/items.ex#L2) and `lib/billing/card.ex:1`.
    Skip `lib/catalog/ignored.ex:1` and [outside](../../../outside.ex#L4).
    """)

    doc = guide(checkout, "doc:docs/architecture/system.md")
    assert doc.status == :existing
    assert {:ok, %{citations: citations}} = Architecture.read(checkout, doc)

    assert citations == [
             %{path: "lib/catalog/items.ex", line: 2},
             %{path: "lib/billing/card.ex", line: 1}
           ]

    assert {:error, _} = Architecture.refresh(checkout, doc)
    refute_received {:request, _}
  end

  test "only explicit analysis submits approved excerpts and repeated refreshes reuse unchanged guides",
       %{checkout: checkout, root: root} do
    write(root, "lib/catalog/more.ex", String.duplicate("π", 3000))
    target = guide(checkout, "module:lib/catalog")
    assert target.status == :missing
    assert [] = Architecture.search(checkout, "selects")
    refute_received {:request, _}

    assert :ok = Architecture.refresh(checkout, target)
    assert_received {:request, payload}
    input = List.last(payload["messages"])["content"] |> Jason.decode!()

    assert Enum.map(input["files"], & &1["path"]) == target.paths

    assert target.paths == [
             "lib/catalog/items.ex",
             "lib/catalog/more.ex"
           ]

    assert Enum.all?(input["files"], &(byte_size(&1["text"]) <= 2_000))
    assert :ok = Architecture.refresh(checkout, target)
    assert [%{status: :current}] = Architecture.search(checkout, "SELECTS items")
    refute_received {:request, _}

    write(root, "lib/billing/card.ex", "defmodule Changed do\nend")
    assert guide(checkout, target.id).status == :current
    File.touch!(Path.join(root, "lib/catalog/items.ex"), 1)
    assert :ok = Architecture.refresh(checkout, target)
    refute_received {:request, _}
    write(root, "lib/catalog/items.ex", "defmodule Items do\n  def item, do: :two\nend")
    assert guide(checkout, target.id).status == :changed
    assert :ok = Architecture.refresh(checkout, target)
    assert_received {:request, changed}
    assert List.last(changed["messages"])["content"] =~ ":two"
    assert guide(checkout, target.id).status == :current
    refute_received {:request, _}
  end

  test "failed analysis preserves a previous guide and retries just the target module", %{
    checkout: checkout,
    root: root
  } do
    target = guide(checkout, "module:lib/catalog")
    assert :ok = Architecture.refresh(checkout, target)
    assert {:ok, old} = Architecture.read(checkout, target)
    write(root, "lib/catalog/items.ex", "defmodule Updated do\nend")
    env(:utility_http_fun, fn _, _, _ -> response("Unverifiable `lib/catalog/items.ex:456`") end)
    assert {:error, :invalid_guide} = Architecture.refresh(checkout, target)
    assert guide(checkout, target.id).status == :failed
    assert {:ok, ^old} = Architecture.read(checkout, target)

    env(:utility_http_fun, fn _, _, _ -> response("Updated `lib/catalog/items.ex:1`") end)
    assert :ok = Architecture.refresh(checkout, target)
    assert {:ok, %{citations: [%{line: 1}]}} = Architecture.read(checkout, target)
    assert guide(checkout, target.id).status == :current
    assert guide(checkout, "module:lib/billing").status == :missing
  end

  test "switching branches invalidates the reviewed file list", %{
    checkout: checkout,
    root: root,
    ws: ws
  } do
    target = guide(checkout, "module:lib/catalog")
    {_, 0} = System.cmd("git", ~w(switch --orphan alternate), cd: root)
    write(root, "lib/catalog/items.ex", "defmodule Items do\n  def item, do: :alternate\nend")
    [current] = WorkspaceFiles.checkouts(ws.id)
    assert current.id == checkout.id
    refute current.branch == checkout.branch
    assert {:error, :scope_changed} = Architecture.refresh(checkout, target)
    assert {:error, :scope_changed} = Architecture.refresh(current, target)
    refute_received {:request, _}
    assert :ok = Architecture.refresh(current, guide(current, target.id))
    assert_received {:request, _}
  end

  test "a guide retry stops when the approved file list changes during generation", %{
    checkout: c,
    ws: ws,
    root: root
  } do
    {:ok, _} =
      Workspaces.update_workspace_defaults(ws, %{
        default_utility: "tencent/hy4.1-flash",
        default_utility_reasoning: "low"
      })

    target = guide(c, "module:lib/catalog")

    env(:utility_http_fun, fn _, _, _ ->
      send(self(), :guide_request)
      write(root, "lib/catalog/added.ex", "defmodule Added do\nend")

      {:ok, 200,
       %{"choices" => [%{"finish_reason" => "length", "message" => %{"content" => nil}}]}}
    end)

    assert {:error, :scope_changed} = Architecture.refresh(c, target)
    assert_received :guide_request
    refute_received :guide_request
  end

  test "a changed provider or file selection requires fresh disclosure", %{
    checkout: checkout,
    root: root,
    ws: ws
  } do
    target = guide(checkout, "module:lib/catalog")
    write(root, "lib/catalog/new.ex", "defmodule New do\nend")
    assert {:error, :scope_changed} = Architecture.refresh(checkout, target)
    target = guide(checkout, target.id)

    assert {:ok, _} =
             Workspaces.update_workspace_defaults(ws, %{default_utility: "meta/muse-ember-1.1"})

    assert {:error, :scope_changed} = Architecture.refresh(checkout, target)
    refute_received {:request, _}
  end

  test "interrupted run analysis cannot overwrite a workspace guide or another repository", %{
    checkout: checkout,
    root: root,
    ws: ws
  } do
    other = Path.join(Path.dirname(root), "other")
    clone = Path.join(Path.dirname(root), "clone")

    for repo <- [other, clone] do
      {_, 0} = System.cmd("git", ["init", "-q", repo])
      write(repo, "lib/catalog/items.ex", "defmodule Separate do\nend")
    end

    {:ok, ws} = Workspaces.update_workspace(ws, %{repo_paths: [root, other]})
    {:ok, thread} = Threads.create_thread(ws, %{title: "Explore", repo_path: root})
    {:ok, run} = Threads.create_run(thread, %{checkout_dir: clone})
    trees = WorkspaceFiles.checkouts(ws.id)
    other_checkout = Enum.find(trees, &(&1.root == other))
    run_checkout = Enum.find(trees, &(&1.run_id == run.id))
    id = "module:lib/catalog"
    assert :ok = Architecture.refresh(checkout, guide(checkout, id))

    parent = self()

    env(:utility_http_fun, fn _, _, _ ->
      send(parent, :started)
      Process.sleep(:infinity)
    end)

    target = guide(run_checkout, id)
    assert target.status == :missing
    worker = Task.async(fn -> Architecture.refresh(run_checkout, target) end)
    assert_receive :started, 2_000
    Task.shutdown(worker, :brutal_kill)
    assert guide(run_checkout, id).status == :failed
    assert guide(other_checkout, id).status == :missing
    assert guide(checkout, id).status == :current
    assert [] = Architecture.search(run_checkout, "selects")
  end

  defp guide(checkout, id) do
    {:ok, guides} = Architecture.list(checkout)
    Enum.find(guides, &(&1.id == id))
  end

  test "a default-branch merge updates owners and consumers, preserving published guides on failure",
       %{root: root, checkout: c} do
    parent = self()
    upstream = root <> "-upstream"
    git(root, ~w(branch -M trunk))
    write(root, "lib/extra/status.ex", "public status")
    write(root, "lib/extra/credentials.ex", "sensitive")
    write(root, "lib/extra/binary.ex", <<0, 1>>)
    write(root, "lib/extra/compiled.ex", "# @generated")
    File.ln_s!(Path.join(root, "lib/catalog/items.ex"), Path.join(root, "alias.ex"))
    git(root, ~w(add -f .))
    git(root, ~w(commit -qm initial))
    git(root, ["clone", "-q", root, upstream])
    git(root, ["remote", "add", "origin", upstream])
    write(root, "lib/catalog/items.ex", "private local draft")

    env(:utility_http_fun, fn _, _, payload ->
      input = List.last(payload["messages"])["content"] |> Jason.decode!()
      send(parent, {:input, input})

      result =
        case input do
          %{"component" => slug, "files" => [source]} ->
            deps = if slug == "billing", do: ["catalog"], else: []
            %{guide: "See `#{source["path"]}:1` for #{source["text"]}", dependencies: deps}

          _ ->
            %{
              targets: [
                %{slug: "billing", name: "Payment", files: [0]},
                %{slug: "catalog", name: "Product discovery", files: [1]},
                %{slug: "status", name: "Availability", files: [2]}
              ]
            }
        end

      response(Jason.encode!(result))
    end)

    start_supervised!(Maintenance)
    assert {:ok, approval} = Maintenance.review(c)
    assert {:error, :scope_changed} = Maintenance.change(c, {:enable, "unreviewed"})
    refute Maintenance.status(c).enabled
    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert :published = finish_analysis(c)

    assert_received {:input,
                     %{
                       "files" => [
                         %{"path" => "lib/billing/card.ex"},
                         %{"path" => "lib/catalog/items.ex"},
                         %{"path" => "lib/extra/status.ex"}
                       ]
                     }}

    for slug <- ["billing", "catalog", "status"],
        do: assert_received({:input, %{"component" => ^slug}})

    entry = guide(c, "component:catalog")
    assert {:ok, before} = Architecture.read(c, entry)
    assert before.content =~ ":one"
    assert before.revision["branch"] == "trunk"
    assert before.revision["count"] == 3
    assert :ok = Maintenance.change(c, :check)
    assert :current = finish_analysis(c)
    refute_received {:input, _}

    git(upstream, ~w(checkout -qb feature))
    write(upstream, "lib/catalog/items.ex", "merged change")
    git(upstream, ~w(commit -qam feature))
    git(upstream, ~w(checkout -q trunk))
    git(upstream, ~w(merge --no-ff -qm merge feature))
    send(Maintenance, :poll)
    assert :published = finish_analysis(c)

    assert_received {:input,
                     %{
                       "component" => "billing",
                       "dependency_changes" => %{
                         "catalog" => %{"changes" => [%{"prefix" => "merged change"}]}
                       }
                     }}

    assert_received {:input, %{"component" => "catalog"}}
    refute_received {:input, _}
    assert {:ok, after_merge} = Architecture.read(c, entry)
    assert after_merge.content =~ "merged change"
    assert after_merge.revision["commit"] == git(upstream, ~w(rev-parse HEAD))
    assert File.read!(Path.join(root, "lib/catalog/items.ex")) == "private local draft"
    assert git(root, ~w(rev-parse HEAD)) == before.revision["commit"]

    write(upstream, "lib/catalog/items.ex", "bad revision")
    git(upstream, ~w(commit -qam next))
    env(:utility_http_fun, fn _, _, _ -> response(~s({"guide":"invalid","dependencies":[]})) end)
    assert :ok = Maintenance.change(c, :check)
    assert {:error, :invalid_guide} = finish_analysis(c)
    assert {:ok, ^after_merge} = Architecture.read(c, entry)
    assert :ok = Maintenance.change(c, :stop)
    refute Maintenance.status(c).enabled
    assert Publication.current(c) == after_merge.revision
  end

  # mix test test/factory_harness_ui/architecture_test.exs --only test:"test consumers learn about removals without receiving newly ignored paths"
  test "consumers learn about removals without receiving newly ignored paths", %{
    root: root,
    checkout: c
  } do
    parent = self()
    ignored = "lib/catalog/legacy.ex"
    git(root, ~w(branch -M main))
    write(root, ignored, "legacy implementation")
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))

    env(:utility_http_fun, fn _, _, payload ->
      prompt = List.last(payload["messages"])["content"]

      case Jason.decode!(prompt) do
        %{"component" => "billing"} ->
          send(parent, {:consumer, prompt})
          response(~s({"guide":"See `lib/billing/card.ex:1`","dependencies":["catalog"]}))

        %{"component" => "catalog"} ->
          response(~s({"guide":"See `lib/catalog/items.ex:1`","dependencies":[]}))

        _ ->
          response(
            ~s({"targets":[{"slug":"billing","name":"Billing","files":[0]},{"slug":"catalog","name":"Catalog","files":[1,2]}]})
          )
      end
    end)

    start_supervised!(Maintenance)
    assert {:ok, approval} = Maintenance.review(c)
    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert :published = finish_analysis(c)
    assert_received {:consumer, initial}
    assert initial =~ ignored

    write(root, ".gitignore", "lib/catalog/ignored.ex\n#{ignored}\n")
    git(root, ~w(commit -qam exclude))
    assert :ok = Maintenance.change(c, :check)
    assert :published = finish_analysis(c)
    assert_received {:consumer, updated}
    refute updated =~ ignored
    assert Jason.decode!(updated)["dependency_changes"]["catalog"]["removed_count"] == 1
  end

  test "local default branch analysis refuses incomplete ownership and changed origins", %{
    root: root,
    checkout: c
  } do
    git(root, ~w(branch -M main))
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))
    start_supervised!(Maintenance)
    env(:utility_http_fun, fn _, _, _ -> response(~s({"targets":[]})) end)
    assert {:ok, approval} = Maintenance.review(c)
    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert {:error, :invalid_map} = finish_analysis(c)
    assert is_nil(Publication.current(c))
    git(root, ["remote", "add", "origin", root])
    assert :ok = Maintenance.change(c, :check)
    assert {:error, :scope_changed} = finish_analysis(c)
  end

  test "stopping in-flight analysis cancels publication, and a retry reuses the validated map",
       %{root: root, checkout: c} do
    git(root, ~w(branch -M main))
    write(root, "lib/catalog/items.ex", "line one\n" <> String.duplicate("€", 20_000))
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))
    parent = self()
    start_supervised!(Maintenance)

    env(:utility_http_fun, fn _, _, payload ->
      input = List.last(payload["messages"])["content"] |> Jason.decode!()

      case input do
        %{"component" => "shop", "files" => [file]} ->
          send(parent, {:blocked, self(), file["path"]})

          receive do
            :release -> response("invalid")
          end

        _ ->
          response(~s({"targets":[{"slug":"shop","name":"Shop","files":[0,1]}]}))
      end
    end)

    assert {:ok, approval} = Maintenance.review(c)
    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert_receive {:blocked, pid, "lib/billing/card.ex"}, 5000
    manual = make_ref()

    socket =
      Phoenix.Component.assign(%Phoenix.LiveView.Socket{},
        mode: :architecture,
        checkout: c,
        generating: manual,
        editing: false
      )

    assert {:noreply, stopped} =
             FactoryHarnessUiWeb.ThreadLive.WorkspaceBrowser.handle_event(
               "stop_analysis",
               %{},
               socket
             )

    assert stopped.assigns.generating == manual
    refute Maintenance.status(c).enabled
    refute Process.alive?(pid)
    assert is_nil(Publication.current(c))

    env(:utility_http_fun, fn _, _, payload ->
      input = List.last(payload["messages"])["content"] |> Jason.decode!()
      %{"component" => "shop", "files" => [file]} = input
      if file["trimmed"], do: send(parent, {:bytes, byte_size(file["text"])})
      response(Jason.encode!(%{guide: "Read `#{file["path"]}:1`.", dependencies: []}))
    end)

    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert :published = finish_analysis(c)
    assert_received {:bytes, 48_000}
    assert {:ok, %{trimmed: 1, citations: [_, _]}} = Architecture.read(c, %{id: "component:shop"})
  end

  test "analysis disables reasoning for mapping, raises token headroom, and retries truncated component guides without reasoning",
       %{root: root, checkout: c, ws: ws} do
    {:ok, _} =
      Workspaces.update_workspace_defaults(ws, %{
        default_utility: "tencent/hy4.1-flash",
        default_utility_reasoning: "low"
      })

    git(root, ~w(branch -M main))
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))
    parent = self()
    start_supervised!(Maintenance)
    {:ok, attempts} = Agent.start_link(fn -> 0 end)

    env(:utility_http_fun, fn _, _, payload ->
      input = List.last(payload["messages"])["content"] |> Jason.decode!()

      case input do
        %{"component" => "shop", "files" => files} ->
          attempt = Agent.get_and_update(attempts, fn n -> {n + 1, n + 1} end)
          send(parent, {:component_req, attempt, payload["max_tokens"], payload["reasoning"]})

          if attempt == 1 do
            {:ok, 200,
             %{
               "choices" => [
                 %{"finish_reason" => "length", "message" => %{"content" => nil}}
               ]
             }}
          else
            first = hd(files)["path"]
            response(Jason.encode!(%{guide: "Read `#{first}:1`.", dependencies: []}))
          end

        _ ->
          send(parent, {:map_req, payload["max_tokens"], payload["reasoning"]})
          response(~s({"targets":[{"slug":"shop","name":"Shop","files":[0,1]}]}))
      end
    end)

    assert {:ok, approval} = Maintenance.review(c)
    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert :published = finish_analysis(c)

    assert_received {:map_req, map_max_tokens, %{"effort" => "none"}}
    assert map_max_tokens >= 8_192

    assert_received {:component_req, 1, comp_max_tokens, %{"effort" => "low"}}
    assert comp_max_tokens >= 16_384

    assert_received {:component_req, 2, retry_max_tokens, %{"effort" => "none"}}
    assert retry_max_tokens >= 16_384
  end

  test "analysis surfaces :invalid_response and :timeout accurately instead of :provider_unavailable",
       %{root: root, checkout: c} do
    git(root, ~w(branch -M main))
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))
    start_supervised!(Maintenance)

    env(:utility_http_fun, fn _, _, _ ->
      {:ok, 200,
       %{"choices" => [%{"finish_reason" => "length", "message" => %{"content" => nil}}]}}
    end)

    assert {:ok, approval} = Maintenance.review(c)
    assert :ok = Maintenance.change(c, {:enable, approval.consent})
    assert {:error, :invalid_response} = finish_analysis(c)

    parent = self()

    env(:utility_http_fun, fn _, _, _ ->
      send(parent, :paid_attempt)
      {:error, :timeout}
    end)

    assert :ok = Maintenance.change(c, :check)
    assert {:error, :timeout} = finish_analysis(c)
    assert_received :paid_attempt
    send(Maintenance, :poll)
    assert {:error, :timeout} = Maintenance.status(c).state
    refute_received :paid_attempt
  end

  test "utility diagnostics do not log provider-echoed source", %{root: root, checkout: c} do
    git(root, ~w(branch -M main))
    git(root, ~w(add .))
    git(root, ~w(commit -qm initial))
    start_supervised!(Maintenance)

    env(:utility_http_fun, fn _, _, _ ->
      {:ok, 400, %{"error" => %{"message" => "echoed-source-sentinel"}}}
    end)

    assert {:ok, approval} = Maintenance.review(c)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert :ok = Maintenance.change(c, {:enable, approval.consent})
        assert {:error, :provider_unavailable} = finish_analysis(c)
      end)

    refute log =~ "echoed-source-sentinel"
  end

  defp finish_analysis(c) do
    case :sys.get_state(Maintenance).active do
      {_, task} ->
        ref = Process.monitor(task.pid)
        assert_receive {:DOWN, ^ref, _, _, _}, 10_000

      nil ->
        :ok
    end

    Maintenance.status(c).state
  end

  defp git(root, args) do
    {out, 0} =
      System.cmd(
        "git",
        [
          "-c",
          "user.name=Test",
          "-c",
          "user.email=test@example.org",
          "-c",
          "commit.gpgsign=false",
          "-c",
          "core.hooksPath=/dev/null" | args
        ],
        cd: root
      )

    String.trim(out)
  end

  defp response(text), do: {:ok, 200, %{"choices" => [%{"message" => %{"content" => text}}]}}

  defp write(root, path, content) do
    file = Path.join(root, path)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, content)
  end

  defp env(key, value) do
    previous = Application.fetch_env(:factory_harness_ui, key)
    Application.put_env(:factory_harness_ui, key, value)

    on_exit(fn ->
      case previous do
        {:ok, original} -> Application.put_env(:factory_harness_ui, key, original)
        _ -> Application.delete_env(:factory_harness_ui, key)
      end
    end)
  end
end
