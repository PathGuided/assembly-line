defmodule FactoryHarnessUiWeb.ReactionsAndEmojisLiveTest do
  use FactoryHarnessUiWeb.ConnCase, async: false

  import Ecto.Changeset
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias FactoryHarnessUi.{CloudAuth, Emojis, Repo, Threads, Workspaces}
  alias FactoryHarnessUi.Sync.{Events, Id, Outbox, Reaction}
  alias FactoryHarnessUiWeb.Markdown

  @valid_png <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, "IHDR",
               0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F,
               0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0A, "IDAT", 0x78, 0x9C, 0x63, 0x00, 0x01,
               0x00, 0x00, 0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00,
               "IEND", 0xAE, 0x42, 0x60, 0x82>>

  setup do
    tmp =
      Path.join(System.tmp_dir!(), "pal_reactions_emojis_#{System.unique_integer([:positive])}")

    repo_dir = Path.join(tmp, "factory-ui")
    File.mkdir_p!(repo_dir)
    old_state = Application.get_env(:factory_harness_ui, :state_dir)
    Application.put_env(:factory_harness_ui, :state_dir, Path.join(tmp, "state"))

    on_exit(fn ->
      if old_state,
        do: Application.put_env(:factory_harness_ui, :state_dir, old_state),
        else: Application.delete_env(:factory_harness_ui, :state_dir)

      File.rm_rf!(tmp)
    end)

    {:ok, ws} = Workspaces.create_workspace(%{name: "Slack Parity", repo_paths: [repo_dir]})
    %{ws: ws, repo_dir: repo_dir}
  end

  test "single user can stack 4 distinct reactions (including custom emoji) and toggle one off independently",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Emoji Parity", repo_path: repo_dir})

    {:ok, shipit} =
      Emojis.create_custom_emoji(ws, %{
        shortcode: "shipit",
        filename: "shipit.png",
        content_type: "image/png",
        bytes: @valid_png
      })

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "planner",
        author: "HY4.1 Flash",
        kind: "chat",
        body: "Ready to deploy :rocket: with :shipit: — code `:rocket:` stays literal."
      })

    {:ok, view, html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Composer has emoji button & catalog includes custom_emojis (not bloated with 200+ standard emojis)
    assert has_element?(view, "[data-composer-emoji-trigger='true']")
    assert html =~ ~s(&quot;shortcode&quot;:&quot;shipit&quot;)
    refute html =~ ~s(&quot;chart_with_upwards_trend&quot;)

    # Shortcodes render in message prose, while inline code is never mangled
    assert html =~ "Ready to deploy 🚀"
    assert html =~ ~s(src="/custom-emojis/#{shipit.id}")
    assert html =~ "<code>:rocket:</code>"

    # Zero floating toasts & <= 1 bg-cta CTA invariant
    refute html =~ "fh-flash-group"
    assert length(Regex.scan(~r/bg-cta text-white/, html)) <= 1

    # Stack 4 distinct reactions from the same user: 👍, 🚀, 🔥, and :shipit:
    for token <- ["👍", "🚀", "🔥", ":shipit:"] do
      view
      |> element(
        "#message-#{msg.id} button[phx-click='toggle_reaction_picker'][title='Add reaction']:first-of-type"
      )
      |> render_click()

      assert has_element?(view, "#reaction-picker-#{msg.id}")
      assert has_element?(view, "#reaction-picker-#{msg.id} input[data-emoji-search='true']")
      assert has_element?(view, "#reaction-picker-#{msg.id} button[data-add-custom-emoji='true']")

      view
      |> element("#reaction-picker-#{msg.id} button[phx-value-emoji='#{token}']")
      |> render_click()

      refute has_element?(view, "#reaction-picker-#{msg.id}")
    end

    # All 4 reactions are active simultaneously on the same message
    for token <- ["👍", "🚀", "🔥", ":shipit:"] do
      assert has_element?(
               view,
               "#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='#{token}'][aria-pressed='true']",
               "1"
             )
    end

    # Custom reaction renders its <img> icon inside the pill
    assert has_element?(
             view,
             "#message-#{msg.id} button[phx-value-emoji=':shipit:'] img[src='/custom-emojis/#{shipit.id}']"
           )

    # Toggle 🔥 off -> the other 3 remain intact
    view
    |> element("#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='🔥']")
    |> render_click()

    refute has_element?(
             view,
             "#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='🔥']"
           )

    for token <- ["👍", "🚀", ":shipit:"] do
      assert has_element?(
               view,
               "#message-#{msg.id} button[phx-click='toggle_reaction'][phx-value-emoji='#{token}'][aria-pressed='true']",
               "1"
             )
    end
  end

  test "custom emoji modal uploads PNG, serves GET /custom-emojis/:id with nosniff, and deletes cleanly",
       %{conn: conn, ws: ws, repo_dir: repo_dir} do
    {:ok, thread} = Threads.create_thread(ws, %{title: "Custom Uploads", repo_path: repo_dir})

    {:ok, msg} =
      Threads.create_message(thread, %{
        role: "user",
        author: "You",
        kind: "chat",
        body: "Upload test"
      })

    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}/threads/#{thread.id}")

    # Open reaction picker -> click + Add emoji
    view
    |> element("#message-#{msg.id} button[phx-click='toggle_reaction_picker']")
    |> render_click()

    view
    |> element("#reaction-picker-#{msg.id} button[data-add-custom-emoji='true']")
    |> render_click()

    assert has_element?(view, "#custom-emoji-modal")

    # Upload a valid PNG via LiveView upload
    upload =
      file_input(view, "#custom-emoji-upload-form", :custom_emoji, [
        %{
          last_modified: 1_700_000_000,
          name: "partyparrot.png",
          content: @valid_png,
          type: "image/png"
        }
      ])

    render_upload(upload, "partyparrot.png")

    view
    |> form("#custom-emoji-upload-form", %{"custom_emoji" => %{"shortcode" => "partyparrot"}})
    |> render_submit()

    assert has_element?(view, "#custom-emoji-notice", "Added :partyparrot:")
    assert has_element?(view, "#workspace-custom-emojis-list", ":partyparrot:")

    # Verify HTTP serving via GET /custom-emojis/:id
    [emoji] = Emojis.list_custom_emojis(ws.id)
    assert emoji.shortcode == "partyparrot"

    img_conn =
      conn
      |> put_req_header("accept", "image/png")
      |> get("/custom-emojis/#{emoji.id}")

    assert img_conn.status == 200
    assert hd(get_resp_header(img_conn, "content-type")) =~ "image/png"
    assert get_resp_header(img_conn, "x-content-type-options") == ["nosniff"]
    assert hd(get_resp_header(img_conn, "cache-control")) =~ "max-age="
    assert img_conn.resp_body == @valid_png

    # Unknown ID returns 404
    assert get(conn, "/custom-emojis/999999").status == 404
    assert get(conn, "/custom-emojis/not-an-id").status == 404

    # Delete custom emoji from modal
    view
    |> element("#custom-emoji-row-#{emoji.id} button[phx-click='delete_custom_emoji']")
    |> render_click()

    assert has_element?(view, "#custom-emoji-notice", "Deleted :partyparrot:")
    assert Emojis.list_custom_emojis(ws.id) == []
    assert get(conn, "/custom-emojis/#{emoji.id}").status == 404
  end

  test "linked workspaces support arbitrary Unicode and custom emoji multi-reactions per user",
       %{ws: ws, repo_dir: repo_dir} do
    actor = %{user: %{"id" => Id.generate(), "name" => "Alice"}, device_id: Id.generate()}

    linked_ws =
      ws
      |> change(
        sync_mode: "linked",
        cloud_workspace_id: Id.generate(),
        cloud_user_id: actor.user["id"],
        cloud_role: "admin",
        repo_bindings: %{"repo" => repo_dir}
      )
      |> Repo.update!()

    saved = %{"account" => %{"user" => actor.user}, "device_id" => actor.device_id}
    previous = :sys.get_state(CloudAuth)
    :sys.replace_state(CloudAuth, &%{&1 | saved: saved})

    try do
      {:ok, thread} = Threads.create_thread(linked_ws, %{title: "Linked Emojis"})

      {:ok, message} =
        Threads.create_message(thread, %{role: "user", author: "Alice", body: "Ship it!"})

      # Single user stacks 4 distinct emojis including non-legacy Unicode + custom token
      assert {:ok, _} = Events.toggle_reaction(message, "👍")
      assert {:ok, _} = Events.toggle_reaction(message, "🚀")
      assert {:ok, _} = Events.toggle_reaction(message, "🔥")
      assert {:ok, _} = Events.toggle_reaction(message, ":shipit:")

      # Rejects unsafe tokens
      assert {:error, :invalid_reaction} = Events.toggle_reaction(message, "bad/slash")
      assert {:error, :invalid_reaction} = Events.toggle_reaction(message, "<script>")
      assert {:error, :invalid_reaction} = Events.toggle_reaction(message, "plain text")

      grouped = Events.reactions(thread.id)
      emojis = grouped |> Map.get(message.sync_id, []) |> Enum.map(& &1.emoji) |> Enum.sort()
      assert emojis == Enum.sort([":shipit:", "👍", "🔥", "🚀"])

      # Toggle one off -> remaining 3 stay
      assert {:ok, _} = Events.toggle_reaction(message, "🔥")

      remaining =
        Events.reactions(thread.id)
        |> Map.get(message.sync_id, [])
        |> Enum.map(& &1.emoji)
        |> Enum.sort()

      assert remaining == [":shipit:", "👍", "🚀"]

      # Snapshot preserves arbitrary Unicode & custom reactions
      assert :ok =
               Events.project(
                 linked_ws,
                 Repo.all(
                   from o in Outbox,
                     where: o.workspace_id == ^linked_ws.id,
                     order_by: o.id,
                     select: o.payload_json
                 ),
                 %{"actor_user_id" => actor.user["id"], "device_id" => actor.device_id},
                 1
               )

      Repo.delete_all(from o in Outbox, where: o.workspace_id == ^linked_ws.id)
      assert {:ok, snap} = Events.snapshot(linked_ws)
      snap_emojis = snap.reactions |> Enum.map(& &1["emoji"]) |> Enum.sort()
      assert snap_emojis == [":shipit:", "👍", "🚀"]
      assert Repo.aggregate(Reaction, :count) == 3
    after
      :sys.replace_state(CloudAuth, fn _ -> previous end)
    end
  end

  test "markdown shortcode rendering replaces standard and custom shortcodes only outside code, HTML, and URLs",
       %{ws: ws} do
    {:ok, ce} =
      Emojis.create_custom_emoji(ws, %{
        shortcode: "shipit",
        filename: "shipit.png",
        content_type: "image/png",
        bytes: @valid_png
      })

    content = """
    Launch :rocket: and :shipit: together :+1::fire:!

    Inline code stays literal: `:rocket:` and `:shipit:`.

    URL stays literal: https://example.com/:rocket:/:shipit:/path

    Raw HTML stays literal: <div title=":rocket:">hi</div>

    Time stays literal: 12:30:00 and foo:rocket:bar

    ```elixir
    # Code block must NEVER be mangled
    emoji = ":rocket: :shipit:"
    ```
    """

    html =
      render_component(&Markdown.markdown/1, %{
        content: content,
        emojis: true,
        custom_emojis: [ce]
      })

    assert html =~ "Launch 🚀 and "

    assert html =~
             ~s(<img src="/custom-emojis/#{ce.id}" alt=":shipit:" title=":shipit:" class="inline-block h-[1.25em] w-[1.25em] align-[-0.2em] object-contain">)

    assert html =~ "together 👍🔥!"

    # Inline code untouched
    assert html =~ "<code>:rocket:</code>"
    assert html =~ "<code>:shipit:</code>"

    # URL untouched
    assert html =~ ~s(href="https://example.com/:rocket:/:shipit:/path")
    assert html =~ ">https://example.com/:rocket:/:shipit:/path</a>"

    # Raw HTML untouched
    assert html =~ "&lt;div title=&quot;:rocket:&quot;&gt;hi&lt;/div&gt;"

    # Non-boundary tokens untouched
    assert html =~ "12:30:00 and foo:rocket:bar"

    # Fenced code block untouched
    assert html =~ ~s(emoji = &quot;:rocket: :shipit:&quot;)
  end
end
