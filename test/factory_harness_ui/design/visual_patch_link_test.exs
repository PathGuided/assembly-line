defmodule FactoryHarnessUi.Design.VisualPatchLinkTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.VisualPatch
  alias FactoryHarnessUi.Design.HtmlScanner

  @screen_html """
  <!DOCTYPE html>
  <html lang="en">
  <head>
    <meta charset="utf-8">
    <title>Test</title>
    <style>.card { padding: 16px; }</style>
    <script>const x = "<div id='fake'>ignore</div>";</script>
  </head>
  <body class="bg-white">
    <header id="site-header" class="flex items-center px-6 py-4">
      <a id="nav-pricing" href="#pricing" class="text-sm font-medium">Pricing</a>
      <button id="cta-btn" class="px-4 py-2 bg-emerald-700 text-white">Start Free</button>
    </header>
    <main id="main-shell" class="p-6">
      <div id="hero-card" class="rounded-lg border p-4">
        <h2 id="hero-title" class="text-xl font-semibold">Hero</h2>
        <div id="hero-nested">
          <span id="deep-badge">New</span>
          <p id='single-quoted-id'>Details</p>
        </div>
      </div>
      <div id="bare-card">Bare clickable card</div>
      <div id="grab-card" class="cursor-grab p-2">Draggable card</div>
      <div id="prelinked" data-pg-link-screen='01-old.html' class="p-3">Already linked</div>
      <div id="bool-linked" data-pg-link-screen class="p-3">Boolean attr</div>
      <img id="thumb-img" src="thumb.png" alt="Thumb" />
    </main>
    <footer id="site-footer" class="p-4">Footer</footer>
  </body>
  </html>
  """

  describe ":set_link_target" do
    test "sets data-pg-link-screen and adds cursor-pointer on non-interactive elements (with or without class)" do
      ops = [
        %{
          id: "link-card",
          kind: :set_link_target,
          target: %{dom_id: "hero-card", tag: "div"},
          link_screen: "02-pricing.html"
        },
        %{
          id: "link-bare",
          kind: "set_link_target",
          target: %{dom_id: "bare-card", tag: "div"},
          link_screen: "__back__"
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@screen_html, ops)
      assert res.changed? == true
      assert res.unresolved == []
      assert length(res.applied) == 2

      # Preserves <!DOCTYPE>, <head>, comments, <script>, <style> byte-identically
      [orig_head, _] = String.split(@screen_html, "<body", parts: 2)
      [new_head, _] = String.split(res.html, "<body", parts: 2)
      assert new_head == orig_head

      assert res.html =~
               ~s(<div id="hero-card" class="rounded-lg border p-4 cursor-pointer" data-pg-link-screen="02-pricing.html">)

      assert res.html =~
               ~s(<div id="bare-card" class="cursor-pointer" data-pg-link-screen="__back__">Bare clickable card</div>)
    end

    test "does not add cursor-pointer to interactive tags, existing cursor-* classes, or when add_cursor_pointer?: false" do
      ops = [
        %{
          id: "link-a",
          kind: :set_link_target,
          target: %{dom_id: "nav-pricing", tag: "a"},
          link_screen: "02-pricing.html"
        },
        %{
          id: "link-btn",
          kind: :set_link_target,
          target: %{dom_id: "cta-btn", tag: "button"},
          link_screen: "03-checkout.html"
        },
        %{
          id: "link-grab",
          kind: :set_link_target,
          target: %{dom_id: "grab-card", tag: "div"},
          link_screen: "02-pricing.html"
        },
        %{
          id: "link-no-cursor",
          kind: :set_link_target,
          target: %{dom_id: "bare-card", tag: "div"},
          link_screen: "02-pricing.html",
          add_cursor_pointer?: false
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@screen_html, ops)
      assert res.unresolved == []

      assert res.html =~
               ~s(<a id="nav-pricing" href="#pricing" class="text-sm font-medium" data-pg-link-screen="02-pricing.html">)

      assert res.html =~
               ~s(<button id="cta-btn" class="px-4 py-2 bg-emerald-700 text-white" data-pg-link-screen="03-checkout.html">)

      assert res.html =~
               ~s(<div id="grab-card" class="cursor-grab p-2" data-pg-link-screen="02-pricing.html">)

      assert res.html =~
               ~s(<div id="bare-card" data-pg-link-screen="02-pricing.html">Bare clickable card</div>)
    end

    test "updates existing quoted or boolean attributes in place, supports void tags, and removes cleanly on nil/empty" do
      update_ops = [
        %{
          id: "upd-single-quote",
          kind: :set_link_target,
          target: %{dom_id: "prelinked", tag: "div"},
          link_screen: "03-checkout.html"
        },
        %{
          id: "upd-bool",
          kind: :set_link_target,
          target: %{dom_id: "bool-linked", tag: "div"},
          link_screen: "02-pricing.html"
        },
        %{
          id: "link-img",
          kind: :set_link_target,
          target: %{dom_id: "thumb-img", tag: "img"},
          link_screen: "02-pricing.html"
        }
      ]

      assert {:ok, updated} = VisualPatch.apply_ops(@screen_html, update_ops)
      assert updated.unresolved == []
      # Preserves single quotes on existing attribute!
      assert updated.html =~
               ~s(<div id="prelinked" data-pg-link-screen='03-checkout.html' class="p-3 cursor-pointer">)

      assert updated.html =~
               ~s(<div id="bool-linked" data-pg-link-screen="02-pricing.html" class="p-3 cursor-pointer">)

      assert updated.html =~
               ~s(<img id="thumb-img" src="thumb.png" alt="Thumb" class="cursor-pointer" data-pg-link-screen="02-pricing.html" />)

      # Removing with nil or "" removes cleanly; removing when already absent is a no-op
      remove_ops = [
        %{
          id: "rm-1",
          kind: :set_link_target,
          target: %{dom_id: "prelinked", tag: "div"},
          link_screen: nil
        },
        %{
          id: "rm-2",
          kind: :set_link_target,
          target: %{dom_id: "bool-linked", tag: "div"},
          link_screen: ""
        },
        %{
          id: "rm-noop",
          kind: :set_link_target,
          target: %{dom_id: "site-footer", tag: "footer"},
          link_screen: nil
        }
      ]

      assert {:ok, removed} = VisualPatch.apply_ops(updated.html, remove_ops)
      assert removed.unresolved == []
      assert removed.html =~ ~s(<div id="prelinked" class="p-3 cursor-pointer">)
      assert removed.html =~ ~s(<div id="bool-linked" class="p-3 cursor-pointer">)
      refute removed.html =~ "03-checkout.html"
    end

    test "refuses unsafe link targets and protected tags without mutating a single byte" do
      bad_targets = [
        "javascript:alert(1)",
        "https://evil.example/x",
        "../escape.html",
        "bad target.html",
        "bad\"quote.html",
        "2:pricing",
        123
      ]

      for bad <- bad_targets do
        op = %{
          id: "bad-link",
          kind: :set_link_target,
          target: %{dom_id: "cta-btn", tag: "button"},
          link_screen: bad
        }

        assert {:ok, res} = VisualPatch.apply_ops(@screen_html, [op])
        assert res.changed? == false
        assert res.html == @screen_html
        assert [%{id: "bad-link", reason: :invalid_link_target}] = res.unresolved
      end

      for tag <- ["html", "head", "body", "script", "style"] do
        op = %{
          id: "prot-#{tag}",
          kind: :set_link_target,
          target: %{tag: tag, selector: tag, body_path: if(tag == "body", do: [], else: nil)},
          link_screen: "02-pricing.html"
        }

        assert {:ok, res} = VisualPatch.apply_ops(@screen_html, [op])
        assert res.changed? == false
        assert res.html == @screen_html
        assert [%{reason: :protected_element}] = res.unresolved
      end
    end

    test "is strictly single-element (no sibling fan-out) and excluded from cross-screen batch apply" do
      op = %{
        id: "link-single",
        kind: :set_link_target,
        target: %{
          dom_id: "cta-btn",
          tag: "button",
          sibling_group: %{parent_body_path: [0], item_tag: "button", sibling_count: 2}
        },
        extra_targets: [%{dom_id: "nav-pricing", tag: "a"}],
        apply_to_siblings?: true,
        link_screen: "02-pricing.html"
      }

      classified = VisualPatch.classify_batch_ops([op])
      assert classified.eligible_count == 0
      assert classified.excluded_structural_count == 1
      assert [%{kind: :set_link_target}] = classified.structural

      assert {:ok, res} = VisualPatch.apply_ops(@screen_html, [op])
      assert res.unresolved == []

      assert res.html =~
               ~s(id="cta-btn" class="px-4 py-2 bg-emerald-700 text-white" data-pg-link-screen="02-pricing.html")

      refute res.html =~
               ~s(id="nav-pricing" href="#pricing" class="text-sm font-medium" data-pg-link-screen)
    end
  end

  describe "structural element ops (:duplicate_element, :delete_element, :move_element)" do
    test ":duplicate_element clones exact span after close_end and strips id on clone and all nested descendants" do
      op = %{
        id: "dup-hero",
        kind: :duplicate_element,
        target: %{dom_id: "hero-card", tag: "div"}
      }

      assert {:ok, res} = VisualPatch.apply_ops(@screen_html, [op])
      assert res.changed? == true
      assert res.unresolved == []
      assert [%{id: "dup-hero", kind: :duplicate, targets_updated: 1}] = res.applied

      assert {:ok, doc} = HtmlScanner.scan(res.html)
      # Original IDs exist exactly once — never duplicated on clone or any nested descendant!
      assert length(HtmlScanner.nodes_by_dom_id(doc, "hero-card")) == 1
      assert length(HtmlScanner.nodes_by_dom_id(doc, "hero-title")) == 1
      assert length(HtmlScanner.nodes_by_dom_id(doc, "hero-nested")) == 1
      assert length(HtmlScanner.nodes_by_dom_id(doc, "deep-badge")) == 1
      assert length(HtmlScanner.nodes_by_dom_id(doc, "single-quoted-id")) == 1

      # Clone immediately follows original hero-card with identical content and zero id attributes
      cloned = HtmlScanner.node_at_body_path(doc, [1, 1])
      assert cloned.tag == "div"
      assert cloned.dom_id == nil
      assert cloned.classes == ["rounded-lg", "border", "p-4"]

      cloned_html = HtmlScanner.outer_html(doc, cloned)
      refute cloned_html =~ ~r/\sid\s*=/i
      assert cloned_html =~ ">Hero</h2>"
      assert cloned_html =~ ">New</span>"
      assert cloned_html =~ "<p>Details</p>"
    end

    test ":delete_element removes targeted element cleanly and refuses deleting the sole root child of <body>" do
      # Deleting a non-sole body child succeeds
      assert {:ok, res} =
               VisualPatch.apply_ops(@screen_html, [
                 %{
                   id: "del-footer",
                   kind: :delete_element,
                   target: %{dom_id: "site-footer", tag: "footer"}
                 }
               ])

      assert res.changed? == true
      assert res.unresolved == []
      refute res.html =~ "site-footer"
      assert res.html =~ "site-header"

      # Sole root child of <body> (even alongside <script>/<style>) MUST be refused!
      sole_root_html = """
      <!DOCTYPE html>
      <html>
      <body>
        <script src="/assets/design_frame_bridge.js"></script>
        <main id="only-root"><h1>Only root</h1></main>
        <style>.x { color: red; }</style>
      </body>
      </html>
      """

      assert {:ok, refused} =
               VisualPatch.apply_ops(sole_root_html, [
                 %{
                   id: "del-only",
                   kind: :delete_element,
                   target: %{dom_id: "only-root", tag: "main"}
                 }
               ])

      assert refused.changed? == false
      assert refused.html == sole_root_html
      assert refused.applied == []

      assert [%{id: "del-only", kind: :delete, reason: :cannot_delete_only_root}] =
               refused.unresolved

      # Multi-selecting ALL root children of <body> MUST also be refused!
      two_roots_html = "<body><header id=\"h\">H</header><main id=\"m\">M</main></body>"

      assert {:ok, refused_all} =
               VisualPatch.apply_ops(two_roots_html, [
                 %{
                   id: "del-all-roots",
                   kind: :delete,
                   target: %{dom_id: "h", tag: "header"},
                   extra_targets: [%{dom_id: "m", tag: "main"}]
                 }
               ])

      assert refused_all.changed? == false
      assert refused_all.html == two_roots_html
      assert [%{reason: :cannot_delete_only_root}] = refused_all.unresolved

      # Sole root in an HTML fragment without <body> is also protected!
      fragment_html = ~s(<section id="frag-only"><p>Hi</p></section>)

      assert {:ok, refused_frag} =
               VisualPatch.apply_ops(fragment_html, [
                 %{
                   id: "del-frag",
                   kind: "delete_element",
                   target: %{dom_id: "frag-only", tag: "section"}
                 }
               ])

      assert refused_frag.changed? == false
      assert [%{reason: :cannot_delete_only_root}] = refused_frag.unresolved
    end

    test ":move_element swaps exact sibling spans up/down and refuses at boundaries and on protected tags" do
      # Move footer up (swaps with main-shell)
      assert {:ok, moved_up} =
               VisualPatch.apply_ops(@screen_html, [
                 %{
                   id: "mv-up",
                   kind: :move_element,
                   target: %{dom_id: "site-footer", tag: "footer"},
                   direction: :up
                 }
               ])

      assert moved_up.changed? == true
      assert moved_up.unresolved == []
      assert {:ok, doc1} = HtmlScanner.scan(moved_up.html)
      assert HtmlScanner.node_at_body_path(doc1, [0]).dom_id == "site-header"
      assert HtmlScanner.node_at_body_path(doc1, [1]).dom_id == "site-footer"
      assert HtmlScanner.node_at_body_path(doc1, [2]).dom_id == "main-shell"

      # Move header down (swaps with footer) using string kind/direction
      assert {:ok, moved_down} =
               VisualPatch.apply_ops(moved_up.html, [
                 %{
                   id: "mv-down",
                   kind: "move_element",
                   target: %{dom_id: "site-header", tag: "header"},
                   direction: "down"
                 }
               ])

      assert moved_down.changed? == true
      assert {:ok, doc2} = HtmlScanner.scan(moved_down.html)
      assert HtmlScanner.node_at_body_path(doc2, [0]).dom_id == "site-footer"
      assert HtmlScanner.node_at_body_path(doc2, [1]).dom_id == "site-header"

      # Boundary refusals: moving first child :up or last child :down
      assert {:ok, at_top} =
               VisualPatch.apply_ops(@screen_html, [
                 %{
                   id: "mv-top",
                   kind: :move_element,
                   target: %{dom_id: "site-header", tag: "header"},
                   direction: :up
                 }
               ])

      assert at_top.changed? == false
      assert [%{id: "mv-top", reason: :cannot_reorder}] = at_top.unresolved

      assert {:ok, at_bottom} =
               VisualPatch.apply_ops(@screen_html, [
                 %{
                   id: "mv-bot",
                   kind: :move_element,
                   target: %{dom_id: "site-footer", tag: "footer"},
                   direction: :down
                 }
               ])

      assert at_bottom.changed? == false
      assert [%{id: "mv-bot", reason: :cannot_reorder}] = at_bottom.unresolved

      # Protected tag refusal
      assert {:ok, prot} =
               VisualPatch.apply_ops(@screen_html, [
                 %{
                   id: "mv-body",
                   kind: :move_element,
                   target: %{tag: "body", body_path: []},
                   direction: :up
                 }
               ])

      assert prot.changed? == false
      assert [%{reason: :protected_element}] = prot.unresolved
    end

    test "chains duplicate_element, move_element, set_link_target, and delete_element cleanly" do
      ops = [
        %{id: "1", kind: :duplicate_element, target: %{dom_id: "bare-card", tag: "div"}},
        %{id: "2", kind: :move_element, target: %{body_path: [1, 2], tag: "div"}, direction: :up},
        %{
          id: "3",
          kind: :set_link_target,
          target: %{body_path: [1, 1], tag: "div"},
          link_screen: "02-pricing.html"
        },
        %{id: "4", kind: :delete_element, target: %{dom_id: "site-footer", tag: "footer"}}
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@screen_html, ops)
      assert res.changed? == true
      assert res.unresolved == []
      assert length(res.applied) == 4

      assert {:ok, doc} = HtmlScanner.scan(res.html)
      moved_clone = HtmlScanner.node_at_body_path(doc, [1, 1])
      assert moved_clone.dom_id == nil
      assert moved_clone.attr_map["data-pg-link-screen"].value == "02-pricing.html"
      assert "cursor-pointer" in moved_clone.classes
      refute res.html =~ "site-footer"
    end

    test "format_fallback_prompt includes human-readable labels for new failure reasons" do
      sole_html = "<body><main id=\"only\">Hi</main></body>"

      {:ok, res} =
        VisualPatch.apply_ops(sole_html, [
          %{id: "d1", kind: :delete_element, target: %{dom_id: "only", tag: "main"}},
          %{
            id: "l1",
            kind: :set_link_target,
            target: %{dom_id: "only", tag: "main"},
            link_screen: "javascript:alert(1)"
          }
        ])

      prompt =
        VisualPatch.format_fallback_prompt("designs/app/screens/01-home.html", res.unresolved)

      assert prompt =~ "cannot delete the sole root element in <body>"
      assert prompt =~ "invalid prototype link target"
    end
  end
end
