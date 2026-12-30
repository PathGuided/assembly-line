defmodule FactoryHarnessUi.Design.VisualPatchBatchTest do
  @moduledoc """
  Pure unit tests for cross-screen batch patching:
  `VisualPatch.preview_batch/3`, `VisualPatch.apply_batch_screen/3`, and
  `VisualPatch.classify_batch_ops/1`.
  """

  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.VisualPatch

  @checkout_html """
  <!DOCTYPE html>
  <html lang="en">
  <head>
    <meta charset="utf-8">
    <title>Checkout — PathGuided</title>
    <!-- Head comment with <button id="primary-cta">fake</button> -->
    <style>.checkout-note > p { color: #196456; }</style>
    <script>const decoy = '<button id="primary-cta" class="btn-primary">decoy</button>';</script>
  </head>
  <body class="bg-slate-50 text-slate-900">
    <header id="top-nav" class='flex items-center justify-between px-6 py-4 border-b border-slate-200'>
      <h1 id="page-title" class="text-2xl font-semibold text-slate-900">Checkout</h1>
      <nav class="flex items-center gap-4">
        <a class="nav-link text-sm text-slate-600" href="/pricing">Pricing</a>
        <a class="nav-link text-sm text-slate-600" href="/billing">Billing</a>
      </nav>
    </header>
    <main class="max-w-4xl mx-auto p-6">
      <div class="flex items-center gap-4">
        <span>Layout only</span>
      </div>
      <button id="primary-cta" class="btn-primary bg-slate-900 text-white rounded-md px-4 py-2 text-sm font-medium">Start trial</button>
      <button id="secondary-btn" class="bg-white text-slate-700 rounded-md px-4 py-2 text-sm font-medium">Cancel</button>
      <aside id="promo-banner" class="mt-4 p-4 rounded-lg bg-slate-100">Limited offer</aside>
    </main>
  </body>
  </html>
  """

  @billing_html """
  <!DOCTYPE html>
  <html lang="en">
  <head>
    <meta charset="utf-8">
    <title>Billing — PathGuided</title>
  </head>
  <body>
    <header id="top-nav" class="flex items-center justify-between px-6 py-4 border-b border-slate-200">
      <h1 id="page-title" class="text-2xl font-semibold text-slate-900">Pricing &amp; Plans</h1>
    </header>
    <main class="p-6">
      <div>Bare container</div>
      <button id="billing-cta" class="btn-primary bg-slate-900 text-white rounded-md px-4 py-2 text-sm font-medium">Start trial</button>
      <button id="pure-tw-cta" class="bg-slate-900 text-white rounded-md px-4 py-2 text-sm font-medium">Subscribe</button>
      <span class="text-sm">Just one styling class</span>
    </main>
  </body>
  </html>
  """

  @empty_state_html """
  <!DOCTYPE html>
  <html lang="en">
  <body>
    <section class="p-8 text-center">
      <h2>Nothing here yet</h2>
      <p>Create your first item.</p>
    </section>
  </body>
  </html>
  """

  describe "Tier 1 (dom_id) & Tier 2 (CSS selector) under :strict / :exact" do
    test "matches unique dom_id and exact CSS selector across sibling screens and computes HtmlDiff counts" do
      ops = [
        %{
          id: "op-bg",
          kind: :set_classes,
          target: %{
            body_path: [1, 1],
            dom_id: "primary-cta",
            selector: "#primary-cta",
            tag: "button",
            classes: ["btn-primary", "bg-slate-900", "text-white", "rounded-md"]
          },
          group: "bg_color",
          add_classes: ["bg-emerald-700"]
        },
        %{
          id: "op-nav",
          kind: :set_classes,
          target: %{
            body_path: [0, 1, 0],
            dom_id: nil,
            selector: "header > nav > a.nav-link",
            tag: "a",
            classes: ["nav-link", "text-sm", "text-slate-600"]
          },
          group: "text_color",
          add_classes: ["text-emerald-700"]
        }
      ]

      screens = [
        %{
          id: "checkout",
          step: 2,
          label: "02 · Checkout",
          path: "designs/pay/screens/02-checkout.html",
          sha256: String.duplicate("a", 64),
          html: @checkout_html
        },
        %{
          id: "billing",
          step: 3,
          label: "03 · Billing",
          path: "designs/pay/screens/03-billing.html",
          sha256: String.duplicate("b", 64),
          html: @billing_html
        },
        %{
          id: "empty",
          step: 4,
          label: "04 · Empty state",
          path: "designs/pay/screens/04-empty.html",
          sha256: String.duplicate("c", 64),
          html: @empty_state_html
        }
      ]

      # Both :exact and :strict aliases resolve identically to exact Tier 1 + Tier 2 matching.
      assert {:ok, preview} = VisualPatch.preview_batch(screens, ops, match_strategy: :exact)

      assert {:ok, preview_strict} =
               VisualPatch.preview_batch(screens, ops, match_strategy: :strict)

      assert preview == preview_strict

      assert preview.match_strategy == :strict
      assert preview.eligible_op_count == 2
      assert preview.excluded_structural_count == 0
      assert preview.excluded_agent_count == 0

      [checkout, billing, empty] = preview.screens

      # Checkout matched #primary-cta + 2 header > nav > a.nav-link anchors = 3 distinct elements.
      assert checkout.status == :matched
      assert checkout.match_count == 3
      assert checkout.changed? == true
      assert "button#primary-cta" in checkout.matched_labels
      assert "a.nav-link" in checkout.matched_labels
      assert checkout.added_lines == 3
      assert checkout.removed_lines == 3
      assert checkout.patched_html =~ ~s(bg-emerald-700)
      assert checkout.patched_html =~ ~s(text-emerald-700)
      refute checkout.patched_html =~ ~s(bg-slate-900)

      # Billing has #billing-cta (different id) and no nav-link -> 0 matches under :strict/:exact!
      assert billing.status == :no_match
      assert billing.match_count == 0
      assert billing.changed? == false
      assert billing.patched_html == nil
      assert billing.added_lines == 0
      assert billing.removed_lines == 0

      # Empty state has 0 matches.
      assert empty.status == :no_match
      assert empty.match_count == 0
      assert empty.changed? == false
    end

    test "never uses body_path alone across sibling screens and skips duplicate literal dom_ids" do
      body_path_only_op = %{
        id: "op-path-only",
        kind: :set_classes,
        target: %{body_path: [0, 0], dom_id: nil, selector: nil, tag: "h2"},
        group: "text_color",
        add_classes: ["text-rose-600"]
      }

      assert {:ok, res} = VisualPatch.apply_batch_screen(@empty_state_html, [body_path_only_op])
      assert res.status == :no_match
      assert res.match_count == 0
      assert res.changed? == false
      assert res.html == @empty_state_html

      dup_id_html = """
      <body>
        <button id="dup-cta" class="bg-slate-900">One</button>
        <button id="dup-cta" class="bg-slate-900">Two</button>
      </body>
      """

      dup_op = %{
        id: "op-dup",
        kind: :set_classes,
        target: %{dom_id: "dup-cta", selector: "#dup-cta", tag: "button"},
        group: "bg_color",
        add_classes: ["bg-emerald-700"]
      }

      assert {:ok, dup_res} = VisualPatch.apply_batch_screen(dup_id_html, [dup_op])
      assert dup_res.status == :no_match
      assert dup_res.changed? == false
      assert dup_res.html == dup_id_html
    end

    test "supports set_visibility across matching sibling targets" do
      op = %{
        id: "op-hide",
        kind: :set_visibility,
        target: %{dom_id: "promo-banner", selector: "#promo-banner", tag: "aside"},
        hidden?: true
      }

      assert {:ok, res} = VisualPatch.apply_batch_screen(@checkout_html, [op])
      assert res.status == :matched
      assert res.match_count == 1
      assert res.matched_labels == ["aside#promo-banner"]

      assert res.html =~
               ~s(<aside id="promo-banner" class="mt-4 p-4 rounded-lg bg-slate-100 hidden">)
    end
  end

  describe "Tier 3 (semantic tag + shared class signature) under :relaxed / :tag_classes" do
    test "matches semantic component class across screens with different dom_ids" do
      ops = [
        %{
          id: "op-sem-bg",
          kind: :set_classes,
          target: %{
            dom_id: "pricing-cta",
            selector: "#pricing-cta",
            tag: "button",
            classes: ["btn-primary", "bg-slate-900", "text-white", "rounded-md", "px-4", "py-2"]
          },
          group: "bg_color",
          add_classes: ["bg-emerald-700"]
        },
        %{
          id: "op-sem-rad",
          kind: :set_classes,
          target: %{
            dom_id: "pricing-cta",
            selector: "#pricing-cta",
            tag: "button",
            classes: ["btn-primary", "bg-emerald-700", "text-white", "rounded-md", "px-4", "py-2"]
          },
          group: "radius",
          add_classes: ["rounded-2xl"]
        }
      ]

      # :tag_classes and :relaxed aliases behave identically
      assert {:ok, res} =
               VisualPatch.apply_batch_screen(@billing_html, ops, match_strategy: :tag_classes)

      assert {:ok, res_relaxed} =
               VisualPatch.apply_batch_screen(@billing_html, ops, match_strategy: :relaxed)

      assert res == res_relaxed
      assert res.match_strategy == :relaxed
      assert res.status == :matched
      assert res.match_count == 1
      assert res.matched_labels == ["button#billing-cta"]
      assert res.html =~ ~s(id="billing-cta")
      assert res.html =~ ~s(bg-emerald-700)
      assert res.html =~ ~s(rounded-2xl)

      # Pure Tailwind button without `btn-primary` was untouched because semantic class led the signature
      assert res.html =~
               ~s(<button id="pure-tw-cta" class="bg-slate-900 text-white rounded-md px-4 py-2 text-sm font-medium">)
    end

    test "matches >= 2 shared styling utility classes on same tag while excluding bare/layout containers" do
      pure_tw_op = %{
        id: "op-tw",
        kind: :set_classes,
        target: %{
          dom_id: "pricing-only-id",
          selector: "#pricing-only-id",
          tag: "button",
          classes: ["bg-slate-900", "text-white", "rounded-md", "px-4", "py-2"]
        },
        group: "bg_color",
        add_classes: ["bg-emerald-700"]
      }

      assert {:ok, res} =
               VisualPatch.apply_batch_screen(@billing_html, [pure_tw_op],
                 match_strategy: :tag_classes
               )

      assert res.status == :matched
      # Matches BOTH buttons carrying the 5 shared styling utilities on @billing_html
      assert res.match_count == 2
      assert res.matched_labels == ["button#billing-cta", "button#pure-tw-cta"]

      # Leaves #secondary-btn on @checkout_html untouched (different bg-white / text-slate-700)
      assert {:ok, co_res} =
               VisualPatch.apply_batch_screen(@checkout_html, [pure_tw_op],
                 match_strategy: :relaxed
               )

      assert co_res.match_count == 1
      assert co_res.matched_labels == ["button#primary-cta"]
      assert co_res.html =~ ~s(<button id="secondary-btn" class="bg-white text-slate-700)

      # Explicitly refuses bare unclassed <div>, layout-only <div class="flex items-center gap-4">,
      # and single-styling-class <span class="text-sm">.
      unsafe_ops = [
        %{
          id: "u1",
          kind: :set_classes,
          target: %{tag: "div", classes: []},
          group: "bg_color",
          add_classes: ["bg-rose-600"]
        },
        %{
          id: "u2",
          kind: :set_classes,
          target: %{tag: "div", classes: ["flex", "items-center", "gap-4"]},
          group: "bg_color",
          add_classes: ["bg-rose-600"]
        },
        %{
          id: "u3",
          kind: :set_classes,
          target: %{tag: "span", classes: ["text-sm"]},
          group: "text_color",
          add_classes: ["text-rose-600"]
        }
      ]

      assert {:ok, safe_co} =
               VisualPatch.apply_batch_screen(@checkout_html, unsafe_ops,
                 match_strategy: :tag_classes
               )

      assert safe_co.status == :no_match
      assert safe_co.changed? == false
      assert safe_co.html == @checkout_html

      assert {:ok, safe_bi} =
               VisualPatch.apply_batch_screen(@billing_html, unsafe_ops,
                 match_strategy: :tag_classes
               )

      assert safe_bi.status == :no_match
      assert safe_bi.changed? == false
      assert safe_bi.html == @billing_html
    end
  end

  describe "set_text original_text exact-match guard" do
    test "patches matching original_text (decoding entities) and skips mismatched sibling headings" do
      heading_op = %{
        id: "op-h1",
        kind: :set_text,
        target: %{dom_id: "page-title", selector: "#page-title", tag: "h1"},
        original_text: "Pricing & Plans",
        text: "Plans & Tiers"
      }

      # Checkout has <h1 id="page-title">Checkout</h1> -> MUST NOT be overwritten!
      assert {:ok, co_res} = VisualPatch.apply_batch_screen(@checkout_html, [heading_op])
      assert co_res.status == :no_match
      assert co_res.changed? == false
      assert co_res.html == @checkout_html

      # Billing has <h1 id="page-title">Pricing &amp; Plans</h1> -> exact decoded match -> patched!
      assert {:ok, bi_res} = VisualPatch.apply_batch_screen(@billing_html, [heading_op])
      assert bi_res.status == :matched
      assert bi_res.match_count == 1
      assert bi_res.matched_labels == ["h1#page-title"]
      assert bi_res.html =~ ">Plans &amp; Tiers</h1>"
    end

    test "refuses Tier 3 set_text without an explicit original_text guard" do
      op_no_orig = %{
        id: "op-t3-no-orig",
        kind: :set_text,
        target: %{
          dom_id: "other-id",
          selector: "#other-id",
          tag: "button",
          classes: ["btn-primary"]
        },
        original_text: nil,
        text: "Clobbered"
      }

      assert {:ok, res} =
               VisualPatch.apply_batch_screen(@billing_html, [op_no_orig],
                 match_strategy: :tag_classes
               )

      assert res.status == :no_match
      assert res.changed? == false
      assert res.html == @billing_html
    end
  end

  describe "structural op exclusion, 512 KiB rescan guard & byte-exact preservation" do
    test "excludes duplicate/reorder/delete and agent-only ops honestly" do
      structural_only = [
        %{id: "s1", kind: :duplicate, target: %{dom_id: "primary-cta", tag: "button"}},
        %{
          id: "s2",
          kind: :reorder,
          target: %{dom_id: "primary-cta", tag: "button"},
          direction: :up
        },
        %{id: "s3", kind: :delete, target: %{dom_id: "promo-banner", tag: "aside"}}
      ]

      assert {:ok, preview} =
               VisualPatch.preview_batch(
                 [%{id: "co", label: "02 · Checkout", html: @checkout_html}],
                 structural_only
               )

      assert preview.eligible_op_count == 0
      assert preview.excluded_structural_count == 3
      assert length(preview.skipped_structural) == 3

      [co] = preview.screens
      assert co.status == :unsupported
      assert co.match_count == 0
      assert co.changed? == false

      # Mixed deterministic + structural + agent_only: applies only deterministic op
      mixed_ops = [
        %{
          id: "d1",
          kind: :set_classes,
          target: %{dom_id: "primary-cta", selector: "#primary-cta", tag: "button"},
          group: "bg_color",
          add_classes: ["bg-emerald-700"]
        },
        %{id: "s1", kind: :delete, target: %{dom_id: "promo-banner", tag: "aside"}},
        %{
          id: "a1",
          kind: :set_classes,
          target: %{dom_id: "primary-cta", tag: "button"},
          add_classes: ["shadow-lg"],
          needs_agent?: true
        }
      ]

      assert {:ok, res} = VisualPatch.apply_batch_screen(@checkout_html, mixed_ops)
      assert res.status == :matched
      assert res.eligible_op_count == 1
      assert res.excluded_structural_count == 1
      assert res.excluded_agent_count == 1
      assert res.html =~ "bg-emerald-700"
      # Structural delete & agent_only shadow-lg MUST NOT be applied to sibling
      assert res.html =~ ~s(<aside id="promo-banner")
      refute res.html =~ "shadow-lg"
    end

    test "preserves <!DOCTYPE>, <head>, comments, <script>, <style>, and untouched bytes verbatim" do
      op = %{
        id: "op-cta",
        kind: :set_classes,
        target: %{dom_id: "primary-cta", selector: "#primary-cta", tag: "button"},
        group: "bg_color",
        add_classes: ["bg-emerald-700"]
      }

      assert {:ok, res} = VisualPatch.apply_batch_screen(@checkout_html, [op])
      assert res.status == :matched

      # Everything through `<head>`, comment decoys, `<script>` decoys, and header is byte-identical
      marker = ~s(\n    <button id="primary-cta")
      [orig_prefix, orig_rest] = String.split(@checkout_html, marker, parts: 2)
      [new_prefix, new_rest] = String.split(res.html, marker, parts: 2)
      assert new_prefix == orig_prefix

      [_, orig_suffix] = String.split(orig_rest, "</button>", parts: 2)
      [_, new_suffix] = String.split(new_rest, "</button>", parts: 2)
      assert new_suffix == orig_suffix

      # Protected tags and head elements are always refused
      protected_ops = [
        %{
          id: "p1",
          kind: :set_classes,
          target: %{tag: "body", selector: "body"},
          add_classes: ["bg-black"]
        },
        %{
          id: "p2",
          kind: :set_classes,
          target: %{tag: "head", selector: "head"},
          add_classes: ["x"]
        },
        %{
          id: "p3",
          kind: :set_classes,
          target: %{tag: "script", selector: "script"},
          add_classes: ["x"]
        }
      ]

      assert {:ok, prot_res} = VisualPatch.apply_batch_screen(@checkout_html, protected_ops)
      assert prot_res.status == :no_match
      assert prot_res.changed? == false
      assert prot_res.html == @checkout_html
    end

    test "enforces 512 KiB limit on input and intermediate rescans without failing healthy siblings" do
      oversized = "<!doctype html><body><p>" <> String.duplicate("x", 524_289) <> "</p></body>"

      op = %{
        id: "op-1",
        kind: :set_classes,
        target: %{dom_id: "primary-cta", selector: "#primary-cta", tag: "button"},
        group: "bg_color",
        add_classes: ["bg-emerald-700"]
      }

      assert {:error, :file_too_large} = VisualPatch.apply_batch_screen(oversized, [op])

      # Preview isolates oversized sibling as :unsupported while healthy sibling still previews
      assert {:ok, preview} =
               VisualPatch.preview_batch(
                 [
                   %{id: "huge", label: "02 · Huge", html: oversized},
                   %{id: "ok", label: "03 · Checkout", html: @checkout_html}
                 ],
                 [op]
               )

      [huge_p, ok_p] = preview.screens
      assert huge_p.status == :unsupported
      assert huge_p.error_reason == :file_too_large
      assert huge_p.match_count == 0
      assert ok_p.status == :matched
      assert ok_p.match_count == 1

      # Intermediate growth exceeding 512 KiB stops immediately before Op 2
      near_limit =
        "<body><p id=\"grow\">a</p><button id=\"btn\" class=\"bg-slate-900\">Go</button><div>" <>
          String.duplicate("b", 524_200) <> "</div></body>"

      grow_ops = [
        %{
          id: "g1",
          kind: :set_text,
          target: %{dom_id: "grow", selector: "#grow", tag: "p"},
          original_text: "a",
          text: String.duplicate("x", 150)
        },
        %{
          id: "g2",
          kind: :set_classes,
          target: %{dom_id: "btn", selector: "#btn", tag: "button"},
          group: "bg_color",
          add_classes: ["bg-emerald-700"]
        }
      ]

      assert {:error, :file_too_large} = VisualPatch.apply_batch_screen(near_limit, grow_ops)

      # > 64 ops rejected
      too_many =
        for i <- 1..65,
            do: %{
              id: "op-#{i}",
              kind: :set_classes,
              target: %{dom_id: "x", tag: "div"},
              add_classes: ["p-2"]
            }

      assert {:error, :too_many_ops} = VisualPatch.preview_batch([], too_many)
      assert {:error, :too_many_ops} = VisualPatch.apply_batch_screen(@checkout_html, too_many)
    end
  end
end
