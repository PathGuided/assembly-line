defmodule FactoryHarnessUi.Design.VisualPatchTest do
  @moduledoc """
  Unit tests for the pure-Elixir HTML5 source-preserving byte-span scanner
  (`HtmlScanner`) and deterministic patch engine (`VisualPatch`).
  """

  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.VisualPatch
  alias FactoryHarnessUi.Design.HtmlScanner

  @full_prototype """
  <!DOCTYPE html>
  <html lang="en">
  <head>
    <meta charset="utf-8">
    <title>Pricing — PathGuided · Plans</title>
    <!-- Head comment with <div id="fake-head">fake</div> -->
    <link rel="stylesheet" href="../theme.css">
    <style type="text/tailwindcss">
      @theme {
        --color-brand: #196456;
      }
      .card > .badge { color: var(--color-brand); }
    </style>
    <script>
      const tpl = "<div id='runtime-only' class='p-4'>a < b && c > d</div>";
    </script>
  </head>
  <body class="bg-slate-50 text-slate-900">
    <script src="/assets/design_frame_bridge.js"></script>
    <!-- Top navigation comment -->
    <header id="top-nav" data-expr="a > b" class='flex items-center justify-between px-6 py-4 border-b border-slate-200'>
      <h1 id="page-title" class="text-2xl font-sans font-semibold text-left text-slate-900 md:text-4xl">Pricing — Start free</h1>
      <button id="cta-btn" data-testid="primary-cta" class="px-4 py-2 rounded-md bg-slate-900 hover:bg-slate-800 text-white text-sm font-medium border border-slate-700"><svg viewBox="0 0 16 16" class="size-4"><path d="M2 8h12" /></svg> Start trial</button>
    </header>
    <style>.inline-body-style > p { margin: 0; }</style>
    <main id="main-content" class="max-w-5xl mx-auto p-6">
      <section class="grid grid-cols-3 gap-4" id="pricing-grid">
        <article id="card-starter" class="card p-4 rounded-md bg-white border border-slate-200 shadow-sm">
          <h3 id="starter-title" class="text-lg font-bold text-slate-900">Starter</h3>
          <p class="text-sm text-slate-600 mt-2">For small teams</p>
        </article>
        <article id="card-pro" class="card p-4 rounded-md bg-white border border-slate-200 shadow-sm">
          <h3 id="pro-title" class="text-lg font-bold text-slate-900">Pro · Best value</h3>
          <p class="text-sm text-slate-600 mt-2">For growing teams</p>
        </article>
        <article id="card-enterprise" class="card p-4 rounded-md bg-white border border-slate-200 shadow-sm">
          <h3 id="ent-title" class="text-lg font-bold text-slate-900">Enterprise</h3>
          <p class="text-sm text-slate-600 mt-2">For organizations</p>
        </article>
      </section>
      <p id="mixed-para" class="mt-4">Hello <strong>bold</strong> world</p>
      <img id="hero-img" src="hero.png" alt="Preview" />
      <div id="unquoted-box" class=box>Plain box</div>
      <div id="no-class-box">Bare element</div>
    </main>
  </body>
  </html>
  """

  describe "HtmlScanner.scan/1" do
    test "indexes exact UTF-8 byte spans, excludes <script>/<style> from body_path, and ignores raw-text/comment tags" do
      assert {:ok, doc} = HtmlScanner.scan(@full_prototype)

      # Fake tags inside <script> and comments are never indexed as elements
      assert HtmlScanner.nodes_by_dom_id(doc, "runtime-only") == []
      assert HtmlScanner.nodes_by_dom_id(doc, "fake-head") == []

      # <script> and <style> inside <body> are excluded from body_path indices (1:1 with design_frame_bridge.js)
      header = HtmlScanner.node_at_body_path(doc, [0])
      assert header.tag == "header"
      assert header.dom_id == "top-nav"
      assert header.attr_map["data-expr"].value == "a > b"
      assert header.class_attr.quote == "'"

      main = HtmlScanner.node_at_body_path(doc, [1])
      assert main.tag == "main"
      assert main.dom_id == "main-content"

      # Nested path into repeated pricing cards
      pro_title = HtmlScanner.node_at_body_path(doc, [1, 0, 1, 0])
      assert pro_title.tag == "h3"
      assert pro_title.dom_id == "pro-title"
      assert HtmlScanner.inner_html(doc, pro_title) == "Pro · Best value"

      assert HtmlScanner.outer_html(doc, pro_title) ==
               ~s(<h3 id="pro-title" class="text-lg font-bold text-slate-900">Pro · Best value</h3>)

      # Void <img> and self-closing SVG <path /> do not swallow following siblings
      hero_img = HtmlScanner.node_at_body_path(doc, [1, 2])
      assert hero_img.tag == "img"
      assert hero_img.void? == true
      assert hero_img.close_start == hero_img.open_end

      unquoted = HtmlScanner.node_at_body_path(doc, [1, 3])
      assert unquoted.dom_id == "unquoted-box"
      assert unquoted.class_attr.quote == nil
      assert unquoted.classes == ["box"]

      # Button with inline <svg><path /></svg> retains exact SVG child + text segment
      [cta] = HtmlScanner.nodes_by_dom_id(doc, "cta-btn")
      assert length(cta.children) == 1
      [svg_id] = cta.children
      svg = Map.fetch!(doc.nodes, svg_id)
      assert svg.tag == "svg"
      assert length(svg.children) == 1
      [path_id] = svg.children
      path_node = Map.fetch!(doc.nodes, path_id)
      assert path_node.tag == "path"
      assert path_node.self_closing? == true
    end

    test "handles multi-byte UTF-8, raw-text <textarea>/<title>, abrupt comments, and implicit HTML5 closing" do
      html = """
      <!doctype html>
      <html>
      <head><title>A < B — 🚀</title></head>
      <body>
        <!--><!---><p>First — élan 🎉
        <div>
          <ul>
            <li>One
            <li>Two
          </ul>
          <textarea id="notes"><span>not a tag</span></textarea>
          <span id="after">OK</span></span>
        </div>
      </body>
      </html>
      """

      assert {:ok, doc} = HtmlScanner.scan(html)
      assert [notes] = HtmlScanner.nodes_by_dom_id(doc, "notes")
      assert notes.tag == "textarea"
      assert HtmlScanner.inner_html(doc, notes) == "<span>not a tag</span>"

      assert [after_span] = HtmlScanner.nodes_by_dom_id(doc, "after")
      assert HtmlScanner.outer_html(doc, after_span) == ~s(<span id="after">OK</span>)

      # Both implicitly closed <li> nodes are distinct siblings under <ul>
      ul = HtmlScanner.node_at_body_path(doc, [1, 0])
      assert ul.tag == "ul"
      assert length(ul.structural_children) == 2
    end

    test "rejects invalid UTF-8, NUL bytes, and oversized HTML" do
      assert {:error, :invalid_html} = HtmlScanner.scan(<<0xFF, 0xFE>>)
      assert {:error, :invalid_html} = HtmlScanner.scan("<div>\0</div>")
      assert {:error, :file_too_large} = HtmlScanner.scan(String.duplicate("a", 524_289))
    end
  end

  describe "byte-exact preservation" do
    test "preserves <!DOCTYPE>, <head>, comments, <script>, <style>, quotes, and untouched bytes verbatim" do
      ops = [
        %{
          id: "op-1",
          kind: :set_text,
          target: %{body_path: [0, 0], dom_id: "page-title", tag: "h1"},
          text: "Plans & Pricing <2026>"
        },
        %{
          id: "op-2",
          kind: :set_classes,
          target: %{body_path: [0], dom_id: "top-nav", tag: "header"},
          group: "padding_x",
          add_classes: ["px-8"]
        }
      ]

      assert {:ok, result} = VisualPatch.apply_ops(@full_prototype, ops)
      assert result.changed? == true
      assert length(result.applied) == 2
      assert result.unresolved == []

      # Everything from byte 0 through </head> and <script> is 100% byte-identical
      [orig_before_header, _] = String.split(@full_prototype, "<header", parts: 2)
      [new_before_header, _] = String.split(result.html, "<header", parts: 2)
      assert new_before_header == orig_before_header

      # Everything from <style>.inline-body-style onward is 100% byte-identical
      [_, orig_after_header] = String.split(@full_prototype, "</header>", parts: 2)
      [_, new_after_header] = String.split(result.html, "</header>", parts: 2)
      assert new_after_header == orig_after_header

      # Single quotes on header class attribute were preserved; text was HTML-escaped
      assert result.html =~
               ~s(class='flex items-center justify-between py-4 border-b border-slate-200 px-8')

      assert result.html =~ ">Plans &amp; Pricing &lt;2026&gt;</h1>"
    end
  end

  describe "set_text" do
    # mix test test/factory_harness_ui/design/visual_patch_test.exs --only visual_preimage
    @tag :visual_preimage
    test "defers a runtime text replacement that shares a path and tag with a static element" do
      html = "<body><p>Keep this</p></body>"

      op = %{
        kind: :set_text,
        target: %{body_path: [0], tag: "p"},
        original_text: "Runtime",
        text: "Edited"
      }

      assert {:ok, %{html: ^html, applied: [], unresolved: [_]}} =
               VisualPatch.apply_ops(html, [op])
    end

    # mix test test/factory_harness_ui/design/visual_patch_test.exs --only visual_size
    @tag :visual_size
    test "stops when an intermediate edit exceeds the scanner limit even if the next edit shrinks it" do
      html = "<body><p>a</p><div>" <> String.duplicate("b", 524_240) <> "</div></body>"

      ops = [
        %{kind: :set_text, target: %{body_path: [0], tag: "p"}, text: String.duplicate("x", 80)},
        %{kind: :delete, target: %{body_path: [1], tag: "div"}}
      ]

      assert {:error, :file_too_large} = VisualPatch.apply_ops(html, ops)
    end

    test "patches text beside an inline <svg> icon without altering the SVG bytes" do
      op = %{
        id: "t-icon",
        kind: :set_text,
        target: %{dom_id: "cta-btn", tag: "button", body_path: [0, 1]},
        text: "Book live demo"
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
      assert res.changed? == true
      assert res.unresolved == []

      assert res.html =~
               ~s(<svg viewBox="0 0 16 16" class="size-4"><path d="M2 8h12" /></svg> Book live demo</button>)
    end

    test "never fans out to siblings even when sibling_group and apply_to_siblings? are present" do
      op = %{
        id: "t-local",
        kind: :set_text,
        target: %{
          body_path: [1, 0, 1, 0],
          dom_id: "pro-title",
          tag: "h3",
          sibling_group: %{
            parent_body_path: [1, 0],
            parent_selector: "#pricing-grid",
            item_tag: "article",
            relative_path: [0],
            sibling_count: 3
          }
        },
        apply_to_siblings?: true,
        text: "Growth"
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
      assert res.changed? == true

      assert res.html =~
               ~s(<h3 id="starter-title" class="text-lg font-bold text-slate-900">Starter</h3>)

      assert res.html =~
               ~s(<h3 id="pro-title" class="text-lg font-bold text-slate-900">Growth</h3>)

      assert res.html =~
               ~s(<h3 id="ent-title" class="text-lg font-bold text-slate-900">Enterprise</h3>)
    end

    test "returns unresolved :complex_mixed_content for mixed inline HTML and :void_element for <img>" do
      ops = [
        %{
          id: "t-mixed",
          kind: :set_text,
          target: %{dom_id: "mixed-para", tag: "p"},
          text: "Flattened text"
        },
        %{
          id: "t-void",
          kind: :set_text,
          target: %{dom_id: "hero-img", tag: "img"},
          text: "No text"
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, ops)
      assert res.changed? == false
      assert res.html == @full_prototype
      assert res.applied == []

      assert [
               %{id: "t-mixed", reason: :complex_mixed_content},
               %{id: "t-void", reason: :void_element}
             ] =
               res.unresolved
    end
  end

  describe "set_classes and Tailwind v4 conflict stripping" do
    test "disambiguates text-* size vs alignment vs color, border-* width vs color, bg-* color vs image, and font-* family vs weight" do
      html = """
      <!doctype html><html><body>
        <div id="probe" class="text-sm/6 text-left text-slate-700 text-balance font-sans font-semibold leading-normal tracking-tight uppercase underline border border-slate-200 border-dashed border-t-4 rounded-md rounded-t-xl bg-slate-900 bg-cover bg-center shadow-md shadow-slate-900/10 opacity-90 p-4 md:p-8 hover:bg-slate-800 flex flex-col flex-nowrap justify-start items-start gap-4 mt-4 mb-2 ml-4">Probe</div>
      </body></html>
      """

      ops = [
        %{
          id: "c1",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "font_size",
          add_classes: ["text-xl"]
        },
        %{
          id: "c2",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "text_align",
          add_classes: ["text-center"]
        },
        %{
          id: "c3",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "text_color",
          add_classes: ["text-emerald-600"]
        },
        %{
          id: "c4",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "font_family",
          add_classes: ["font-mono"]
        },
        %{
          id: "c5",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "font_weight",
          add_classes: ["font-bold"]
        },
        %{
          id: "c6",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "leading",
          add_classes: ["leading-relaxed"]
        },
        %{
          id: "c7",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "tracking",
          add_classes: ["tracking-wide"]
        },
        %{
          id: "c8",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "text_transform",
          add_classes: ["normal-case"]
        },
        %{
          id: "c9",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "text_decoration",
          add_classes: ["line-through"]
        },
        %{
          id: "c10",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "border_width",
          add_classes: ["border-2"]
        },
        %{
          id: "c11",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "border_color",
          add_classes: ["border-emerald-500"]
        },
        %{
          id: "c12",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "radius",
          add_classes: ["rounded-2xl"]
        },
        %{
          id: "c13",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "bg_color",
          add_classes: ["bg-emerald-600"]
        },
        %{
          id: "c14",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "shadow",
          add_classes: ["shadow-lg"]
        },
        %{
          id: "c15",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "opacity",
          add_classes: ["opacity-75"]
        },
        %{
          id: "c16",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "padding",
          add_classes: ["p-6"]
        },
        %{
          id: "c17",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "margin_x",
          add_classes: ["mx-auto"]
        },
        %{
          id: "c18",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "gap",
          add_classes: ["gap-8"]
        },
        %{
          id: "c19",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "display",
          add_classes: ["flex", "flex-row"]
        },
        %{
          id: "c20",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "flex_wrap",
          add_classes: ["flex-wrap"]
        },
        %{
          id: "c21",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "justify",
          add_classes: ["justify-between"]
        },
        %{
          id: "c22",
          kind: :set_classes,
          target: %{dom_id: "probe", tag: "div"},
          group: "align",
          add_classes: ["items-center"]
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(html, ops)
      assert res.unresolved == []
      assert {:ok, doc} = HtmlScanner.scan(res.html)
      [probe] = HtmlScanner.nodes_by_dom_id(doc, "probe")
      classes = MapSet.new(probe.classes)

      # New tokens present
      for expected <- ~w(
        text-xl text-center text-emerald-600 font-mono font-bold leading-relaxed
        tracking-wide normal-case line-through border-2 border-emerald-500 rounded-2xl
        bg-emerald-600 shadow-lg opacity-75 p-6 mx-auto gap-8 flex flex-row flex-wrap
        justify-between items-center
      ) do
        assert MapSet.member?(classes, expected),
               "expected #{expected} in #{inspect(probe.classes)}"
      end

      # Conflicting old tokens stripped
      for stripped <- ~w(
        text-sm/6 text-left text-slate-700 font-sans font-semibold leading-normal
        tracking-tight uppercase underline border border-slate-200 rounded-md
        bg-slate-900 shadow-md opacity-90 p-4 ml-4 gap-4 flex-col flex-nowrap
        justify-start items-start
      ) do
        refute MapSet.member?(classes, stripped),
               "expected #{stripped} stripped from #{inspect(probe.classes)}"
      end

      # Non-conflicting & variant-prefixed tokens preserved!
      for kept <- ~w(
        text-balance border-dashed border-t-4 rounded-t-xl bg-cover bg-center
        shadow-slate-900/10 md:p-8 hover:bg-slate-800 mt-4 mb-2
      ) do
        assert MapSet.member?(classes, kept),
               "expected #{kept} preserved in #{inspect(probe.classes)}"
      end
    end

    test "adds class attribute to elements without one, quotes unquoted class, and strips empty class cleanly" do
      ops = [
        %{
          id: "a1",
          kind: :set_classes,
          target: %{dom_id: "no-class-box", tag: "div"},
          add_classes: ["p-4", "rounded-lg"]
        },
        %{
          id: "a2",
          kind: :set_classes,
          target: %{dom_id: "hero-img", tag: "img"},
          add_classes: ["rounded-xl"]
        },
        %{
          id: "a3",
          kind: :set_classes,
          target: %{dom_id: "unquoted-box", tag: "div"},
          add_classes: ["p-2"]
        },
        %{
          id: "a4",
          kind: :set_classes,
          target: %{dom_id: "no-class-box", tag: "div"},
          remove_classes: ["p-4", "rounded-lg"]
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, ops)
      assert res.unresolved == []
      assert res.html =~ ~s(<img id="hero-img" src="hero.png" alt="Preview" class="rounded-xl" />)
      assert res.html =~ ~s(<div id="unquoted-box" class="box p-2">Plain box</div>)
      assert res.html =~ ~s(<div id="no-class-box">Bare element</div>)
    end

    test "handles group clearing, padding axis hierarchy, display flex-to-block cleanup, and no-op changed?: false" do
      html = """
      <DIV ID="panel" CLASS="flex flex-col px-4 pl-2 pr-4 py-3 bg-slate-900 bg-cover hover:bg-slate-800 uppercase">
        <span class="dot"></span> Ready
      </DIV>
      """

      ops = [
        # Clear bg_color group with empty add_classes (keeps bg-cover & hover:bg-slate-800)
        %{
          id: "g1",
          kind: :set_classes,
          target: %{dom_id: "panel", tag: "div"},
          group: "bg_color",
          add_classes: []
        },
        # Explicit remove_classes
        %{
          id: "g2",
          kind: :set_classes,
          target: %{dom_id: "panel", tag: "div"},
          remove_classes: ["uppercase"]
        },
        # Switch flex flex-col -> block (strips flex AND stale flex-col)
        %{
          id: "g3",
          kind: :set_classes,
          target: %{dom_id: "panel", tag: "div"},
          group: "display",
          add_classes: ["block"]
        },
        # Set px-6 (strips px-4, pl-2, pr-4; keeps py-3)
        %{
          id: "g4",
          kind: :set_classes,
          target: %{dom_id: "panel", tag: "div"},
          group: "padding_x",
          add_classes: ["px-6"]
        },
        # Text beside empty icon <span>
        %{id: "g5", kind: :set_text, target: %{dom_id: "panel", tag: "div"}, text: "Live now"}
      ]

      assert {:ok, res} = VisualPatch.apply_ops(html, ops)
      assert res.changed? == true
      assert res.unresolved == []

      assert {:ok, doc} = HtmlScanner.scan(res.html)
      [panel] = HtmlScanner.nodes_by_dom_id(doc, "panel")

      assert MapSet.new(panel.classes) ==
               MapSet.new(~w(py-3 bg-cover hover:bg-slate-800 block px-6))

      assert res.html =~ ~s(<span class="dot"></span> Live now)

      # Reapplying exact same class and text is a clean no-op with changed?: false
      noop_ops = [
        %{
          id: "n1",
          kind: :set_classes,
          target: %{dom_id: "panel", tag: "div"},
          group: "padding_x",
          add_classes: ["px-6"]
        },
        %{id: "n2", kind: :set_text, target: %{dom_id: "panel", tag: "div"}, text: "Live now"}
      ]

      assert {:ok, noop} = VisualPatch.apply_ops(res.html, noop_ops)
      assert noop.changed? == false
      assert noop.html == res.html
      assert noop.unresolved == []
    end

    test "fans out styles to all repeated linked siblings and respects apply_to_siblings?: false opt-out" do
      sibling_group = %{
        parent_body_path: [1, 0],
        parent_selector: "#pricing-grid",
        item_tag: "article",
        relative_path: [],
        sibling_count: 3
      }

      fan_out_op = %{
        id: "sib-1",
        kind: :set_classes,
        target: %{
          body_path: [1, 0, 0],
          dom_id: "card-starter",
          tag: "article",
          sibling_group: sibling_group
        },
        group: "radius",
        add_classes: ["rounded-2xl"],
        apply_to_siblings?: true
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [fan_out_op])
      assert res.unresolved == []
      assert [%{targets_updated: 3}] = res.applied
      assert {:ok, doc} = HtmlScanner.scan(res.html)

      for id <- ["card-starter", "card-pro", "card-enterprise"] do
        [card] = HtmlScanner.nodes_by_dom_id(doc, id)
        assert "rounded-2xl" in card.classes
        refute "rounded-md" in card.classes
      end

      # Nested relative_path: [0] fans out to all 3 <h3> titles inside the cards
      nested_fan_out = %{
        id: "sib-2",
        kind: :set_classes,
        target: %{
          body_path: [1, 0, 1, 0],
          dom_id: "pro-title",
          tag: "h3",
          sibling_group: %{sibling_group | relative_path: [0]}
        },
        group: "text_color",
        add_classes: ["text-emerald-700"],
        apply_to_siblings?: true
      }

      assert {:ok, res2} = VisualPatch.apply_ops(res.html, [nested_fan_out])
      assert [%{targets_updated: 3}] = res2.applied
      assert {:ok, doc2} = HtmlScanner.scan(res2.html)

      for id <- ["starter-title", "pro-title", "ent-title"] do
        [h3] = HtmlScanner.nodes_by_dom_id(doc2, id)
        assert "text-emerald-700" in h3.classes
        refute "text-slate-900" in h3.classes
      end

      # "This only" opt-out touches ONLY the clicked card
      single_only_op = %{
        id: "sib-3",
        kind: :set_classes,
        target: %{
          body_path: [1, 0, 1],
          dom_id: "card-pro",
          tag: "article",
          sibling_group: sibling_group
        },
        group: "bg_color",
        add_classes: ["bg-emerald-50"],
        apply_to_siblings?: false
      }

      assert {:ok, res3} = VisualPatch.apply_ops(res2.html, [single_only_op])
      assert [%{targets_updated: 1}] = res3.applied
      assert {:ok, doc3} = HtmlScanner.scan(res3.html)
      assert "bg-emerald-50" in hd(HtmlScanner.nodes_by_dom_id(doc3, "card-pro")).classes
      assert "bg-white" in hd(HtmlScanner.nodes_by_dom_id(doc3, "card-starter")).classes
      assert "bg-white" in hd(HtmlScanner.nodes_by_dom_id(doc3, "card-enterprise")).classes
    end

    test "applies Shift+Click extra_targets multi-select and isolates missing runtime targets" do
      op = %{
        id: "multi-1",
        kind: :set_classes,
        target: %{dom_id: "card-starter", tag: "article"},
        extra_targets: [
          %{dom_id: "card-enterprise", tag: "article"},
          %{dom_id: "runtime-injected-card", tag: "article", selector: "#runtime-injected-card"}
        ],
        group: "shadow",
        add_classes: ["shadow-lg"]
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
      assert res.changed? == true
      assert [%{id: "multi-1", targets_updated: 2}] = res.applied
      assert [%{reason: :target_not_found}] = res.unresolved

      assert {:ok, doc} = HtmlScanner.scan(res.html)
      assert "shadow-lg" in hd(HtmlScanner.nodes_by_dom_id(doc, "card-starter")).classes
      assert "shadow-sm" in hd(HtmlScanner.nodes_by_dom_id(doc, "card-pro")).classes
      assert "shadow-lg" in hd(HtmlScanner.nodes_by_dom_id(doc, "card-enterprise")).classes
    end

    test "returns :sibling_mismatch when runtime sibling_count disagrees with static HTML" do
      op = %{
        id: "sib-mismatch",
        kind: :set_classes,
        target: %{
          body_path: [1, 0, 0],
          dom_id: "card-starter",
          tag: "article",
          sibling_group: %{
            parent_body_path: [1, 0],
            parent_selector: "#pricing-grid",
            item_tag: "article",
            relative_path: [],
            sibling_count: 5
          }
        },
        group: "radius",
        add_classes: ["rounded-2xl"],
        apply_to_siblings?: true
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
      assert res.changed? == false
      assert [%{id: "sib-mismatch", reason: :sibling_mismatch}] = res.unresolved
    end
  end

  describe "set_visibility, duplicate, reorder, and delete" do
    test "set_visibility toggles hidden without stripping flex/grid display utilities" do
      hide_op = %{
        id: "v1",
        kind: :set_visibility,
        target: %{dom_id: "top-nav", tag: "header"},
        hidden?: true
      }

      assert {:ok, res1} = VisualPatch.apply_ops(@full_prototype, [hide_op])
      assert {:ok, doc1} = HtmlScanner.scan(res1.html)
      [nav1] = HtmlScanner.nodes_by_dom_id(doc1, "top-nav")
      assert "hidden" in nav1.classes
      assert "flex" in nav1.classes

      show_op = %{hide_op | id: "v2", hidden?: false}
      assert {:ok, res2} = VisualPatch.apply_ops(res1.html, [show_op])
      assert res2.html == @full_prototype
    end

    test "duplicate clones exact outer span with indentation and strips literal id on clone and descendants" do
      op = %{
        id: "dup-1",
        kind: :duplicate,
        target: %{dom_id: "card-starter", tag: "article"}
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
      assert res.changed? == true
      assert res.unresolved == []
      assert {:ok, doc} = HtmlScanner.scan(res.html)

      # Original ids remain unique (count == 1), while pricing-grid now has 4 <article> children
      assert length(HtmlScanner.nodes_by_dom_id(doc, "card-starter")) == 1
      assert length(HtmlScanner.nodes_by_dom_id(doc, "starter-title")) == 1

      [grid] = HtmlScanner.nodes_by_dom_id(doc, "pricing-grid")
      assert length(grid.structural_children) == 4

      cloned = HtmlScanner.node_at_body_path(doc, [1, 0, 1])
      assert cloned.tag == "article"
      assert cloned.dom_id == nil
      cloned_h3 = HtmlScanner.node_at_body_path(doc, [1, 0, 1, 0])
      assert cloned_h3.tag == "h3"
      assert cloned_h3.dom_id == nil
      assert HtmlScanner.inner_html(doc, cloned_h3) == "Starter"

      # Inline duplicate does not inject unwanted newlines; CRLF files preserve CRLF
      inline_html = "<p><span id=\"a\">One</span><span>Two</span></p>"

      assert {:ok, inline_res} =
               VisualPatch.apply_ops(inline_html, [
                 %{id: "di", kind: :duplicate, target: %{dom_id: "a"}}
               ])

      assert inline_res.html == "<p><span id=\"a\">One</span><span>One</span><span>Two</span></p>"

      crlf_html = "<div>\r\n  <p id=\"p1\">First</p>\r\n</div>\r\n"

      assert {:ok, crlf_res} =
               VisualPatch.apply_ops(crlf_html, [
                 %{id: "dc", kind: :duplicate, target: %{dom_id: "p1"}}
               ])

      assert crlf_res.html == "<div>\r\n  <p id=\"p1\">First</p>\r\n  <p>First</p>\r\n</div>\r\n"
    end

    test "reorder swaps siblings cleanly for :up, :down, and to_index, and refuses out-of-bounds" do
      move_up = %{
        id: "r1",
        kind: :reorder,
        target: %{dom_id: "card-pro", tag: "article"},
        direction: :up
      }

      assert {:ok, res1} = VisualPatch.apply_ops(@full_prototype, [move_up])
      assert {:ok, doc1} = HtmlScanner.scan(res1.html)
      assert HtmlScanner.node_at_body_path(doc1, [1, 0, 0]).dom_id == "card-pro"
      assert HtmlScanner.node_at_body_path(doc1, [1, 0, 1]).dom_id == "card-starter"
      assert HtmlScanner.node_at_body_path(doc1, [1, 0, 2]).dom_id == "card-enterprise"

      # Out of bounds (:up on index 0) returns clean unresolved :cannot_reorder
      oob = %{
        id: "r2",
        kind: :reorder,
        target: %{dom_id: "card-pro", tag: "article"},
        direction: :up
      }

      assert {:ok, res2} = VisualPatch.apply_ops(res1.html, [oob])
      assert res2.changed? == false
      assert [%{id: "r2", reason: :cannot_reorder}] = res2.unresolved

      # Non-adjacent to_index moves card-pro back to index 2
      move_to = %{
        id: "r3",
        kind: :reorder,
        target: %{dom_id: "card-pro", tag: "article"},
        to_index: 2
      }

      assert {:ok, res3} = VisualPatch.apply_ops(res1.html, [move_to])
      assert {:ok, doc3} = HtmlScanner.scan(res3.html)
      assert HtmlScanner.node_at_body_path(doc3, [1, 0, 0]).dom_id == "card-starter"
      assert HtmlScanner.node_at_body_path(doc3, [1, 0, 1]).dom_id == "card-enterprise"
      assert HtmlScanner.node_at_body_path(doc3, [1, 0, 2]).dom_id == "card-pro"
    end

    test "delete removes outer span with clean line whitespace and handles nested ancestor/descendant multi-select" do
      op = %{
        id: "del-1",
        kind: :delete,
        target: %{dom_id: "card-pro", tag: "article"},
        extra_targets: [%{dom_id: "pro-title", tag: "h3"}]
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
      assert res.changed? == true
      assert res.unresolved == []
      refute res.html =~ "card-pro"
      refute res.html =~ "Pro · Best value"
      # No blank line left between card-starter and card-enterprise
      assert res.html =~ "</article>\n      <article id=\"card-enterprise\""
    end
  end

  describe "multi-op composition and re-scanning" do
    test "chains duplicate -> set_text on clone -> sibling set_classes -> reorder -> delete" do
      ops = [
        # 1. Duplicate Starter (now 4 cards: Starter, Clone, Pro, Enterprise)
        %{
          "id" => "m1",
          "kind" => "duplicate",
          "target" => %{"dom_id" => "card-starter", "tag" => "article"}
        },
        # 2. Rename the clone at body_path [1, 0, 1, 0]
        %{
          "id" => "m2",
          "kind" => "set_text",
          "target" => %{"body_path" => [1, 0, 1, 0], "tag" => "h3"},
          "text" => "Team"
        },
        # 3. Update padding across all 4 cards via sibling_group
        %{
          "id" => "m3",
          "kind" => "set_classes",
          "target" => %{
            "body_path" => [1, 0, 1],
            "tag" => "article",
            "sibling_group" => %{
              "parent_body_path" => [1, 0],
              "item_tag" => "article",
              "relative_path" => [],
              "sibling_count" => 4
            }
          },
          "group" => "padding",
          "add_classes" => ["p-6"],
          "apply_to_siblings?" => true
        },
        # 4. Move Team down below Pro
        %{
          "id" => "m4",
          "kind" => "reorder",
          "target" => %{"body_path" => [1, 0, 1], "tag" => "article"},
          "direction" => "down"
        },
        # 5. Delete Enterprise
        %{
          "id" => "m5",
          "kind" => "delete",
          "target" => %{"dom_id" => "card-enterprise", "tag" => "article"}
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, ops)
      assert res.changed? == true
      assert res.unresolved == []
      assert length(res.applied) == 5

      assert {:ok, doc} = HtmlScanner.scan(res.html)
      [grid] = HtmlScanner.nodes_by_dom_id(doc, "pricing-grid")
      assert length(grid.structural_children) == 3

      titles =
        for idx <- 0..2 do
          h3 = HtmlScanner.node_at_body_path(doc, [1, 0, idx, 0])
          HtmlScanner.inner_html(doc, h3)
        end

      assert titles == ["Starter", "Pro · Best value", "Team"]

      for idx <- 0..2 do
        card = HtmlScanner.node_at_body_path(doc, [1, 0, idx])
        assert "p-6" in card.classes
        refute "p-4" in card.classes
      end
    end
  end

  describe "security validation, protected refusals, and fallback formatting" do
    test "rejects malicious/invalid class tokens without mutating HTML" do
      bad_tokens = [
        ~s{p-4" onclick="alert(1)},
        "p-4 bg-red-500",
        "<script>",
        "",
        String.duplicate("a", 65),
        "p-4;color:red",
        "bg-[url(test)]",
        "p-[2"
      ]

      for bad <- bad_tokens do
        refute VisualPatch.valid_class_token?(bad)

        op = %{
          id: "bad-tok",
          kind: :set_classes,
          target: %{dom_id: "card-starter", tag: "article"},
          add_classes: [bad]
        }

        assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
        assert res.changed? == false
        assert res.html == @full_prototype
        assert [%{reason: :invalid_class_token}] = res.unresolved
      end

      too_many_tokens = %{
        id: "too-many",
        kind: :set_classes,
        target: %{dom_id: "card-starter", tag: "article"},
        add_classes: Enum.map(1..17, &"p-#{&1}")
      }

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [too_many_tokens])
      assert res.changed? == false
      assert [%{reason: :invalid_class_token}] = res.unresolved
    end

    test "refuses protected elements (html, head, body, script, style) across all ops" do
      for tag <- ["html", "head", "body", "script", "style"] do
        for kind <- [:set_text, :set_classes, :set_visibility, :duplicate, :reorder, :delete] do
          op = %{
            id: "prot-#{tag}-#{kind}",
            kind: kind,
            target: %{tag: tag, selector: tag, body_path: if(tag == "body", do: [], else: nil)},
            text: "hacked",
            add_classes: ["p-4"],
            hidden?: true,
            direction: :up
          }

          assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, [op])
          assert res.changed? == false
          assert res.html == @full_prototype
          assert [%{reason: :protected_element}] = res.unresolved
        end
      end

      # Elements inside <head> (even with a literal id) are refused as :protected_element
      head_html =
        "<!doctype html><html><head><meta id=\"head-meta\" name=\"x\"></head><body><p>Body</p></body></html>"

      assert {:ok, head_res} =
               VisualPatch.apply_ops(head_html, [
                 %{id: "h1", kind: :delete, target: %{dom_id: "head-meta", tag: "meta"}}
               ])

      assert head_res.changed? == false
      assert [%{id: "h1", reason: :protected_element}] = head_res.unresolved
    end

    test "rejects > 64 ops and resolves CSS selector fallback without guessing runtime-injected nodes" do
      too_many_ops =
        Enum.map(
          1..65,
          &%{
            id: "o#{&1}",
            kind: :set_visibility,
            target: %{dom_id: "card-starter"},
            hidden?: true
          }
        )

      assert {:error, :too_many_ops} = VisualPatch.apply_ops(@full_prototype, too_many_ops)

      # Strategy 3 CSS selector resolution (attribute selector + :nth-of-type chain)
      selector_ops = [
        %{
          id: "sel-1",
          kind: :set_classes,
          target: %{selector: ~s(button[data-testid="primary-cta"]), tag: "button"},
          group: "bg_color",
          add_classes: ["bg-emerald-600"]
        },
        %{
          id: "sel-2",
          kind: :set_text,
          target: %{selector: "#pricing-grid > article.card:nth-of-type(3) > p", tag: "p"},
          text: "For large enterprises"
        },
        # Runtime-injected node with literal dom_id absent from static HTML must NOT hijack body_path [0, 0]!
        %{
          id: "rt-1",
          kind: :set_text,
          target: %{
            dom_id: "dynamic-toast",
            body_path: [0, 0],
            selector: "#dynamic-toast",
            tag: "h1"
          },
          text: "Updated toast"
        },
        # Ambiguous selector matching all 3 cards
        %{
          id: "amb-1",
          kind: :set_classes,
          target: %{selector: "article.card", tag: "article"},
          add_classes: ["p-8"]
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@full_prototype, selector_ops)
      assert res.changed? == true
      assert length(res.applied) == 2
      assert res.html =~ "bg-emerald-600"
      assert res.html =~ "For large enterprises"
      # Original <h1> at [0, 0] was NOT corrupted by the missing runtime dom_id!
      assert res.html =~ "Pricing — Start free"

      assert [
               %{id: "rt-1", reason: :target_not_found},
               %{id: "amb-1", reason: :ambiguous_target}
             ] = res.unresolved

      prompt =
        VisualPatch.format_fallback_prompt(
          "designs/pay/screens/01-pricing.html",
          res.unresolved,
          String.duplicate("a", 64)
        )

      assert prompt =~ "Selected screen: designs/pay/screens/01-pricing.html"
      assert prompt =~ String.duplicate("a", 64)
      assert prompt =~ "2 visual edit changes"
      assert prompt =~ "#dynamic-toast"
      assert prompt =~ "Updated toast"
      assert prompt =~ "article.card"
      assert prompt =~ "add: p-8"
    end
  end
end
