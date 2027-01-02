defmodule FactoryHarnessUiWeb.ModelLogos do
  @moduledoc """
  Inline SVG provider & model logo avatars for thread messages, replies, and
  harness notices.

  Zero inline `style=` attributes (strict CSP compliant) and zero outer `1px`
  borders on rounded avatar tiles — each provider renders a crisp inline SVG
  mark inside a soft brand-tinted tile.
  """
  use Phoenix.Component

  @type provider ::
          :user
          | :anthropic
          | :openai
          | :google
          | :deepseek
          | :qwen
          | :moonshot
          | :zhipu
          | :meta
          | :xai
          | :minimax
          | :mistral
          | :tencent
          | :subq
          | :harness
          | :unknown

  @providers [
    :anthropic,
    :openai,
    :google,
    :deepseek,
    :qwen,
    :moonshot,
    :zhipu,
    :meta,
    :xai,
    :minimax,
    :mistral,
    :tencent,
    :subq,
    :harness,
    :user,
    :unknown
  ]

  @anthropic_re ~r/(?:^|[^a-z])(claude|anthropic|opus|sonnet|haiku|fable)(?:$|[^a-z])/i
  @openai_re ~r/(?:^|[^a-z])(openai|codex|chatgpt|gpt|astra|luna|terra)(?:$|[^a-z])|(?:^|[^a-z0-9])o[134](?:$|[^a-z0-9])/i
  @google_re ~r/(?:^|[^a-z])(google|gemini|agy|antigravity|neon|helium|carbon|hydrogen|argon)(?:$|[^a-z])/i
  @deepseek_re ~r/(?:^|[^a-z])deepseek(?:$|[^a-z])|deepseek/i
  @qwen_re ~r/(?:^|[^a-z])(qwen|alibaba)(?:$|[^a-z])/i
  @moonshot_re ~r/(?:^|[^a-z])(kimi|moonshot|moonshotai)(?:$|[^a-z])/i
  @zhipu_re ~r/(?:^|[^a-z])(glm|zhipu|zhipuai|z\.ai|z-ai|zai)(?:$|[^a-z])/i
  @meta_re ~r/(?:^|[^a-z])(llama|meta|muse)(?:$|[^a-z])/i
  @xai_re ~r/(?:^|[^a-z])(grok|xai|x-ai|x\.ai)(?:$|[^a-z])/i
  @minimax_re ~r/(?:^|[^a-z])minimax(?:$|[^a-z])/i
  @mistral_re ~r/(?:^|[^a-z])(mistral|mistralai|mixtral|codestral|pixtral)(?:$|[^a-z])/i
  @tencent_re ~r/(?:^|[^a-z])(tencent|hunyuan|hy4)(?:$|[^a-z])/i
  @subq_re ~r/(?:^|[^a-z])(subq|subquadratic|savant)(?:$|[^a-z])/i
  @harness_re ~r/(?:^|[^a-z])(factory\s+harness|harness|verifier|sandbox|decision\s+router)(?:$|[^a-z])/i

  @doc "Lists all supported provider atoms."
  @spec providers() :: [provider()]
  def providers, do: @providers

  @doc """
  Resolves the provider family atom for a message, model identifier, author,
  role, and optional thread fallback.

  Accepts either a keyword list or a map with any combination of:
  - `:model` — explicit model string (e.g. `"anthropic/claude-opus-5.6"`)
  - `:message` — message struct/map with `:role`, `:author`, `:metadata`
  - `:metadata` — metadata map (checks `"summoned_model"`, `"model"`,
    `"planner_model"`, `"planner"`, `"summoned_alias"`, `"builder_model"`,
    `"reviewer_model"`)
  - `:thread` — thread struct/map fallback (`planner`, `builder`, `reviewer`,
    `conversation_model`)
  - `:author` — display author string
  - `:role` — message role (`"user"`, `"planner"`, `"builder"`, `"reviewer"`,
    `"system"`)
  """
  @spec provider_for(keyword() | map()) :: provider()
  def provider_for(opts) when is_list(opts) do
    opts |> Map.new() |> provider_for()
  end

  def provider_for(%{} = opts) do
    message = Map.get(opts, :message) || Map.get(opts, "message")
    thread = Map.get(opts, :thread) || Map.get(opts, "thread")
    role = normalize_str(Map.get(opts, :role) || Map.get(opts, "role") || field(message, :role))

    author =
      normalize_str(Map.get(opts, :author) || Map.get(opts, "author") || field(message, :author))

    explicit_model = normalize_str(Map.get(opts, :model) || Map.get(opts, "model"))

    metadata =
      case Map.get(opts, :metadata) || Map.get(opts, "metadata") || field(message, :metadata) do
        %{} = map -> map
        _ -> %{}
      end

    cond do
      role == "user" ->
        :user

      role == "system" ->
        :harness

      true ->
        # A recorded model identifies the sender even when we have no logo for it.
        model =
          explicit_model || meta_str(metadata, "summoned_model") || meta_str(metadata, "model") ||
            meta_str(metadata, "planner_model") || meta_str(metadata, "builder_model") ||
            meta_str(metadata, "reviewer_model")

        if model do
          match_provider(model) || :unknown
        else
          hints = [meta_str(metadata, "planner"), meta_str(metadata, "summoned_alias"), author]

          thread_model =
            thread_candidates(role, metadata, thread) |> Enum.find_value(&normalize_str/1)

          find_model_provider(hints ++ [thread_model]) ||
            if is_binary(author) and Regex.match?(@harness_re, author),
              do: :harness,
              else: :unknown
        end
    end
  end

  def provider_for(_), do: :unknown

  @doc """
  Renders a crisp inline SVG model/provider avatar (or human monogram/photo
  avatar for `role == "user"`).
  """
  attr :id, :string, default: nil
  attr :role, :string, default: nil
  attr :author, :string, default: nil
  attr :model, :string, default: nil
  attr :message, :map, default: nil
  attr :metadata, :map, default: nil
  attr :thread, :map, default: nil
  attr :avatar_url, :string, default: nil
  attr :profile_image_version, :string, default: nil
  attr :size, :atom, default: :md, values: [:xs, :sm, :md]
  attr :class, :any, default: nil

  def avatar(assigns) do
    provider =
      provider_for(
        role: assigns.role,
        author: assigns.author,
        model: assigns.model,
        message: assigns.message,
        metadata: assigns.metadata,
        thread: assigns.thread
      )

    author = assigns.author || field(assigns.message, :author)
    avatar_url = safe_avatar_url(assigns.avatar_url || field(assigns.message, :actor_avatar_url))

    show_profile_image? =
      provider == :user and is_binary(assigns.profile_image_version) and
        FactoryHarnessUi.ProfileImages.valid_id?(assigns.profile_image_version)

    attach_profile_hook? = provider == :user and is_binary(assigns.id)

    assigns =
      assigns
      |> assign(:provider, provider)
      |> assign(:display_author, author)
      |> assign(:safe_avatar_url, avatar_url)
      |> assign(:show_profile_image?, show_profile_image?)
      |> assign(:attach_profile_hook?, attach_profile_hook?)
      |> assign(:tile_class, tile_size_class(assigns.size))
      |> assign(:tone_class, tile_tone_class(provider))
      |> assign(:icon_class, icon_size_class(assigns.size))
      |> assign(:monogram_class, monogram_size_class(assigns.size))

    ~H"""
    <%= cond do %>
      <% @provider == :user and (@show_profile_image? or (@attach_profile_hook? and not is_binary(@safe_avatar_url))) -> %>
        <span
          id={@id}
          aria-hidden="true"
          data-provider="user"
          phx-hook={@attach_profile_hook? && "ProfileImage"}
          data-profile-image-fallback={if @show_profile_image?, do: @profile_image_version, else: nil}
          class={["relative overflow-hidden", @tile_class, @tone_class, @class]}
        >
          <span data-profile-image-fallback-text class={@monogram_class}>{monogram(@display_author)}</span>
          <img
            :if={@show_profile_image?}
            data-profile-image-img
            data-version={@profile_image_version}
            src={"/profile-images/#{@profile_image_version}"}
            alt=""
            class="absolute inset-0 hidden h-full w-full object-cover"
          />
        </span>
      <% @provider == :user and is_binary(@safe_avatar_url) -> %>
        <img
          src={@safe_avatar_url}
          alt=""
          aria-hidden="true"
          data-provider="user"
          class={[@tile_class, "bg-[#EBF0F4] object-cover", @class]}
        />
      <% true -> %>
        <span
          aria-hidden="true"
          data-provider={@provider}
          class={[@tile_class, @tone_class, @class]}
        >
          <%= if @provider in [:user, :unknown] do %>
            <span class={@monogram_class}>{monogram(@display_author)}</span>
          <% else %>
            <.provider_svg provider={@provider} class={@icon_class} />
          <% end %>
        </span>
    <% end %>
    """
  end

  attr :provider, :atom, required: true
  attr :class, :string, required: true

  defp provider_svg(%{provider: :anthropic} = assigns) do
    # Crisp 8-ray Anthropic / Claude geometric starburst
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      aria-hidden="true"
      focusable="false"
    >
      <g stroke="currentColor" stroke-width="2.1" stroke-linecap="round">
        <line x1="12" y1="3" x2="12" y2="9.2" />
        <line x1="12" y1="14.8" x2="12" y2="21" />
        <line x1="3" y1="12" x2="9.2" y2="12" />
        <line x1="14.8" y1="12" x2="21" y2="12" />
        <line x1="5.6" y1="5.6" x2="9.9" y2="9.9" />
        <line x1="14.1" y1="14.1" x2="18.4" y2="18.4" />
        <line x1="18.4" y1="5.6" x2="14.1" y2="9.9" />
        <line x1="9.9" y1="14.1" x2="5.6" y2="18.4" />
      </g>
      <circle cx="12" cy="12" r="2.2" fill="currentColor" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :openai} = assigns) do
    # Crisp 6-petal hexagonal geometric OpenAI knot
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.75"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M12 3.2a3.7 3.7 0 0 1 3.5 2.5l-3.5 2-3.5-2A3.7 3.7 0 0 1 12 3.2Z" />
      <path d="M19.6 7.6a3.7 3.7 0 0 1-.4 4.3l-3.5-2V5.9a3.7 3.7 0 0 1 3.9 1.7Z" />
      <path d="M19.6 16.4a3.7 3.7 0 0 1-3.9 1.7v-4l3.5-2a3.7 3.7 0 0 1 .4 4.3Z" />
      <path d="M12 20.8a3.7 3.7 0 0 1-3.5-2.5l3.5-2 3.5 2a3.7 3.7 0 0 1-3.5 2.5Z" />
      <path d="M4.4 16.4a3.7 3.7 0 0 1 .4-4.3l3.5 2v4a3.7 3.7 0 0 1-3.9-1.7Z" />
      <path d="M4.4 7.6a3.7 3.7 0 0 1 3.9-1.7v4l-3.5 2a3.7 3.7 0 0 1-.4-4.3Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :google} = assigns) do
    # Crisp Gemini 4-point sparkle
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M12 2.5C12.7 7.6 16.4 11.3 21.5 12C16.4 12.7 12.7 16.4 12 21.5C11.3 16.4 7.6 12.7 2.5 12C7.6 11.3 11.3 7.6 12 2.5Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :deepseek} = assigns) do
    # Crisp DeepSeek geometric whale/wave fin emblem
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M4.2 14.4c.5-4.3 4.2-7.4 8.7-7.4 2.7 0 5 1.1 6.7 2.9.6.6.4 1.6-.4 1.8-1.4.4-2.5.1-3.6-.5-.7 2.1-2.5 3.6-4.9 3.9 1.6.9 3.8 1.2 6.4.4.7-.2 1.2.6.8 1.2-1.7 2.2-4.6 3.5-7.9 3.1-3.8-.4-6.2-2.4-5.8-5.4Z" />
      <path d="M15.8 6.8c.9-1.5 2.5-2.5 4.4-2.6-.3 1.8-1.2 3.3-2.6 4.2l-1.8-1.6Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :qwen} = assigns) do
    # Crisp Qwen geometric faceted hexagon-star mark
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.9"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
    >
      <polygon points="12,3 19.5,7.4 19.5,16.6 12,21 4.5,16.6 4.5,7.4" />
      <polygon points="12,7.2 16.2,12 12,16.8 7.8,12" />
      <line x1="14.5" y1="14.5" x2="19.5" y2="19.5" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :moonshot} = assigns) do
    # Crisp Moonshot crescent moon + bright accent star
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M15.2 3.8A8.3 8.3 0 1 0 20.2 15.8A6.6 6.6 0 1 1 15.2 3.8Z" />
      <path d="M18.2 4.8L18.8 6.4L20.4 7L18.8 7.6L18.2 9.2L17.6 7.6L16 7L17.6 6.4Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :zhipu} = assigns) do
    # Crisp Zhipu / Z.ai bold geometric Z mark
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M4.5 5.2H19.5V8.3L9.8 15.7H19.5V18.8H4.5V15.7L14.2 8.3H4.5V5.2Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :meta} = assigns) do
    # Crisp Meta continuous infinity loop
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2.2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M6.8 16.5C4.5 16.5 3 14.7 3 12.2C3 9.6 4.7 7.5 7 7.5C9.2 7.5 10.6 9.2 12 11.6C13.4 9.2 14.8 7.5 17 7.5C19.3 7.5 21 9.6 21 12.2C21 14.7 19.5 16.5 17.2 16.5C15.1 16.5 13.7 14.9 12 12.5C10.3 14.9 8.9 16.5 6.8 16.5Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :xai} = assigns) do
    # Crisp xAI geometric slash / crossed X mark
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M4.2 19.5L16.8 4.5H20L7.4 19.5H4.2Z" />
      <path d="M4.6 4.5H8L11.4 9.2L9.6 11.4L4.6 4.5Z" />
      <path d="M14.4 12.6L16.2 10.4L19.8 19.5H16.5L14.4 12.6Z" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :minimax} = assigns) do
    # Crisp MiniMax five-bar harmonic wave
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <rect x="3.2" y="9.2" width="2.5" height="5.6" rx="1.25" />
      <rect x="7.1" y="6.2" width="2.5" height="11.6" rx="1.25" />
      <rect x="11" y="3.8" width="2.5" height="16.4" rx="1.25" />
      <rect x="14.9" y="6.8" width="2.5" height="10.4" rx="1.25" />
      <rect x="18.8" y="9.2" width="2.5" height="5.6" rx="1.25" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :mistral} = assigns) do
    # Crisp Mistral stepped block-M mark
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden="true"
      focusable="false"
    >
      <rect x="3.5" y="4.5" width="3.4" height="3" />
      <rect x="17.1" y="4.5" width="3.4" height="3" />
      <rect x="3.5" y="7.5" width="6.8" height="3" />
      <rect x="13.7" y="7.5" width="6.8" height="3" />
      <rect x="3.5" y="10.5" width="17" height="3" />
      <rect x="3.5" y="13.5" width="3.4" height="3" />
      <rect x="10.3" y="13.5" width="3.4" height="3" />
      <rect x="17.1" y="13.5" width="3.4" height="3" />
      <rect x="3.5" y="16.5" width="3.4" height="3" />
      <rect x="17.1" y="16.5" width="3.4" height="3" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :tencent} = assigns) do
    # Crisp Tencent Hunyuan interlocking orbital arcs + core node
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2.1"
      stroke-linecap="round"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M5.5 14.5A7.2 7.2 0 0 1 16.5 6.2" />
      <path d="M18.5 9.5A7.2 7.2 0 0 1 7.5 17.8" />
      <circle cx="12" cy="12" r="2.3" fill="currentColor" stroke="none" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :subq} = assigns) do
    # Crisp SubQ geometric diamond + pulse mark
    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
    >
      <polygon points="12,3.2 20.8,12 12,20.8 3.2,12" />
      <path d="M8.5 12H10.5L12 9.5L13.5 14.5L15.5 12" />
    </svg>
    """
  end

  defp provider_svg(%{provider: :harness} = assigns) do
    # PathGuided Assembly Line (PAL) emblem matching Components.brand_mark/1
    ~H"""
    <svg
      class={@class}
      viewBox="14 14 100 100"
      fill="none"
      stroke="currentColor"
      stroke-width="10.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M28 62 V26 H43 C55 26 55 46 43 46 H28" />
      <path d="M74 62 L84 31 C86 25 90 25 92 31 L102 62" />
      <path d="M78 50 H98" />
      <path d="M28 76 V91 C28 100 35 104 47 104 H88 C96 104 100 99 102 92" />
    </svg>
    """
  end

  # --- Provider Matching Helpers ---

  defp find_model_provider(candidates) do
    Enum.find_value(candidates, fn
      value when is_binary(value) and value != "" -> match_provider(value)
      _ -> nil
    end)
  end

  defp match_provider(value) do
    cond do
      Regex.match?(@anthropic_re, value) -> :anthropic
      Regex.match?(@openai_re, value) -> :openai
      Regex.match?(@google_re, value) -> :google
      Regex.match?(@deepseek_re, value) -> :deepseek
      Regex.match?(@qwen_re, value) -> :qwen
      Regex.match?(@moonshot_re, value) -> :moonshot
      Regex.match?(@zhipu_re, value) -> :zhipu
      Regex.match?(@meta_re, value) -> :meta
      Regex.match?(@xai_re, value) -> :xai
      Regex.match?(@minimax_re, value) -> :minimax
      Regex.match?(@mistral_re, value) -> :mistral
      Regex.match?(@tencent_re, value) -> :tencent
      Regex.match?(@subq_re, value) -> :subq
      true -> nil
    end
  end

  defp thread_candidates(_role, _metadata, nil), do: []

  defp thread_candidates("planner", metadata, thread) do
    if metadata["conversation_reply"] == true do
      [field(thread, :conversation_model), field(thread, :planner)]
    else
      [field(thread, :planner), field(thread, :conversation_model)]
    end
  end

  defp thread_candidates("builder", _metadata, thread), do: [field(thread, :builder)]
  defp thread_candidates("reviewer", _metadata, thread), do: [field(thread, :reviewer)]

  defp thread_candidates(_role, _metadata, thread) do
    [field(thread, :planner), field(thread, :builder), field(thread, :reviewer)]
  end

  defp field(nil, _key), do: nil

  defp field(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp field(_, _), do: nil

  defp meta_str(metadata, key) when is_map(metadata) do
    normalize_str(Map.get(metadata, key))
  end

  defp normalize_str(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_str(_), do: nil

  defp safe_avatar_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    if String.starts_with?(trimmed, ["https://", "http://", "/"]),
      do: trimmed,
      else: nil
  end

  defp safe_avatar_url(_), do: nil

  # --- Sizing & Styling (Zero outer border on rounded tiles, zero inline style=) ---

  defp tile_size_class(:md),
    do: "mt-0.5 grid h-9 w-9 shrink-0 place-items-center rounded-[9px]"

  defp tile_size_class(:sm),
    do: "grid h-7 w-7 shrink-0 place-items-center rounded-[7px]"

  defp tile_size_class(:xs),
    do: "grid h-5 w-5 shrink-0 place-items-center rounded-[5px]"

  defp icon_size_class(:md), do: "h-[19px] w-[19px] shrink-0"
  defp icon_size_class(:sm), do: "h-4 w-4 shrink-0"
  defp icon_size_class(:xs), do: "h-3 w-3 shrink-0"

  defp monogram_size_class(:md), do: "font-display text-[12.5px] font-bold leading-none"
  defp monogram_size_class(:sm), do: "font-display text-[11px] font-bold leading-none"
  defp monogram_size_class(:xs), do: "font-mono text-[9.5px] font-semibold leading-none"

  defp tile_tone_class(:user), do: "bg-[#EBF0F4] text-[#243447]"

  defp tile_tone_class(:anthropic),
    do: "bg-[#FBF3EE] text-[#C86442] shadow-[0_1px_2px_rgba(200,100,66,0.12)]"

  defp tile_tone_class(:openai),
    do: "bg-[#F1F5F9] text-[#111827] shadow-[0_1px_2px_rgba(17,24,39,0.10)]"

  defp tile_tone_class(:google),
    do: "bg-[#EEF5FF] text-[#1A73E8] shadow-[0_1px_2px_rgba(26,115,232,0.12)]"

  defp tile_tone_class(:deepseek),
    do: "bg-[#EEF2FF] text-[#3B5BDB] shadow-[0_1px_2px_rgba(59,91,219,0.12)]"

  defp tile_tone_class(:qwen),
    do: "bg-[#F3EEFF] text-[#6D28D9] shadow-[0_1px_2px_rgba(109,40,217,0.12)]"

  defp tile_tone_class(:moonshot),
    do: "bg-[#EFF2F7] text-[#182332] shadow-[0_1px_2px_rgba(24,35,50,0.12)]"

  defp tile_tone_class(:zhipu),
    do: "bg-[#ECFEFF] text-[#0E7490] shadow-[0_1px_2px_rgba(14,116,144,0.12)]"

  defp tile_tone_class(:meta),
    do: "bg-[#EFF6FF] text-[#1D4ED8] shadow-[0_1px_2px_rgba(29,78,216,0.12)]"

  defp tile_tone_class(:xai),
    do: "bg-[#F3F4F6] text-[#111827] shadow-[0_1px_2px_rgba(17,24,39,0.10)]"

  defp tile_tone_class(:minimax),
    do: "bg-[#FFF1F2] text-[#E11D48] shadow-[0_1px_2px_rgba(225,29,72,0.12)]"

  defp tile_tone_class(:mistral),
    do: "bg-[#FFFBEB] text-[#D97706] shadow-[0_1px_2px_rgba(217,119,6,0.12)]"

  defp tile_tone_class(:tencent),
    do: "bg-[#EFF6FF] text-[#0052D9] shadow-[0_1px_2px_rgba(0,82,217,0.12)]"

  defp tile_tone_class(:subq),
    do: "bg-[#F0FDFA] text-[#0F766E] shadow-[0_1px_2px_rgba(15,118,110,0.12)]"

  defp tile_tone_class(:harness),
    do: "bg-pine-bg text-pine-fg shadow-[0_1px_2px_rgba(25,100,86,0.14)]"

  defp tile_tone_class(:unknown), do: "bg-surface text-ink-2"

  defp monogram(nil), do: "FH"
  defp monogram(""), do: "FH"

  defp monogram(name) when is_binary(name) do
    words =
      name
      |> String.replace(~r/[^A-Za-z0-9\s-]/u, " ")
      |> String.split(~r/[\s-]+/, trim: true)

    case words do
      [first, second | _] ->
        String.upcase(String.first(first) || "") <> String.upcase(String.first(second) || "")

      [single] ->
        case String.length(single) do
          0 -> "FH"
          1 -> String.upcase(single)
          _ -> String.upcase(String.at(single, 0)) <> String.downcase(String.at(single, 1))
        end

      _ ->
        "FH"
    end
  end

  defp monogram(_), do: "FH"
end
