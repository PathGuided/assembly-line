defmodule FactoryHarnessUiWeb.ModelLogosTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias FactoryHarnessUiWeb.ModelLogos

  describe "provider_for/1" do
    test "identifies every supported provider family from model identifiers and display names" do
      cases = [
        # Anthropic
        {"anthropic/claude-opus-5.6", :anthropic},
        {"claude:sonnet", :anthropic},
        {"Claude Haiku 5.5", :anthropic},
        {"claude:fable", :anthropic},
        # OpenAI
        {"openai/gpt-6.3-astra", :openai},
        {"codex:gpt-5.4", :openai},
        {"Codex", :openai},
        {"GPT-6.3 Astra", :openai},
        {"opencode-go/gpt-6-luna", :openai},
        {"openai/gpt-6.1-terra", :openai},
        {"openai/o1", :openai},
        {"o3-mini", :openai},
        {"o4-mini", :openai},
        {"ChatGPT", :openai},
        # Google
        {"google/gemini-3.8-flash", :google},
        {"google/gemini-4-neon", :google},
        {"agy:helium", :google},
        {"Antigravity", :google},
        {"Gemini 4 Carbon", :google},
        {"google/gemini-4-hydrogen", :google},
        {"google/gemini-4-argon", :google},
        # DeepSeek
        {"deepseek/deepseek-v4.1-flash-1214", :deepseek},
        {"DeepSeek V4.1 Flash", :deepseek},
        # Qwen
        {"qwen/qwen3-coder", :qwen},
        {"Alibaba Qwen 3", :qwen},
        # Moonshot
        {"moonshotai/kimi-k2", :moonshot},
        {"opencode-go/kimi-k3.1-pro", :moonshot},
        # Zhipu
        {"z-ai/glm-4.5", :zhipu},
        {"z.ai/glm-4", :zhipu},
        {"Zhipu GLM", :zhipu},
        {"zai/glm-4-air", :zhipu},
        # Meta (including PathGuided Muse Ember preset)
        {"meta-llama/llama-3.3-70b-instruct", :meta},
        {"meta/muse-ember-1.1", :meta},
        {"Muse Ember 1.1", :meta},
        # xAI
        {"x-ai/grok-3", :xai},
        {"xAI Grok", :xai},
        # MiniMax
        {"minimax/minimax-m2", :minimax},
        {"opencode-go/minimax-m3.1-flash", :minimax},
        # Mistral
        {"mistralai/mistral-5-nano", :mistral},
        {"Mistral 5 Nano", :mistral},
        {"codestral-latest", :mistral},
        # Tencent (PathGuided HY4.1 Flash preset)
        {"tencent/hy4.1-flash", :tencent},
        {"HY4.1 Flash", :tencent},
        {"Hunyuan Large", :tencent},
        # SubQ (PathGuided SubQ Savant preset)
        {"subq/subq-savant-1.5", :subq},
        {"SubQ Savant 1.5", :subq}
      ]

      for {model, expected} <- cases do
        assert ModelLogos.provider_for(model: model, role: "planner") == expected,
               "expected #{inspect(model)} to resolve to #{inspect(expected)}"
      end
    end

    test "resolves from message metadata with summoned_model > model > planner_model precedence" do
      msg = %{
        role: "planner",
        author: "Planner",
        metadata: %{
          "summoned_model" => "openai/gpt-6.3-astra",
          "model" => "anthropic/claude-opus-5.6"
        }
      }

      assert ModelLogos.provider_for(message: msg) == :openai

      msg_model = %{
        role: "planner",
        author: "Planner",
        metadata: %{"model" => "deepseek/deepseek-v4.1-flash-1214"}
      }

      assert ModelLogos.provider_for(message: msg_model) == :deepseek

      msg_planner_model = %{
        role: "planner",
        author: "Planner",
        metadata: %{"planner_model" => "google/gemini-4-neon"}
      }

      assert ModelLogos.provider_for(message: msg_planner_model) == :google

      msg_alias = %{
        role: "planner",
        author: "Planner",
        metadata: %{"summoned_alias" => "opus"}
      }

      assert ModelLogos.provider_for(message: msg_alias) == :anthropic
    end

    test "falls back to thread models by role when message metadata is absent" do
      thread = %{
        planner: "claude:opus",
        conversation_model: "tencent/hy4.1-flash",
        builder: "deepseek/deepseek-v4.1-flash-1214",
        reviewer: "meta/muse-ember-1.1"
      }

      assert ModelLogos.provider_for(role: "planner", author: "Planner", thread: thread) ==
               :anthropic

      assert ModelLogos.provider_for(
               role: "planner",
               author: "Assistant",
               metadata: %{"conversation_reply" => true},
               thread: thread
             ) == :tencent

      assert ModelLogos.provider_for(role: "builder", author: "Builder", thread: thread) ==
               :deepseek

      assert ModelLogos.provider_for(role: "reviewer", author: "Reviewer", thread: thread) ==
               :meta
    end

    # mix test --only custom_model_fallback test/factory_harness_ui_web/components/model_logos_test.exs
    @tag :custom_model_fallback
    test "an unknown Pi planner never inherits the conversation provider" do
      custom = "openrouter/acme/chat:free"
      thread = %{planner: "pi:" <> custom, conversation_model: "tencent/hy4.1-flash"}

      assert ModelLogos.provider_for(role: "planner", author: "Pi", thread: thread) == :unknown
    end

    @tag :custom_model_fallback
    test "a recorded custom reply keeps its monogram after the thread changes models" do
      message = %{
        role: "planner",
        author: "Acme Chat",
        metadata: %{"conversation_reply" => true, "model" => "acme/chat:free"}
      }

      thread = %{planner: "claude:opus", conversation_model: "tencent/hy4.1-flash"}

      assert ModelLogos.provider_for(message: message, thread: thread) == :unknown
    end

    test "prefers explicit author model over thread fallback when author names a different model" do
      thread = %{planner: "claude:opus"}

      assert ModelLogos.provider_for(
               role: "planner",
               author: "@astra · GPT-6.3 Astra",
               thread: thread
             ) == :openai
    end

    test "distinguishes human user, system harness, and unrecognized custom models" do
      # Human named Claude must stay :user
      assert ModelLogos.provider_for(role: "user", author: "Claude Monet") == :user

      # System messages always resolve to :harness
      assert ModelLogos.provider_for(role: "system", author: "Factory Harness") == :harness
      assert ModelLogos.provider_for(role: "system", author: "Verifier") == :harness
      assert ModelLogos.provider_for(role: "system", author: "Sandbox") == :harness

      # Harness author even without system role
      assert ModelLogos.provider_for(role: "builder", author: "Factory Harness") == :harness

      # Unrecognized custom model falls back gracefully to :unknown
      assert ModelLogos.provider_for(
               role: "planner",
               author: "Acme Custom 7B",
               model: "acme/custom-model-7b"
             ) == :unknown

      # No false positives on substring collisions like "foo1" or "metadata"
      assert ModelLogos.provider_for(model: "acme/foo1-metadata-v2", role: "planner") == :unknown
    end
  end

  describe "avatar/1 rendering" do
    test "renders inline SVG without inline styles or outer rounded borders for every provider and size" do
      provider_samples = [
        {:anthropic, "anthropic/claude-opus-5.6", "planner"},
        {:openai, "openai/gpt-6.3-astra", "planner"},
        {:google, "google/gemini-4-neon", "planner"},
        {:deepseek, "deepseek/deepseek-v4.1-flash-1214", "builder"},
        {:qwen, "qwen/qwen3-coder", "builder"},
        {:moonshot, "moonshotai/kimi-k2", "builder"},
        {:zhipu, "z-ai/glm-4.5", "builder"},
        {:meta, "meta/muse-ember-1.1", "reviewer"},
        {:xai, "x-ai/grok-3", "planner"},
        {:minimax, "minimax/minimax-m2", "builder"},
        {:mistral, "mistralai/mistral-5-nano", "builder"},
        {:tencent, "tencent/hy4.1-flash", "builder"},
        {:subq, "subq/subq-savant-1.5", "builder"},
        {:harness, nil, "system"}
      ]

      for {expected_provider, model, role} <- provider_samples, size <- [:xs, :sm, :md] do
        html =
          render_component(&ModelLogos.avatar/1, %{
            role: role,
            author: "Agent",
            model: model,
            size: size
          })

        assert html =~ ~s(data-provider="#{expected_provider}")
        assert html =~ "<svg"
        assert html =~ ~s(aria-hidden="true")
        refute html =~ "style="
        refute Regex.match?(~r/\bborder(?:\s|-|")/, html)
      end
    end

    test "renders clean human monogram or safe actor_avatar_url for user messages" do
      monogram_html =
        render_component(&ModelLogos.avatar/1, %{
          role: "user",
          author: "Ryan Mahoney",
          size: :md
        })

      assert monogram_html =~ ~s(data-provider="user")
      assert monogram_html =~ "bg-[#EBF0F4] text-[#243447]"
      assert monogram_html =~ "RM"
      refute monogram_html =~ "<svg"
      refute monogram_html =~ "style="

      photo_html =
        render_component(&ModelLogos.avatar/1, %{
          role: "user",
          author: "Ryan Mahoney",
          message: %{
            role: "user",
            author: "Ryan Mahoney",
            actor_avatar_url: "https://avatars.example.com/ryan.png"
          }
        })

      assert photo_html =~ "<img"
      assert photo_html =~ ~s(src="https://avatars.example.com/ryan.png")
      refute photo_html =~ "style="

      unsafe_html =
        render_component(&ModelLogos.avatar/1, %{
          role: "user",
          author: "Ryan Mahoney",
          avatar_url: "javascript:alert(1)"
        })

      refute unsafe_html =~ "<img"
      assert unsafe_html =~ "RM"

      version = Ecto.UUID.generate()

      profile_html =
        render_component(&ModelLogos.avatar/1, %{
          id: "avatar-42",
          role: "user",
          author: "Ryan Mahoney",
          profile_image_version: version
        })

      assert profile_html =~ ~s(id="avatar-42")
      assert profile_html =~ ~s(phx-hook="ProfileImage")
      assert profile_html =~ ~s(src="/profile-images/#{version}")
      assert profile_html =~ "RM"
      refute profile_html =~ "style="
    end

    test "renders clean monogram fallback for unknown custom models" do
      html =
        render_component(&ModelLogos.avatar/1, %{
          role: "planner",
          author: "Custom Nova",
          model: "acme/nova-1",
          size: :md
        })

      assert html =~ ~s(data-provider="unknown")
      assert html =~ "CN"
      refute html =~ "<svg"
      refute html =~ "style="
    end
  end
end
