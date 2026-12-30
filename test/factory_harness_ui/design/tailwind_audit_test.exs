defmodule FactoryHarnessUi.Design.TailwindAuditTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.DesignTokens
  alias FactoryHarnessUi.Design.TailwindAudit

  @ds_tokens %{
    "--color-surface" => "#fcfbf8",
    "--color-ink" => "#0f172a",
    "--color-accent" => "#196456",
    "--radius-card" => "12px",
    "--font-display" => "\"Instrument Serif\", Georgia, serif",
    "--shadow-card" => "0 2px 8px rgba(0, 0, 0, 0.08)"
  }

  describe "audit_html/2" do
    test "reports clean Tailwind v4 markup and extracts sorted semantic @theme tokens used" do
      html = """
      <!doctype html>
      <html lang="en">
      <head>
        <style type="text/tailwindcss">
          @custom-variant dark (&:where(.dark, .dark *));
          @theme {
            --color-surface: #fcfbf8;
            --color-ink: #0f172a;
            --radius-card: 12px;
            --font-display: "Instrument Serif", serif;
            --shadow-card: 0 2px 8px rgba(0, 0, 0, 0.08);
          }
        </style>
        <style id="pg-font-brand-satoshi">
          @font-face { font-family: "Satoshi"; src: url("satoshi.woff2") format("woff2"); }
          .font-brand-satoshi { font-family: "Satoshi", sans-serif; }
        </style>
        <style data-pg-preview-mode="dark">
          html, body { color-scheme: dark; }
        </style>
      </head>
      <body class="bg-surface text-ink">
        <section class="rounded-card shadow-card p-6 data-[state=open]:bg-surface hover:text-ink/80">
          <h1 class="font-display font-brand-satoshi text-2xl font-semibold">Clean card</h1>
        </section>
      </body>
      </html>
      """

      audit = TailwindAudit.audit_html(html)

      assert audit.status == :clean
      assert audit.drift_count == 0
      assert audit.snappable_count == 0
      assert audit.issues == []

      assert audit.theme_tokens_used == [
               "bg-surface",
               "font-brand-satoshi",
               "font-display",
               "rounded-card",
               "shadow-card",
               "text-ink"
             ]
    end

    test "detects all four drift categories without false positives on unlinked screens" do
      html = """
      <style>
        @font-face { font-family: "Body"; src: url("body.woff2"); }
        .pricing-card { border: 1px solid #ccc; }
        #hero-cta { letter-spacing: 0.02em; }
        @media (min-width: 768px) {
          .grid-shell { display: grid; }
        }
      </style>
      <style id="pg-theme-override">
        :root { --color-surface: #fcfbf8; }
      </style>
      <section class="bg-[#fcfbf8] text-slate-900 p-[16px] w-[320px]" style="color: #0f172a; clip-path: inset(0)">
        <h2 class="text-[14px] rounded-[12px]">Tier</h2>
      </section>
      """

      # Without an active Design System, raw Tailwind `text-slate-900` is NOT flagged as :off_palette_color.
      unlinked_audit = TailwindAudit.audit_html(html, DesignTokens.default_palette())
      assert unlinked_audit.status == :drift
      refute Enum.any?(unlinked_audit.issues, &(&1.kind == :off_palette_color))

      bespoke = Enum.find(unlinked_audit.issues, &(&1.kind == :bespoke_style_block))
      assert bespoke.count == 4
      assert bespoke.snappable_count == 0
      assert ".pricing-card" in bespoke.samples
      assert "#hero-cta" in bespoke.samples
      assert ".grid-shell" in bespoke.samples
      assert ":root" in bespoke.samples

      inline_issue = Enum.find(unlinked_audit.issues, &(&1.kind == :inline_style))
      assert inline_issue.count == 2
      assert inline_issue.snappable_count == 1

      arb_issue = Enum.find(unlinked_audit.issues, &(&1.kind == :arbitrary_value))
      assert arb_issue.count == 5

      # p-[16px], text-[14px], rounded-[12px] are snappable (bg-[#fcfbf8] isn't in default palette, w-[320px] isn't on scale)
      assert arb_issue.snappable_count == 3

      # With active DS tokens, `text-slate-900` matches `--color-ink: #0f172a` -> :off_palette_color!
      # And `bg-[#fcfbf8]` now matches `--color-surface` -> snappable!
      ds_audit = TailwindAudit.audit_html(html, @ds_tokens)
      off_palette = Enum.find(ds_audit.issues, &(&1.kind == :off_palette_color))
      assert off_palette.count == 1
      assert off_palette.snappable_count == 1
      assert off_palette.samples == ["text-slate-900"]

      ds_arb = Enum.find(ds_audit.issues, &(&1.kind == :arbitrary_value))
      assert ds_arb.snappable_count == 4
    end

    test "accepts DesignTokens.palette(), ThemeTokens.theme_bundle(), and raw CSS token maps" do
      html = ~s(<div class="bg-[#fcfbf8] text-slate-900 rounded-[12px]">Card</div>)

      palette = %{
        DesignTokens.default_palette()
        | colors: [
            %{
              token: "surface",
              label: "Surface",
              preview_color: "#fcfbf8",
              source: :design_system
            },
            %{token: "ink", label: "Ink", preview_color: "#0f172a", source: :design_system}
          ],
          radii: [
            %{class: "rounded-card", label: "12px", source: :design_system}
          ]
      }

      bundle = %{light: @ds_tokens, dark: %{"--color-surface" => "#161412"}}

      for input <- [palette, bundle, @ds_tokens] do
        audit = TailwindAudit.audit_html(html, input)
        assert audit.status == :drift
        assert audit.snappable_count == 3
        assert {:ok, snapped, _summary} = TailwindAudit.snap_to_theme(html, input)
        assert snapped == ~s(<div class="bg-surface text-ink rounded-card">Card</div>)
      end
    end
  end

  describe "snap_to_theme/2" do
    test "matches colors in the utility's mode and inherits unchanged dark tokens" do
      bundle = %{
        light: Map.put(@ds_tokens, "--color-accent", "#196456"),
        dark: %{"--color-surface" => "#161412", "--color-ink" => "#24222a"}
      }

      html = """
      <div class="bg-[#161412] hover:dark:bg-[#fcfbf8] dark:text-[#161412] border-slate-900 dark:border-slate-900 dark:ring-[#196456]" style="background-color: #161412">Card</div>
      """

      assert TailwindAudit.audit_html(html, bundle).snappable_count == 3
      assert {:ok, snapped, _summary} = TailwindAudit.snap_to_theme(html, bundle)

      assert snapped == """
             <div class="bg-[#161412] hover:dark:bg-[#fcfbf8] dark:text-surface border-ink dark:border-slate-900 dark:ring-accent" style="background-color: #161412">Card</div>
             """
    end

    test "performs source-preserving byte-span snapping across arbitrary values, off-palette colors, and inline styles" do
      html = """
      <!doctype html>
      <!-- preserve me -->
      <html lang="en">
      <head><script>const x = 1 < 2;</script></head>
      <body>
        <article class="bg-[#fcfbf8] hover:bg-slate-900/90 text-[rgb(255,255,255)] p-[16px] rounded-[12px] text-[14px]" style="display: flex; gap: 8px; opacity: 0.8; clip-path: inset(4px)">
          <p style="color: #0f172a; padding: 8px 16px; font-weight: 600; text-align: center">Hello</p>
          <span class="border-[#196456]" style="background: linear-gradient(90deg, #fff, #000)">Keep gradient</span>
          <a href="/go" style="background: #ffffff; margin: 0 auto">Clean link</a>
        </article>
      </body>
      </html>
      """

      assert {:ok, snapped, summary} = TailwindAudit.snap_to_theme(html, @ds_tokens)

      # Untouched regions preserved byte-for-byte
      assert snapped =~ "<!doctype html>\n<!-- preserve me -->\n<html lang=\"en\">"
      assert snapped =~ "<head><script>const x = 1 < 2;</script></head>"

      # Arbitrary values + off-palette colors + simple inline declarations snapped cleanly
      assert snapped =~
               ~s|<article class="bg-surface hover:bg-ink/90 text-white p-4 rounded-card text-sm flex gap-2 opacity-80" style="clip-path: inset(4px)">|

      # Element with only mappable inline style gets `class="..."` and drops `style` completely
      assert snapped =~ ~s(<p class="text-ink py-2 px-4 font-semibold text-center">Hello</p>)

      # Gradient `background:` stays intact while `border-[#196456]` snaps to `border-accent`
      assert snapped =~
               ~s|<span class="border-accent" style="background: linear-gradient(90deg, #fff, #000)">Keep gradient</span>|

      # Single-color `background: #ffffff` and `margin: 0 auto` snap cleanly
      assert snapped =~ ~s(<a href="/go" class="bg-white my-0 mx-auto">Clean link</a>)

      assert summary.before_count > summary.after_count
      assert summary.after_count == 2
      assert summary.audit.status == :drift
      assert length(summary.changes) >= 12
    end

    # mix test --only inline_snap test/factory_harness_ui/design/tailwind_audit_test.exs
    @tag :inline_snap
    test "retains quoted values, empty custom properties and case when creating a class" do
      html =
        ~s|<div style='padding: 16px; font-family: "Open Sans"; --Accent: #abc; --Empty:'>A</div>|

      assert {:ok, snapped, _} = TailwindAudit.snap_to_theme(html)

      assert snapped ==
               ~s|<div class="p-4" style='font-family: "Open Sans"; --Accent: #abc; --Empty:'>A</div>|

      assert {:error, :unchanged} = TailwindAudit.snap_to_theme(snapped)
    end

    @tag :inline_snap
    test "keeps competing utilities and shorthand overrides out of the snap count" do
      for html <- [
            ~s|<div class="p-8" style="padding: 16px"></div>|,
            ~s|<div class="md:px-8" style="padding: 16px"></div>|,
            ~s|<div style="padding: 16px; padding-left: 8px"></div>|,
            ~s|<div style="display: block; display: flex"></div>|,
            ~s|<div class="text-black" style="color: white"></div>|
          ] do
        assert TailwindAudit.audit_html(html).snappable_count == 0
        assert TailwindAudit.snap_to_theme(html) == {:error, :unchanged}
      end
    end

    test "removes empty style attribute cleanly when all inline declarations snap on an element with existing class" do
      html = ~s(<button class="p-2" style="color: #ffffff; display: inline-flex">Go</button>)

      assert {:ok, snapped, summary} = TailwindAudit.snap_to_theme(html)
      assert snapped == ~s(<button class="p-2 text-white inline-flex">Go</button>)
      assert summary.after_count == 0
      assert summary.audit.status == :clean
    end

    test "returns typed errors for unchanged, invalid, and oversized HTML" do
      assert {:error, :unchanged} =
               TailwindAudit.snap_to_theme(~s(<div class="p-4 text-slate-900">Clean</div>))

      assert {:error, :unchanged} =
               TailwindAudit.snap_to_theme(~s|<div style="clip-path: inset(2px)">Keep</div>|)

      assert {:error, :invalid_html} = TailwindAudit.snap_to_theme(<<0xFF, 0xFE>>)
      assert {:error, :invalid_html} = TailwindAudit.snap_to_theme("<div>\0</div>")

      oversized = "<div>" <> String.duplicate("a", 524_289) <> "</div>"
      assert {:error, :file_too_large} = TailwindAudit.snap_to_theme(oversized)
    end
  end

  describe "summary/1, format_fix_prompt/2, and large screens" do
    test "summary/1 returns a JSON-safe compact map with tokens capped at 12" do
      many_tokens = for i <- 1..20, into: %{}, do: {"--color-t#{i}", "#112233"}
      classes = Enum.map_join(1..20, " ", &"bg-t#{&1}")
      html = ~s(<div class="#{classes} p-[16px]">Tokens</div>)

      audit = TailwindAudit.audit_html(html, many_tokens)
      sum = TailwindAudit.summary(audit)

      assert sum["status"] == "drift"
      assert sum["drift_count"] == 1
      assert sum["snappable_count"] == 1
      assert length(sum["theme_tokens_used"]) == 12
      assert {:ok, _json} = Jason.encode(sum)
    end

    test "format_fix_prompt/2 lists exact bespoke selectors, inline styles, and arbitrary tokens" do
      html = """
      <style>.legacy-box { padding: 12px; }</style>
      <div class="w-[317px]" style="clip-path: inset(0)">Hi</div>
      """

      audit = TailwindAudit.audit_html(html)
      prompt = TailwindAudit.format_fix_prompt("designs/demo/screens/01-home.html", audit)

      assert prompt =~ "designs/demo/screens/01-home.html"
      assert prompt =~ ".legacy-box"
      assert prompt =~ "clip-path: inset(0)"
      assert prompt =~ "w-[317px]"
      assert prompt =~ "@theme"
    end

    test "detects drift at the end of a 100 KB screen" do
      row =
        ~s(<li class="flex items-center justify-between p-4 border-b border-slate-200">Row</li>\n)

      body = String.duplicate(row, 1_300)
      html = "<!doctype html><html><body><ul>" <> body <> "</ul></body></html>"
      assert byte_size(html) > 100_000

      assert TailwindAudit.audit_html(html).status == :clean
      drifted = String.replace(html, "</ul>", ~s(<li class="p-[16px]">Last</li></ul>))
      assert %{drift_count: 1, snappable_count: 1} = TailwindAudit.audit_html(drifted)
    end
  end
end
