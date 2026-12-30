defmodule FactoryHarnessUi.Design.VisualPatchTailwindTest do
  @moduledoc """
  Unit tests for pure Tailwind v4 and component operations in
  `FactoryHarnessUi.Design.VisualPatch`:

    * `valid_tailwind_class?/1`
    * `group_classes/1`
    * `:add_class`, `:remove_class`, `:swap_class` (single, multi, sibling, batch)
    * `:insert_component` (`:append`, `:prepend`, `:after`, sanitization, tag & size guards)
    * `:snap_screen_to_theme` (injectable `:snap_fn` seam)
  """

  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.VisualPatch

  @sample_html """
  <!DOCTYPE html>
  <html lang="en">
  <head>
    <meta charset="utf-8">
    <title>Tailwind Test</title>
    <style type="text/tailwindcss">
      @theme { --color-ink: #1a2026; --color-accent: #196456; }
    </style>
    <script>const x = "<div class='p-[99px]'>ignore</div>";</script>
  </head>
  <body class="bg-white text-ink">
    <main id="root" class="flex flex-col gap-4 p-6">
      <section id="cards" class="grid grid-cols-2 gap-4">
        <article id="card-1" class="card p-[17px] bg-[#1c1a17] text-white rounded-xl hover:bg-accent">
          <h3 class="text-lg font-semibold">Starter</h3>
          <p class="text-sm mt-2">For small teams</p>
        </article>
        <article id="card-2" class="card p-[17px] bg-[#1c1a17] text-white rounded-xl hover:bg-accent">
          <h3 class="text-lg font-semibold">Pro</h3>
          <p class="text-sm mt-2">For growing teams</p>
        </article>
      </section>
      <img id="hero-img" src="hero.png" alt="Hero" />
      <svg id="brand-svg" viewBox="0 0 16 16"><path d="M2 8h12" /></svg>
      <textarea id="notes-input">Notes</textarea>
      <div id="bare-box">Bare</div>
    </main>
  </body>
  </html>
  """

  describe "valid_tailwind_class?/1" do
    test "admits valid Tailwind v4 utilities, variants, modifiers, negatives, and arbitrary values" do
      valid_tokens = [
        "flex",
        "px-4",
        "-mt-2",
        "bg-accent/80",
        "!mt-0",
        "mt-0!",
        "hover:bg-accent",
        "focus-visible:ring-2",
        "dark:bg-slate-900",
        "sm:flex",
        "2xl:grid-cols-4",
        "group-hover:opacity-100",
        "aria-pressed:bg-panel-2",
        "data-[state=open]:bg-accent",
        "bg-[#196456]",
        "p-[16px]",
        "bg-(--color-surface)",
        "text-sm/6",
        "@container"
      ]

      for token <- valid_tokens do
        assert VisualPatch.valid_tailwind_class?(token),
               "expected #{inspect(token)} to be a valid Tailwind class"
      end
    end

    test "rejects whitespace, quotes, HTML/CSS metacharacters, dangerous schemes, empty, and oversized tokens" do
      invalid_tokens = [
        "",
        nil,
        123,
        "px-4 py-2",
        "px-4\tpy-2",
        "px-4\npy-2",
        ~s(bg-"red"),
        "bg-'red'",
        "<script>",
        "a>b",
        "p-4;color:red",
        "p-{4}",
        "p-4\\n",
        "javascript:alert(1)",
        "JAVASCRIPT:void(0)",
        "bg-[url(https://evil.test)]",
        "bg-[URL(x)]",
        "hover:",
        ":flex",
        "bg-[#123",
        "bg-#123]",
        "p-4\0",
        <<0xFF, 0xFE>>,
        String.duplicate("a", 65)
      ]

      for token <- invalid_tokens do
        refute VisualPatch.valid_tailwind_class?(token),
               "expected #{inspect(token)} to be rejected"
      end

      assert VisualPatch.valid_tailwind_class?(String.duplicate("a", 64))
    end
  end

  describe "group_classes/1" do
    test "partitions classes into the 5 canonical groups in fixed order" do
      classes = [
        "flex",
        "items-center",
        "w-full",
        "relative",
        "p-4",
        "-mt-2",
        "gap-3",
        "space-y-2",
        "font-semibold",
        "text-lg",
        "text-center",
        "leading-tight",
        "uppercase",
        "truncate",
        "tabular-nums",
        "bg-panel-2",
        "text-ink",
        "border",
        "border-panel-border",
        "rounded-xl",
        "shadow-sm",
        "opacity-90",
        "custom-card",
        "hover:bg-accent",
        "focus-visible:ring-2",
        "dark:text-white",
        "md:grid-cols-3",
        "data-[state=open]:block"
      ]

      groups = VisualPatch.group_classes(classes)

      assert [
               {:layout, "Layout", layout},
               {:spacing, "Spacing", spacing},
               {:type, "Type", type},
               {:surface, "Surface", surface},
               {:state_responsive, "State & Responsive", state_resp}
             ] = groups

      assert layout == ["flex", "items-center", "w-full", "relative"]
      assert spacing == ["p-4", "-mt-2", "gap-3", "space-y-2"]

      assert type == [
               "font-semibold",
               "text-lg",
               "text-center",
               "leading-tight",
               "uppercase",
               "truncate",
               "tabular-nums"
             ]

      assert surface == [
               "bg-panel-2",
               "text-ink",
               "border",
               "border-panel-border",
               "rounded-xl",
               "shadow-sm",
               "opacity-90",
               "custom-card"
             ]

      assert state_resp == [
               "hover:bg-accent",
               "focus-visible:ring-2",
               "dark:text-white",
               "md:grid-cols-3",
               "data-[state=open]:block"
             ]
    end

    test "accepts space-separated strings and deduplicates tokens" do
      groups = VisualPatch.group_classes("flex p-4 flex hover:bg-accent p-4")

      assert [
               {:layout, "Layout", ["flex"]},
               {:spacing, "Spacing", ["p-4"]},
               {:type, "Type", []},
               {:surface, "Surface", []},
               {:state_responsive, "State & Responsive", ["hover:bg-accent"]}
             ] = groups
    end
  end

  describe ":add_class, :remove_class, and :swap_class" do
    test "applies :add_class, :remove_class, and :swap_class deterministically while keeping <head>/<script>/<style> byte-identical" do
      [head_before, _] = String.split(@sample_html, "<body", parts: 2)

      ops = [
        %{
          id: "op-1",
          kind: :add_class,
          target: %{dom_id: "bare-box", tag: "div"},
          class: "data-[state=open]:bg-accent"
        },
        %{
          id: "op-2",
          kind: :add_class,
          target: %{dom_id: "card-1", tag: "article"},
          class: "focus-visible:ring-2"
        },
        %{
          id: "op-3",
          kind: :remove_class,
          target: %{dom_id: "card-1", tag: "article"},
          class: "p-[17px]"
        },
        %{
          id: "op-4",
          kind: :swap_class,
          target: %{dom_id: "card-1", tag: "article"},
          from: "bg-[#1c1a17]",
          to: "bg-ink"
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@sample_html, ops)
      assert res.changed? == true
      assert res.unresolved == []
      assert length(res.applied) == 4

      [head_after, _] = String.split(res.html, "<body", parts: 2)
      assert head_after == head_before

      assert res.html =~ ~s(<div id="bare-box" class="data-[state=open]:bg-accent">Bare</div>)

      assert res.html =~
               ~s(<article id="card-1" class="card bg-ink text-white rounded-xl hover:bg-accent focus-visible:ring-2">)
    end

    test "removing the last class drops class attribute cleanly; swap_class deduplicates when target class already exists" do
      html =
        ~s(<html><body><div id="a" class="only">A</div><div id="b" class="old keep new">B</div></body></html>)

      ops = [
        %{id: "1", kind: :remove_class, target: %{dom_id: "a", tag: "div"}, class: "only"},
        %{id: "2", kind: :swap_class, target: %{dom_id: "b", tag: "div"}, from: "old", to: "new"}
      ]

      assert {:ok, res} = VisualPatch.apply_ops(html, ops)
      assert res.unresolved == []
      assert res.html =~ ~s(<div id="a">A</div>)
      assert res.html =~ ~s(<div id="b" class="keep new">B</div>)
    end

    test "rejects invalid class tokens without mutating HTML" do
      ops = [
        %{
          id: "1",
          kind: :add_class,
          target: %{dom_id: "card-1", tag: "article"},
          class: "bg-[url(x)]"
        },
        %{
          id: "2",
          kind: :remove_class,
          target: %{dom_id: "card-1", tag: "article"},
          class: "a b"
        },
        %{
          id: "3",
          kind: :swap_class,
          target: %{dom_id: "card-1", tag: "article"},
          from: "card",
          to: "javascript:x"
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@sample_html, ops)
      assert res.changed? == false
      assert res.html == @sample_html
      assert length(res.unresolved) == 3
      assert Enum.all?(res.unresolved, &(&1.reason == :invalid_class_token))
    end

    test "classifies :add_class, :remove_class, and :swap_class as batch-eligible and applies them across sibling screens" do
      ops = [
        %{
          id: "b1",
          kind: :add_class,
          target: %{selector: "article.card", tag: "article", classes: ["card"]},
          class: "ring-1"
        },
        %{
          id: "b2",
          kind: :remove_class,
          target: %{selector: "article.card", tag: "article", classes: ["card"]},
          class: "p-[17px]"
        },
        %{
          id: "b3",
          kind: :swap_class,
          target: %{selector: "article.card", tag: "article", classes: ["card"]},
          from: "bg-[#1c1a17]",
          to: "bg-ink"
        }
      ]

      classified = VisualPatch.classify_batch_ops(ops)
      assert classified.eligible_count == 3
      assert classified.excluded_structural_count == 0

      assert {:ok, batch_res} =
               VisualPatch.apply_batch_screen(@sample_html, ops, match_strategy: :strict)

      assert batch_res.status == :matched
      assert batch_res.changed? == true
      assert batch_res.match_count == 2
      refute batch_res.html =~ "p-[17px]"
      refute batch_res.html =~ "bg-[#1c1a17]"

      assert batch_res.html =~
               ~s(id="card-1" class="card bg-ink text-white rounded-xl hover:bg-accent ring-1")

      assert batch_res.html =~
               ~s(id="card-2" class="card bg-ink text-white rounded-xl hover:bg-accent ring-1")
    end
  end

  describe ":insert_component" do
    test "supports :append, :prepend, and :after (including :after on void/leaf tags) and sanitizes HTML" do
      dirty_snippet =
        ~s{<div class="rounded-lg bg-panel-2 p-3" onclick="alert(1)"><script>evil()</script><a href="javascript:alert(1)">Badge</a></div>}

      ops = [
        %{
          id: "ins-1",
          kind: :insert_component,
          target: %{dom_id: "cards", tag: "section"},
          position: :append,
          html: dirty_snippet
        },
        %{
          id: "ins-2",
          kind: :insert_component,
          target: %{dom_id: "root", tag: "main"},
          position: :prepend,
          html: ~s(<header class="mb-2">Banner</header>)
        },
        %{
          id: "ins-3",
          kind: :insert_component,
          target: %{dom_id: "hero-img", tag: "img"},
          position: :after,
          html: ~s(<figcaption class="text-xs text-muted">Caption</figcaption>)
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@sample_html, ops)
      assert res.changed? == true
      assert res.unresolved == []
      assert length(res.applied) == 3

      # Sanitized: no script, no onclick, no javascript: URI
      refute res.html =~ "evil()"
      refute res.html =~ "onclick"
      refute res.html =~ "javascript:"

      # Prepend sits immediately after <main ...>
      assert res.html =~
               ~r/<main id="root" class="flex flex-col gap-4 p-6">\s*<header class="mb-2">Banner<\/header>/

      # Append sits before </section>
      assert res.html =~ ~r/Badge<\/a><\/div>\s*<\/section>/
      # After void <img> sits immediately after <img ... />
      assert res.html =~
               ~r/<img id="hero-img" src="hero\.png" alt="Hero" \/>\s*<figcaption class="text-xs text-muted">Caption<\/figcaption>/
    end

    test "refuses protected tags for all positions, and refuses void/raw-text/svg for :append and :prepend" do
      snippet = ~s(<div class="p-2">Chip</div>)

      refused_ops = [
        %{
          id: "p1",
          kind: :insert_component,
          target: %{tag: "body", body_path: []},
          position: :append,
          html: snippet
        },
        %{
          id: "p2",
          kind: :insert_component,
          target: %{tag: "head", selector: "head"},
          position: :after,
          html: snippet
        },
        %{
          id: "v1",
          kind: :insert_component,
          target: %{dom_id: "hero-img", tag: "img"},
          position: :append,
          html: snippet
        },
        %{
          id: "v2",
          kind: :insert_component,
          target: %{dom_id: "hero-img", tag: "img"},
          position: :prepend,
          html: snippet
        },
        %{
          id: "s1",
          kind: :insert_component,
          target: %{dom_id: "brand-svg", tag: "svg"},
          position: :append,
          html: snippet
        },
        %{
          id: "t1",
          kind: :insert_component,
          target: %{dom_id: "notes-input", tag: "textarea"},
          position: :prepend,
          html: snippet
        }
      ]

      assert {:ok, res} = VisualPatch.apply_ops(@sample_html, refused_ops)
      assert res.changed? == false
      assert res.html == @sample_html
      assert length(res.unresolved) == 6
    end

    test "enforces 128 KiB snippet ceiling and 512 KiB document ceiling, and excludes :insert_component from batch" do
      oversized_snippet = "<div>" <> String.duplicate("a", 131_073) <> "</div>"

      op = %{
        id: "big-1",
        kind: :insert_component,
        target: %{dom_id: "root", tag: "main"},
        position: :append,
        html: oversized_snippet
      }

      assert VisualPatch.classify_batch_ops([op]).excluded_structural_count == 1
      assert {:ok, res} = VisualPatch.apply_ops(@sample_html, [op])
      assert res.changed? == false
      assert [%{reason: :component_too_large}] = res.unresolved

      # 512 KiB document ceiling check
      large_doc =
        "<html><body><main id=\"root\">" <>
          String.duplicate("x", 500_000) <>
          "</main></body></html>"

      big_valid_snippet = "<div>" <> String.duplicate("y", 30_000) <> "</div>"

      assert {:ok, res2} =
               VisualPatch.apply_ops(large_doc, [
                 %{
                   id: "big-doc",
                   kind: :insert_component,
                   target: %{dom_id: "root", tag: "main"},
                   position: :append,
                   html: big_valid_snippet
                 }
               ])

      assert res2.changed? == false
      assert [%{reason: :file_too_large}] = res2.unresolved
    end
  end

  describe ":snap_screen_to_theme" do
    test "delegates to injectable :snap_fn, handles unchanged cleanly, and is structural (non-batch)" do
      snap_fn = fn html, palette ->
        assert palette[:design_system_name] == "Example"
        snapped = String.replace(html, "bg-[#1c1a17]", "bg-ink")

        {:ok, snapped,
         %{changes: [%{from: "bg-[#1c1a17]", to: "bg-ink", kind: :arbitrary_value}]}}
      end

      op = %{
        id: "snap-1",
        kind: :snap_screen_to_theme,
        palette: %{design_system_name: "Example"},
        snap_fn: snap_fn
      }

      assert VisualPatch.classify_batch_ops([op]).excluded_structural_count == 1
      assert {:ok, res} = VisualPatch.apply_ops(@sample_html, [op])
      assert res.changed? == true
      assert res.unresolved == []
      refute res.html =~ "bg-[#1c1a17]"
      assert res.html =~ "bg-ink"

      unchanged_op = %{
        id: "snap-2",
        kind: :snap_screen_to_theme,
        palette: %{},
        snap_fn: fn _html, _palette -> {:error, :unchanged} end
      }

      assert {:ok, res2} = VisualPatch.apply_ops(@sample_html, [unchanged_op])
      assert res2.changed? == false
      assert res2.unresolved == []
      assert length(res2.applied) == 1
    end
  end
end
