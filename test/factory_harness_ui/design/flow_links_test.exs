defmodule FactoryHarnessUi.Design.FlowLinksTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.FlowLinks

  @screens [
    %{
      id: "1:landing",
      step: 1,
      label: "Landing",
      html_path: "designs/app/screens/01-landing.html"
    },
    %{
      id: "2:pricing",
      step: 2,
      label: "Pricing",
      html_path: "designs/app/screens/02-pricing.html"
    },
    %{
      id: "3:checkout",
      step: 3,
      label: "Checkout",
      html_path: "designs/app/screens/03-checkout.html"
    }
  ]

  @landing_html """
  <!DOCTYPE html>
  <html data-pg-link-screen="02-pricing.html">
  <head>
    <title>Landing</title>
    <meta name="x" data-pg-link-screen="02-pricing.html" />
    <style>/* data-pg-link-screen="02-pricing.html" */</style>
    <script>const x = '<a data-pg-link-screen="02-pricing.html">Fake</a>';</script>
  </head>
  <body data-pg-link-screen="02-pricing.html">
    <!-- <button data-pg-link-screen="02-pricing.html">Commented</button> -->
    <header>
      <a href="#pricing" data-pg-link-screen="02-pricing.html" class="btn">
        <svg viewBox="0 0 16 16"><title>Arrow Icon</title><path d="M1 8h14" /></svg>
        See   <strong>Pricing &amp; Plans</strong>
      </a>
      <button type="button" aria-label="Compare tiers" data-pg-link-screen="02-pricing">Compare</button>
    </header>
    <main>
      <div data-pg-link-screen="checkout" title="Start checkout"></div>
      <a data-pg-link-screen="__back__">Go back</a>
      <a data-pg-link-screen="01-landing.html">Self link</a>
      <a data-pg-link-screen="99-deleted.html">Missing target</a>
      <a data-pg-link-screen="javascript:alert(1)">XSS</a>
      <a data-pg-link-screen="https://evil.example/phish">External URL</a>
      <a data-pg-link-screen="../secret.html">Traversal</a>
      <span data-pg-link-screen>Empty boolean</span>
    </main>
    <script data-pg-link-screen="02-pricing.html">console.log("ignored")</script>
    <style data-pg-link-screen="02-pricing.html">.a { color: red; }</style>
  </body>
  </html>
  """

  @pricing_html """
  <!DOCTYPE html>
  <html>
  <body>
    <main>
      <button data-pg-link-screen="03-checkout.html">Continue to Checkout</button>
      <button data-pg-link-screen="__back__">Back</button>
      <a data-pg-link-screen="01-landing.html">Home</a>
    </main>
  </body>
  </html>
  """

  describe "valid_target_token?/1" do
    test "accepts canonical filenames, rootnames, slugs, and __back__" do
      assert FlowLinks.back_target() == "__back__"
      assert FlowLinks.valid_target_token?("__back__")
      assert FlowLinks.valid_target_token?("02-pricing.html")
      assert FlowLinks.valid_target_token?("02-pricing")
      assert FlowLinks.valid_target_token?("pricing_v2.final.html")
      assert FlowLinks.valid_target_token?(String.duplicate("a", 160))
    end

    test "rejects XSS payloads, URLs, path traversal, colons, whitespace, and oversized tokens" do
      invalid_tokens = [
        nil,
        123,
        :pricing,
        "",
        ".",
        "..",
        "../secret.html",
        "02..pricing.html",
        "screens/02-pricing.html",
        "screens\\02-pricing.html",
        "https://evil.com/02-pricing.html",
        "http://evil.com",
        "javascript:alert(1)",
        "data:text/html,<script>alert(1)</script>",
        "2:pricing",
        "02-pricing.html?foo=1",
        "02-pricing.html#section",
        " 02-pricing.html",
        "02-pricing.html ",
        "02 pricing.html",
        "02-pricing.html\n",
        "02-pricing.html\"",
        "02-pricing.html'",
        "<script>",
        String.duplicate("a", 161),
        <<0xFF, 0xFE>>
      ]

      for token <- invalid_tokens do
        refute FlowLinks.valid_target_token?(token),
               "expected #{inspect(token)} to be rejected"
      end
    end
  end

  describe "extract_screen_links/2" do
    test "extracts body hotspots, resolves targets, extracts clean labels, and rejects unsafe/self/missing links" do
      assert {:ok, res} =
               FlowLinks.extract_screen_links(@landing_html,
                 screens: @screens,
                 from_screen: "01-landing.html",
                 from_id: "1:landing"
               )

      assert length(res.links) == 10
      assert length(res.valid_links) == 4
      assert length(res.broken_links) == 6

      [first, second, third, fourth] = res.valid_links

      assert first.raw_target == "02-pricing.html"
      assert first.target_kind == :screen
      assert first.to_screen == "02-pricing.html"
      assert first.to_id == "2:pricing"
      assert first.label == "See Pricing & Plans"
      assert first.tag == "a"
      assert first.body_path == [0, 0]
      assert first.valid? == true
      assert first.reason == nil

      # aria-label takes precedence over inner text; rootname resolves to canonical filename
      assert second.raw_target == "02-pricing"
      assert second.target_kind == :screen
      assert second.to_screen == "02-pricing.html"
      assert second.to_id == "2:pricing"
      assert second.label == "Compare tiers"
      assert second.tag == "button"

      # Unique slug resolves to canonical filename; falls back to title attr when inner text is empty
      assert third.raw_target == "checkout"
      assert third.target_kind == :screen
      assert third.to_screen == "03-checkout.html"
      assert third.to_id == "3:checkout"
      assert third.label == "Start checkout"

      assert fourth.raw_target == "__back__"
      assert fourth.target_kind == :back
      assert fourth.to_screen == "__back__"
      assert fourth.to_id == nil
      assert fourth.label == "Go back"

      reasons = Enum.map(res.broken_links, &{&1.raw_target, &1.reason})

      assert reasons == [
               {"01-landing.html", :self_link},
               {"99-deleted.html", :missing_target},
               {"javascript:alert(1)", :invalid_target},
               {"https://evil.example/phish", :invalid_target},
               {"../secret.html", :invalid_target},
               {"", :invalid_target}
             ]
    end

    test "same-directory anchors and explicit targets share the registry and support unlink" do
      html = """
      <body>
      <a id="local" href="./02-pricing.html">Pricing</a>
      <a data-pg-link-target="checkout" href="02-pricing.html">Checkout</a>
      <a href="../outside.html">Outside</a>
      <a href="https://example.org/path.html">External</a>
      </body>
      """

      assert {:ok, %{links: [%{to_id: "2:pricing"}, %{to_id: "3:checkout"}]}} =
               FlowLinks.extract_screen_links(html, screens: @screens)

      op = %{kind: :set_link_target, target: %{dom_id: "local", tag: "a"}, link_screen: nil}

      assert {:ok, %{html: unlinked}} =
               FactoryHarnessUi.Design.VisualPatch.apply_ops(html, [op])

      assert unlinked =~ ~s(href="./02-pricing.html")

      assert {:ok, %{links: [%{to_id: "3:checkout"}]}} =
               FlowLinks.extract_screen_links(unlinked, screens: @screens)
    end

    test "flags ambiguous slug matches cleanly without guessing" do
      ambiguous_screens = [
        %{id: "1:home", html_path: "designs/app/screens/01-home.html"},
        %{id: "2:pricing", html_path: "designs/app/screens/02-pricing.html"},
        %{id: "3:pricing", html_path: "designs/app/screens/03-pricing.html"}
      ]

      html = ~s(<body><a data-pg-link-screen="pricing">Pricing</a></body>)

      assert {:ok, res} =
               FlowLinks.extract_screen_links(html,
                 screens: ambiguous_screens,
                 from_screen: "01-home.html"
               )

      assert res.valid_links == []

      assert [%{raw_target: "pricing", reason: :ambiguous_target, valid?: false}] =
               res.broken_links
    end

    test "truncates long labels to 60 chars, falls back to alt, and caps at 64 links per screen" do
      long_text = String.duplicate("A", 80)

      many_links =
        for i <- 1..70 do
          ~s(<a data-pg-link-screen="02-pricing.html">Link #{i}</a>)
        end
        |> Enum.join("\n")

      html = """
      <body>
        <img alt="Hero CTA\t\nPreview" data-pg-link-screen="02-pricing.html" />
        <button data-pg-link-screen="02-pricing.html">#{long_text}</button>
        #{many_links}
      </body>
      """

      assert {:ok, res} = FlowLinks.extract_screen_links(html, screens: @screens)
      assert length(res.links) == 64
      [img_link, long_link | _] = res.valid_links
      assert img_link.label == "Hero CTA Preview"
      assert String.length(long_link.label) == 60
    end

    test "rejects invalid HTML and oversized files" do
      assert {:error, :invalid_html} = FlowLinks.extract_screen_links(nil)
      assert {:error, :invalid_html} = FlowLinks.extract_screen_links(<<0xFF, 0xFE>>)
      assert {:error, :invalid_html} = FlowLinks.extract_screen_links("<body>\0</body>")

      assert {:error, :file_too_large} =
               FlowLinks.extract_screen_links(String.duplicate("a", 524_289))
    end
  end

  describe "build_graph/1" do
    test "deduplicates parallel edges, computes counts and canvas_edges, and tolerates nil html" do
      snapshots = [
        Map.put(Enum.at(@screens, 0), :html, @landing_html),
        Map.put(Enum.at(@screens, 1), :html, @pricing_html),
        Map.put(Enum.at(@screens, 2), :html, nil)
      ]

      graph = FlowLinks.build_graph(snapshots)

      # Landing has 2 links -> 02-pricing.html (deduped count: 2), 1 -> 03-checkout.html, 1 -> __back__
      # Pricing has 1 -> 03-checkout.html, 1 -> __back__, 1 -> 01-landing.html
      # Checkout has html: nil (still valid target for Landing & Pricing!)
      assert graph.total_links == 7
      assert length(graph.edges) == 6
      assert graph.canvas_edge_count == 4
      assert length(graph.canvas_edges) == 4

      assert Enum.map(graph.edges, &{&1.from_screen, &1.to_screen, &1.target_kind, &1.count}) == [
               {"01-landing.html", "02-pricing.html", :screen, 2},
               {"01-landing.html", "03-checkout.html", :screen, 1},
               {"01-landing.html", "__back__", :back, 1},
               {"02-pricing.html", "03-checkout.html", :screen, 1},
               {"02-pricing.html", "__back__", :back, 1},
               {"02-pricing.html", "01-landing.html", :screen, 1}
             ]

      [landing_to_pricing | _] = graph.canvas_edges
      assert landing_to_pricing.from_id == "1:landing"
      assert landing_to_pricing.to_id == "2:pricing"
      assert landing_to_pricing.label == "See Pricing & Plans"

      assert length(graph.by_screen["01-landing.html"]) == 4
      assert length(graph.by_screen["02-pricing.html"]) == 3
      assert graph.by_screen["03-checkout.html"] == []
      assert length(graph.by_path["designs/app/screens/01-landing.html"]) == 4

      assert length(graph.broken_links) == 6
      assert Enum.all?(graph.broken_links, &(&1.from_screen == "01-landing.html"))
    end

    test "upgrades empty edge label from a subsequent duplicate hotspot with a label" do
      snapshots = [
        %{
          id: "1:a",
          html_path: "designs/x/screens/01-a.html",
          html: """
          <body>
            <div data-pg-link-screen="02-b.html"></div>
            <button data-pg-link-screen="02-b.html">Upgrade Now</button>
          </body>
          """
        },
        %{id: "2:b", html_path: "designs/x/screens/02-b.html", html: "<body></body>"}
      ]

      graph = FlowLinks.build_graph(snapshots)
      assert [%{count: 2, label: "Upgrade Now"}] = graph.canvas_edges
    end
  end

  describe "resolve_target/2,3" do
    test "resolves __back__, filenames, rootnames, and unique slugs while rejecting unsafe or self targets" do
      assert {:ok, :back} = FlowLinks.resolve_target("__back__", @screens)

      assert {:ok, {:screen, %{id: "2:pricing"}}} =
               FlowLinks.resolve_target("02-pricing.html", @screens)

      assert {:ok, {:screen, %{id: "2:pricing"}}} =
               FlowLinks.resolve_target("02-pricing", @screens)

      assert {:ok, {:screen, %{id: "3:checkout"}}} =
               FlowLinks.resolve_target("checkout", @screens)

      assert :error = FlowLinks.resolve_target("99-missing.html", @screens)
      assert :error = FlowLinks.resolve_target("javascript:alert(1)", @screens)
      assert :error = FlowLinks.resolve_target("https://evil.com", @screens)
      assert :error = FlowLinks.resolve_target("2:pricing", @screens)

      assert :error =
               FlowLinks.resolve_target("02-pricing.html", @screens,
                 from_screen: "02-pricing.html"
               )
    end
  end
end
