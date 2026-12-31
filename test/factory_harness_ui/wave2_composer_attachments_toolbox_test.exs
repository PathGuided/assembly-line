defmodule FactoryHarnessUi.Wave2ComposerAttachmentsToolboxTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{
    ChatAttachments,
    Credentials,
    ModelPreferences,
    Threads,
    Toolbox,
    VisionAnalyzer,
    Workspaces
  }

  setup do
    tmp = Path.join(System.tmp_dir!(), "pal_wave2_#{System.unique_integer([:positive])}")
    repo = Path.join(tmp, "atlas-api")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join([repo, "lib", "auth.ex"]), "defmodule Auth do\n  def pkce, do: :ok\nend\n")
    File.mkdir_p!(Path.join([repo, ".agents", "skills", "custom-audit"]))
    File.write!(Path.join([repo, ".agents", "skills", "custom-audit", "SKILL.md"]), "# Custom Audit\n")
    on_exit(fn -> File.rm_rf(tmp) end)

    {:ok, workspace} = Workspaces.create_workspace(%{name: "Wave2 WS", repo_paths: [repo]})
    {:ok, thread} = Threads.create_thread(workspace, %{title: "OAuth PKCE", slug: "oauth-pkce"})
    {:ok, workspace: workspace, thread: thread, tmp: tmp, repo: repo}
  end

  describe "ChatAttachments & VisionAnalyzer" do
    test "stores deduplicated content-addressed blobs, serves over HTTP, and saves vision summary", %{
      conn: conn,
      workspace: workspace,
      thread: thread,
      tmp: tmp
    } do
      state_dir = Path.join(tmp, "state")
      png_bytes = <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82>>

      {:ok, att1} =
        ChatAttachments.store_bytes(workspace, thread, "screenshot.png", png_bytes,
          state_dir: state_dir
        )

      {:ok, att2} =
        ChatAttachments.store_bytes(workspace, thread, "screenshot-copy.png", png_bytes,
          state_dir: state_dir
        )

      assert att1.sha256 == att2.sha256
      assert File.regular?(ChatAttachments.blob_path(att1.sha256, state_dir: state_dir))
      assert {:ok, ^png_bytes} = ChatAttachments.read_bytes(att1, state_dir: state_dir)

      {:ok, msg} = Threads.create_message(thread, %{role: "user", author: "You", kind: "chat", body: "Check this screenshot"})
      {:ok, attached} = ChatAttachments.attach_to_message([att1.id], msg)
      assert length(attached) == 1
      assert hd(attached).message_id == msg.id

      # VisionAnalyzer calls the workspace's Vision model with base64 image content and caches summary
      creds_file = Path.join(tmp, "creds.json")
      cred_opts = [credential_store: {:local_file, creds_file}, pi_auth_path: nil, pi_models_path: nil, get_env: fn _ -> nil end]
      {:ok, :local_file} = Credentials.put_key(:openrouter, "sk-or-vision-9999", cred_opts)

      http_fun = fn _url, _headers, payload, _opts ->
        [%{"role" => "system"}, %{"role" => "user", "content" => content_parts}] = payload["messages"]
        assert Enum.any?(content_parts, &(&1["type"] == "image_url"))

        {:ok, 200,
         %{
           "choices" => [
             %{"message" => %{"content" => "- Header nav overlaps on 1280px\n- Error toast visible"}}
           ]
         }}
      end

      {:ok, analyzed} =
        VisionAnalyzer.analyze(
          hd(attached),
          Keyword.merge(cred_opts, state_dir: state_dir, http_fun: http_fun)
        )

      assert analyzed.vision_summary =~ "Header nav overlaps"
      assert analyzed.vision_model == Workspaces.effective_vision_model(workspace)

      # Attachment download endpoint serves stored local blob
      {:ok, real_att} = ChatAttachments.store_bytes(workspace, thread, "notes.md", "# Hello\n")
      resp = get(conn, ~p"/chat-attachments/#{real_att.id}")
      assert resp.status == 200
      assert resp.resp_body == "# Hello\n"
    end
  end

  describe "Toolbox registry, directives, and read-only execution" do
    test "discovers bundled + workspace skills and resolves @model, @repo, #thread, and /skill chips", %{
      workspace: workspace,
      thread: thread
    } do
      {:ok, _} = ModelPreferences.star("anthropic/claude-opus-4.7")
      skills = Toolbox.list_all(workspace)
      assert Enum.any?(skills, &(&1.id == "code-search" and &1.tier == :read_only))
      assert Enum.any?(skills, &(&1.id == "fast-spec" and &1.tier == :heavy_skill))
      assert Enum.any?(skills, &(&1.id == "custom-audit" and &1.tier == :heavy_skill))

      catalog = Toolbox.autocomplete_catalog(workspace, preferred_models: ["anthropic/claude-opus-4.7"])
      assert Enum.any?(catalog.models, &(&1.alias == "opus"))
      assert Enum.any?(catalog.repos, &(&1.alias == "atlas-api"))
      assert Enum.any?(catalog.threads, &(&1.alias == "oauth-pkce"))
      assert Enum.any?(catalog.skills, &(&1.id == "custom-audit"))

      directives =
        Toolbox.parse_composer_directives(
          "@opus /code-search check @atlas-api against #oauth-pkce",
          %{},
          workspace,
          preferred_models: ["anthropic/claude-opus-4.7"]
        )

      assert directives.target_model_override == "anthropic/claude-opus-4.7"
      assert Enum.any?(directives.repo_mentions, &(&1.alias == "atlas-api"))
      assert Enum.any?(directives.thread_mentions, &(&1.slug == "oauth-pkce"))
      assert Enum.any?(directives.skill_directives, &(&1.id == "code-search"))

      # Path-confined read_repo_file works inside repo and rejects traversal
      assert {:ok, %{content: content}} =
               Toolbox.execute_read_tool("read_repo_file", %{"repo" => "atlas-api", "path" => "lib/auth.ex"}, %{
                 workspace: workspace,
                 thread: thread
               })

      assert content =~ "def pkce"

      assert {:error, :path_outside_repo} =
               Toolbox.execute_read_tool("read_repo_file", %{"repo" => "atlas-api", "path" => "../../etc/passwd"}, %{
                 workspace: workspace,
                 thread: thread
               })
    end

    test "LiveView renders TipTap composer wrapper, attachment input, and saved message attachments", %{
      conn: conn,
      workspace: workspace,
      thread: thread
    } do
      {:ok, msg} = Threads.create_message(thread, %{role: "user", author: "You", kind: "chat", body: "Attached log"})
      {:ok, att} = ChatAttachments.store_bytes(workspace, thread, "trace.log", "line1\nline2\n", message_id: msg.id)
      {:ok, _} = ChatAttachments.save_vision_summary(att, "Stack trace summary", "google/gemini-2.5-flash")

      {:ok, _view, html} = live(conn, ~p"/workspaces/#{workspace.id}/threads/#{thread.id}")
      assert html =~ "phx-hook=\"ChatComposer\""
      assert html =~ "trace.log"
      assert html =~ "Vision summary"
    end
  end
end
