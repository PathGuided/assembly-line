defmodule FactoryHarnessUi.Design.SketchTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Design.Sketch

  describe "normalize/2" do
    test "validates and normalizes rect, arrow, freehand and note marks with deterministic id and prompt lines" do
      raw = %{
        "screen_id" => "client-forged-id",
        "screen_path" => "designs/evil/screens/99-forged.html",
        "viewport" => "desktop",
        "width_px" => 1440,
        "marks" => [
          %{"tool" => "rect", "color" => "pine", "x" => 120, "y" => 180, "w" => 420, "h" => 180},
          %{
            "tool" => "arrow",
            "color" => "terracotta",
            "x1" => 480,
            "y1" => 340,
            "x2" => 620,
            "y2" => 520
          },
          %{
            "tool" => "freehand",
            "color" => "steel",
            "points" => [%{"x" => 100, "y" => 200}, %{"x" => 250, "y" => 260}, [420, 350]]
          },
          %{
            "tool" => "note",
            "color" => "steel",
            "x" => 640,
            "y" => 500,
            "text" => "  Make CTA\nprimary\t\"now\"  "
          }
        ]
      }

      server_context = %{
        screen_id: "scr-1",
        screen_path: "designs/pay/screens/01-pricing.html",
        screen_step: 1,
        viewport: :desktop
      }

      assert {:ok, sketch} = Sketch.normalize(raw, server_context)
      assert {:ok, sketch_again} = Sketch.normalize(raw, server_context)
      assert sketch.id == sketch_again.id
      assert Regex.match?(~r/\Asketch:[0-9a-f]{12}\z/, sketch.id)

      # Server context overrides client-supplied screen metadata.
      assert sketch.screen_id == "scr-1"
      assert sketch.screen_path == "designs/pay/screens/01-pricing.html"
      assert sketch.screen_step == 1
      assert sketch.viewport == "desktop"
      assert sketch.width_px == 1440
      assert sketch.mark_count == 4
      assert sketch.summary == "1 rect, 1 arrow, 1 freehand, 1 note"
      assert Sketch.chip_label(sketch) == "Sketch · 4 marks on 01"

      assert sketch.prompt_lines == [
               "Sketch annotations on designs/pay/screens/01-pricing.html (desktop 1440px, 4 marks):",
               "- [pine] rect covering x=12%..54%, y=18%..36%",
               "- [terracotta] arrow from (48%, 34%) to (62%, 52%)",
               "- [steel] freehand stroke (3 pts) covering x=10%..42%, y=20%..35% from (10%, 20%) to (42%, 35%)",
               ~S|- [steel] note at (64%, 50%): "Make CTA primary \"now\""|
             ]

      for line <- sketch.prompt_lines do
        refute String.contains?(line, ["\n", "\r", "\t"])
      end
    end

    test "supports atom keys, float coordinates within [0..1000] and default viewport widths" do
      {:ok, mobile} =
        Sketch.normalize(
          %{
            viewport: :mobile,
            marks: [%{tool: :rect, color: :pine, x: 10.4, y: 20.6, w: 300.2, h: 150.8}]
          },
          %{screen_path: "designs/pay/screens/02-checkout.html", screen_step: 2}
        )

      assert mobile.width_px == 390
      assert mobile.viewport == "mobile"
      assert Sketch.chip_label(mobile) == "Sketch · 1 mark on 02"
      assert [%{tool: "rect", color: "pine", x: 10, y: 21, w: 300, h: 151}] = mobile.marks
      assert hd(mobile.prompt_lines) =~ "(mobile 390px, 1 mark):"

      {:ok, custom} =
        Sketch.normalize(%{
          viewport: "custom",
          width_px: 1024,
          marks: [%{tool: "note", color: "terracotta", x: 500, y: 500, text: "Align grid"}]
        })

      assert custom.width_px == 1024
      assert Sketch.chip_label(custom) == "Sketch · 1 mark"
    end

    test "enforces exact 24-mark and 48-point bounds and rejects malformed payloads" do
      assert {:error, :empty} = Sketch.normalize(%{"marks" => []})
      assert {:error, :invalid_sketch} = Sketch.normalize(nil)
      assert {:error, :invalid_sketch} = Sketch.normalize(%{"marks" => "not-a-list"})

      # Exactly 24 marks succeeds; 25 marks fails with :too_many_marks.
      valid_24 =
        Enum.map(1..24, fn i ->
          %{"tool" => "note", "color" => "pine", "x" => i * 10, "y" => 100, "text" => "Note #{i}"}
        end)

      assert {:ok, %{mark_count: 24}} = Sketch.normalize(%{"marks" => valid_24})

      too_many =
        valid_24 ++ [%{"tool" => "note", "color" => "pine", "x" => 10, "y" => 10, "text" => "25"}]

      assert {:error, :too_many_marks} = Sketch.normalize(%{"marks" => too_many})

      # Exactly 48 freehand points succeeds; 49 points fails.
      pts_48 = Enum.map(0..47, &%{"x" => &1 * 10, "y" => 100})

      assert {:ok, _} =
               Sketch.normalize(%{
                 "marks" => [%{"tool" => "freehand", "color" => "pine", "points" => pts_48}]
               })

      pts_49 = pts_48 ++ [%{"x" => 500, "y" => 100}]

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [%{"tool" => "freehand", "color" => "pine", "points" => pts_49}]
               })

      # Freehand with < 2 points fails.
      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "freehand",
                     "color" => "pine",
                     "points" => [%{"x" => 10, "y" => 10}]
                   }
                 ]
               })

      # Unknown tool / color fails.
      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "circle",
                     "color" => "pine",
                     "x" => 10,
                     "y" => 10,
                     "w" => 20,
                     "h" => 20
                   }
                 ]
               })

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "rect",
                     "color" => "#ff0000",
                     "x" => 10,
                     "y" => 10,
                     "w" => 20,
                     "h" => 20
                   }
                 ]
               })

      # Out-of-bounds coordinates & zero-size shapes fail.
      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "rect",
                     "color" => "pine",
                     "x" => -1,
                     "y" => 10,
                     "w" => 20,
                     "h" => 20
                   }
                 ]
               })

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "rect",
                     "color" => "pine",
                     "x" => 900,
                     "y" => 10,
                     "w" => 200,
                     "h" => 20
                   }
                 ]
               })

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "rect",
                     "color" => "pine",
                     "x" => 10,
                     "y" => 10,
                     "w" => 0,
                     "h" => 20
                   }
                 ]
               })

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "arrow",
                     "color" => "pine",
                     "x1" => 50,
                     "y1" => 50,
                     "x2" => 50,
                     "y2" => 50
                   }
                 ]
               })

      # Note text bounds: empty, control-only, > 160 bytes, and invalid UTF-8 fail.
      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "note",
                     "color" => "pine",
                     "x" => 50,
                     "y" => 50,
                     "text" => "   \n\t "
                   }
                 ]
               })

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "note",
                     "color" => "pine",
                     "x" => 50,
                     "y" => 50,
                     "text" => String.duplicate("a", 161)
                   }
                 ]
               })

      assert {:ok, _} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "note",
                     "color" => "pine",
                     "x" => 50,
                     "y" => 50,
                     "text" => String.duplicate("a", 160)
                   }
                 ]
               })

      assert {:error, :invalid_sketch} =
               Sketch.normalize(%{
                 "marks" => [
                   %{
                     "tool" => "note",
                     "color" => "pine",
                     "x" => 50,
                     "y" => 50,
                     "text" => <<0xFF, 0xFE>>
                   }
                 ]
               })
    end
  end

  describe "chip_label/1" do
    test "derives step token from screen_path when screen_step is absent" do
      {:ok, sketch} =
        Sketch.normalize(
          %{
            "marks" => [
              %{"tool" => "rect", "color" => "pine", "x" => 10, "y" => 10, "w" => 100, "h" => 100}
            ]
          },
          %{screen_path: "designs/pay/screens/03-billing.html"}
        )

      assert Sketch.chip_label(sketch) == "Sketch · 1 mark on 03"
    end
  end
end
