defmodule FactoryHarnessUi.Emojis do
  @moduledoc """
  Curated Slack-style standard Unicode emoji catalog, reaction token validation,
  shortcode resolution, and workspace-scoped custom raster emoji management.
  """

  import Ecto.Query, warn: false

  alias FactoryHarnessUi.{Repo, RuntimeConfig, SpecFiles, Workspaces}
  alias FactoryHarnessUi.Emojis.CustomEmoji
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_bytes CustomEmoji.max_bytes()
  @allowed_content_types CustomEmoji.allowed_content_types()
  @shortcode_regex CustomEmoji.shortcode_regex()
  @custom_token_regex ~r/\A:([a-z0-9][a-z0-9_-]{0,31}):\z/
  @categories [
    "Quick",
    "Smileys",
    "Gestures",
    "Dev & Work",
    "Objects",
    "Symbols",
    "Celebration"
  ]

  @quick_shortcodes MapSet.new([
                      "+1",
                      "heart",
                      "tada",
                      "raised_hands",
                      "eyes",
                      "rocket",
                      "fire",
                      "white_check_mark",
                      "100",
                      "sparkles",
                      "pray",
                      "clap",
                      "joy",
                      "thinking_face",
                      "bug",
                      "ship",
                      "zap",
                      "bulb"
                    ])

  # Curated ~225 Slack-style Unicode emojis across 6 primary categories plus Quick.
  # Format: {emoji, shortcode, category, aliases, keywords}
  @raw_catalog [
    # --- Smileys ---
    {"😀", "grinning", "Smileys", [], ["smile", "happy", "face"]},
    {"😃", "smiley", "Smileys", [], ["smile", "happy", "joy"]},
    {"😄", "smile", "Smileys", [], ["happy", "joy", "laugh"]},
    {"😁", "grin", "Smileys", [], ["happy", "teeth"]},
    {"😆", "laughing", "Smileys", ["satisfied"], ["happy", "haha", "lol"]},
    {"😅", "sweat_smile", "Smileys", [], ["phew", "relief", "hot"]},
    {"🤣", "rofl", "Smileys", [], ["lol", "laugh", "floor"]},
    {"😂", "joy", "Smileys", [], ["tears", "lol", "haha", "laugh"]},
    {"🙂", "slightly_smiling_face", "Smileys", [], ["smile", "ok", "fine"]},
    {"🙃", "upside_down_face", "Smileys", [], ["sarcasm", "silly"]},
    {"😉", "wink", "Smileys", [], ["flirt", "hint"]},
    {"😊", "blush", "Smileys", [], ["smile", "happy", "warm"]},
    {"😇", "innocent", "Smileys", [], ["angel", "halo"]},
    {"🥰", "smiling_face_with_3_hearts", "Smileys", ["hearts_face"], ["love", "adore"]},
    {"😍", "heart_eyes", "Smileys", [], ["love", "crush", "awesome"]},
    {"🤩", "star_struck", "Smileys", [], ["wow", "excited", "amazing"]},
    {"😘", "kissing_heart", "Smileys", [], ["love", "kiss"]},
    {"😋", "yum", "Smileys", [], ["delicious", "food", "tasty"]},
    {"😜", "stuck_out_tongue_winking_eye", "Smileys", ["wink_tongue"], ["playful", "prank"]},
    {"🤪", "zany_face", "Smileys", [], ["goofy", "wild", "crazy"]},
    {"🤨", "raised_eyebrow", "Smileys", [], ["skeptical", "hmm", "doubt"]},
    {"🧐", "monocle_face", "Smileys", [], ["inspect", "review", "curious"]},
    {"🤓", "nerd_face", "Smileys", [], ["geek", "smart", "code"]},
    {"😎", "sunglasses", "Smileys", [], ["cool", "chill", "slick"]},
    {"🥳", "partying_face", "Smileys", [], ["party", "celebrate", "woohoo"]},
    {"😏", "smirk", "Smileys", [], ["smug", "clever"]},
    {"😒", "unamused", "Smileys", [], ["meh", "annoyed"]},
    {"😞", "disappointed", "Smileys", [], ["sad", "bummer"]},
    {"😔", "pensive", "Smileys", [], ["sad", "thoughtful"]},
    {"😕", "confused", "Smileys", [], ["huh", "unsure"]},
    {"🥺", "pleading_face", "Smileys", [], ["please", "puppy"]},
    {"😢", "cry", "Smileys", [], ["sad", "tear"]},
    {"😭", "sob", "Smileys", [], ["crying", "sad", "loud"]},
    {"😤", "triumph", "Smileys", [], ["steam", "determined", "frustrated"]},
    {"😠", "angry", "Smileys", [], ["mad", "annoyed"]},
    {"🤯", "exploding_head", "Smileys", ["mind_blown"], ["wow", "shocked", "amazed"]},
    {"😳", "flushed", "Smileys", [], ["embarrassed", "shy"]},
    {"😱", "scream", "Smileys", [], ["omg", "shock", "horror"]},
    {"😰", "cold_sweat", "Smileys", [], ["nervous", "anxious"]},
    {"🤔", "thinking_face", "Smileys", ["thinking", "hmm"], ["think", "wonder", "question"]},
    {"🫣", "peeking_eye", "Smileys", [], ["nervous", "peek", "shy"]},
    {"🤭", "hand_over_mouth", "Smileys", [], ["oops", "giggle"]},
    {"🤫", "shushing_face", "Smileys", [], ["quiet", "secret"]},
    {"🫡", "saluting_face", "Smileys", ["salute"], ["respect", "aye", "roger", "on_it"]},
    {"🫠", "melting_face", "Smileys", ["melting"], ["oops", "hot", "awkward"]},
    {"😬", "grimacing", "Smileys", [], ["awkward", "yikes", "oops"]},
    {"🙄", "roll_eyes", "Smileys", [], ["ugh", "whatever"]},
    {"😴", "sleeping", "Smileys", [], ["tired", "zzz", "nap"]},
    {"🤒", "face_with_thermometer", "Smileys", ["sick"], ["ill", "fever"]},
    {"🤕", "face_with_head_bandage", "Smileys", ["hurt"], ["ouch", "injured"]},
    {"🥵", "hot_face", "Smileys", [], ["sweat", "spicy"]},
    {"🥶", "cold_face", "Smileys", [], ["freezing", "chilly"]},
    {"😵", "dizzy_face", "Smileys", [], ["whoa", "confused"]},
    {"🤠", "cowboy_hat_face", "Smileys", ["cowboy"], ["yeehaw", "howdy"]},
    {"👻", "ghost", "Smileys", [], ["spooky", "boo"]},
    {"💀", "skull", "Smileys", [], ["dead", "lol", "rip"]},
    {"🤖", "robot", "Smileys", ["robot_face"], ["ai", "bot", "agent", "automation"]},
    {"👾", "space_invader", "Smileys", [], ["game", "alien", "retro"]},

    # --- Gestures ---
    {"👍", "+1", "Gestures", ["thumbsup", "yes", "approve"], ["ok", "lgtm", "agree", "good"]},
    {"👎", "-1", "Gestures", ["thumbsdown", "no"], ["disagree", "bad", "reject"]},
    {"👌", "ok_hand", "Gestures", [], ["perfect", "good", "nice"]},
    {"✌️", "v", "Gestures", ["peace"], ["victory", "two"]},
    {"🤞", "crossed_fingers", "Gestures", [], ["luck", "hope"]},
    {"🤟", "love_you_gesture", "Gestures", [], ["rock", "love"]},
    {"🤘", "metal", "Gestures", [], ["rock", "awesome"]},
    {"🤙", "call_me_hand", "Gestures", ["shaka"], ["call", "chill"]},
    {"👈", "point_left", "Gestures", [], ["left", "direction"]},
    {"👉", "point_right", "Gestures", [], ["right", "direction", "next"]},
    {"👆", "point_up_2", "Gestures", [], ["up", "above", "this"]},
    {"👇", "point_down", "Gestures", [], ["down", "below"]},
    {"☝️", "point_up", "Gestures", [], ["one", "note", "idea"]},
    {"👋", "wave", "Gestures", [], ["hello", "hi", "bye", "welcome"]},
    {"✋", "raised_hand", "Gestures", ["hand"], ["stop", "highfive", "wait"]},
    {"👏", "clap", "Gestures", [], ["bravo", "applause", "congrats", "nice"]},
    {"🙌", "raised_hands", "Gestures", ["hooray"], ["celebrate", "yay", "woohoo", "praise"]},
    {"🫶", "heart_hands", "Gestures", [], ["love", "appreciate", "thanks"]},
    {"🤝", "handshake", "Gestures", [], ["deal", "agreed", "partner"]},
    {"🙏", "pray", "Gestures", ["thank_you", "please"], ["thanks", "grateful", "hope"]},
    {"💪", "muscle", "Gestures", [], ["strong", "flex", "power"]},
    {"✍️", "writing_hand", "Gestures", [], ["write", "note", "edit"]},
    {"🤦", "facepalm", "Gestures", [], ["doh", "oops", "smh"]},
    {"🤷", "shrug", "Gestures", [], ["idk", "dunno", "whatever"]},
    {"🙋", "raising_hand", "Gestures", [], ["me", "volunteer", "question"]},
    {"🧑‍💻", "technologist", "Gestures", ["developer", "coder"], ["dev", "engineer", "code"]},

    # --- Dev & Work ---
    {"🚀", "rocket", "Dev & Work", ["launch"], ["ship", "deploy", "fast", "release"]},
    {"🐛", "bug", "Dev & Work", [], ["issue", "defect", "fix", "debug"]},
    {"🚢", "ship", "Dev & Work", ["shipit"], ["deploy", "release", "merge", "launch"]},
    {"⚡", "zap", "Dev & Work", ["lightning"], ["fast", "power", "energy", "perf"]},
    {"💡", "bulb", "Dev & Work", ["idea"], ["tip", "insight", "light", "bright"]},
    {"🔧", "wrench", "Dev & Work", [], ["fix", "tool", "config", "repair"]},
    {"🔨", "hammer", "Dev & Work", [], ["build", "tool", "fix"]},
    {"🛠️", "hammer_and_wrench", "Dev & Work", ["tools"], ["build", "maintenance", "dev"]},
    {"⚙️", "gear", "Dev & Work", ["settings"], ["config", "engine", "system"]},
    {"🧪", "test_tube", "Dev & Work", [], ["test", "experiment", "qa", "lab"]},
    {"🔬", "microscope", "Dev & Work", [], ["inspect", "investigate", "research"]},
    {"🔭", "telescope", "Dev & Work", [], ["explore", "vision", "horizon"]},
    {"💻", "computer", "Dev & Work", ["laptop"], ["code", "dev", "work"]},
    {"🖥️", "desktop_computer", "Dev & Work", [], ["screen", "monitor", "workstation"]},
    {"⌨️", "keyboard", "Dev & Work", [], ["type", "code", "input"]},
    {"📱", "iphone", "Dev & Work", ["mobile"], ["phone", "responsive", "app"]},
    {"📡", "satellite", "Dev & Work", [], ["signal", "broadcast", "sync"]},
    {"🔌", "electric_plug", "Dev & Work", ["plug"], ["plugin", "connect", "api"]},
    {"🔋", "battery", "Dev & Work", [], ["power", "charge", "energy"]},
    {"💾", "floppy_disk", "Dev & Work", ["save"], ["store", "disk", "backup"]},
    {"📁", "file_folder", "Dev & Work", ["folder"], ["directory", "files"]},
    {"📂", "open_file_folder", "Dev & Work", [], ["directory", "open", "files"]},
    {"📄", "page_facing_up", "Dev & Work", ["doc"], ["document", "file", "spec"]},
    {"📝", "memo", "Dev & Work", ["notes"], ["write", "spec", "doc", "edit"]},
    {"📋", "clipboard", "Dev & Work", [], ["checklist", "plan", "paste"]},
    {"📌", "pushpin", "Dev & Work", ["pin"], ["pinned", "important", "bookmark"]},
    {"📍", "round_pushpin", "Dev & Work", [], ["location", "pin", "marker"]},
    {"📎", "paperclip", "Dev & Work", [], ["attach", "attachment", "file"]},
    {"🔗", "link", "Dev & Work", [], ["url", "chain", "connect", "reference"]},
    {"🔍", "mag", "Dev & Work", ["search"], ["find", "inspect", "zoom", "audit"]},
    {"🔎", "mag_right", "Dev & Work", [], ["search", "find", "inspect"]},
    {"🔒", "lock", "Dev & Work", [], ["secure", "private", "auth", "encrypted"]},
    {"🔓", "unlock", "Dev & Work", [], ["open", "unblocked", "access"]},
    {"🔑", "key", "Dev & Work", [], ["secret", "token", "auth", "password"]},
    {"🛡️", "shield", "Dev & Work", [], ["security", "protect", "guard", "safe"]},
    {"🧱", "bricks", "Dev & Work", [], ["build", "foundation", "infra"]},
    {"📦", "package", "Dev & Work", [], ["release", "bundle", "dep", "box"]},
    {"📤", "outbox_tray", "Dev & Work", [], ["send", "export", "upload"]},
    {"📥", "inbox_tray", "Dev & Work", [], ["receive", "import", "download"]},
    {"📊", "bar_chart", "Dev & Work", [], ["metrics", "stats", "analytics"]},
    {"📈", "chart_with_upwards_trend", "Dev & Work", ["stonks"], ["growth", "up", "metrics"]},
    {"📉", "chart_with_downwards_trend", "Dev & Work", [], ["down", "drop", "latency"]},
    {"🗓️", "calendar", "Dev & Work", ["spiral_calendar"], ["date", "schedule", "milestone"]},
    {"⏰", "alarm_clock", "Dev & Work", [], ["time", "deadline", "reminder"]},
    {"⏳", "hourglass_flowing_sand", "Dev & Work", ["hourglass"], ["waiting", "loading", "time"]},
    {"🧭", "compass", "Dev & Work", [], ["navigate", "explore", "direction", "guide"]},
    {"🏷️", "label", "Dev & Work", ["tag"], ["category", "release", "version"]},
    {"🔖", "bookmark", "Dev & Work", [], ["save", "reference", "mark"]},
    {"🧹", "broom", "Dev & Work", [], ["cleanup", "refactor", "tidy", "sweep"]},
    {"🧯", "fire_extinguisher", "Dev & Work", [], ["hotfix", "incident", "outage"]},

    # --- Objects ---
    {"☕", "coffee", "Objects", [], ["cafe", "morning", "caffeine", "break"]},
    {"🍵", "tea", "Objects", [], ["matcha", "drink", "calm"]},
    {"🍺", "beer", "Objects", [], ["cheers", "drink", "friday"]},
    {"🍕", "pizza", "Objects", [], ["food", "lunch", "party"]},
    {"🌮", "taco", "Objects", [], ["food", "tuesday"]},
    {"🍔", "hamburger", "Objects", ["burger"], ["food", "lunch"]},
    {"🍩", "doughnut", "Objects", ["donut"], ["sweet", "snack"]},
    {"🍪", "cookie", "Objects", [], ["snack", "browser", "sweet"]},
    {"🎂", "birthday", "Objects", ["cake"], ["celebrate", "party"]},
    {"🌱", "seedling", "Objects", [], ["grow", "new", "fresh", "green"]},
    {"🌲", "evergreen_tree", "Objects", ["pine"], ["tree", "forest", "nature"]},
    {"🌻", "sunflower", "Objects", [], ["flower", "bright", "happy"]},
    {"🌍", "earth_americas", "Objects", ["globe"], ["world", "global", "web"]},
    {"🌙", "crescent_moon", "Objects", ["moon"], ["night", "dark", "sleep"]},
    {"☀️", "sunny", "Objects", ["sun"], ["bright", "day", "light", "warm"]},
    {"⛅", "partly_sunny", "Objects", [], ["weather", "cloud"]},
    {"🌧️", "rain_cloud", "Objects", [], ["weather", "rain"]},
    {"❄️", "snowflake", "Objects", [], ["cold", "freeze", "winter"]},
    {"🌈", "rainbow", "Objects", [], ["color", "pride", "happy"]},
    {"🌊", "ocean", "Objects", ["water_wave"], ["wave", "sea", "flow"]},
    {"🔥", "fire", "Objects", ["lit", "flame"], ["hot", "awesome", "burn", "urgent"]},
    {"💧", "droplet", "Objects", [], ["water", "drop"]},
    {"💎", "gem", "Objects", ["diamond"], ["ruby", "precious", "quality"]},
    {"🧲", "magnet", "Objects", [], ["attract", "pull"]},
    {"🎧", "headphones", "Objects", [], ["music", "audio", "focus"]},
    {"🎤", "microphone", "Objects", ["mic"], ["voice", "speak", "audio"]},
    {"📣", "mega", "Objects", ["megaphone"], ["announce", "broadcast", "alert"]},
    {"🔔", "bell", "Objects", [], ["notify", "alert", "ping"]},
    {"🔕", "no_bell", "Objects", [], ["mute", "silent", "quiet"]},
    {"📚", "books", "Objects", [], ["docs", "read", "study", "library"]},
    {"📖", "book", "Objects", ["open_book"], ["read", "guide", "docs"]},
    {"✏️", "pencil2", "Objects", ["pencil"], ["edit", "write", "draft"]},
    {"🎨", "art", "Objects", ["palette"], ["design", "color", "ui", "ux"]},
    {"🧩", "jigsaw", "Objects", ["puzzle_piece"], ["component", "module", "fit"]},
    {"🎯", "dart", "Objects", ["bullseye", "target"], ["goal", "accurate", "hit"]},
    {"🎲", "game_die", "Objects", ["dice"], ["random", "chance"]},

    # --- Symbols ---
    {"✅", "white_check_mark", "Symbols", ["check", "done"], ["pass", "green", "verified", "ok"]},
    {"❌", "x", "Symbols", ["cross", "fail"], ["error", "no", "wrong", "delete"]},
    {"☑️", "ballot_box_with_check", "Symbols", [], ["checked", "task", "done"]},
    {"✔️", "heavy_check_mark", "Symbols", ["checkmark"], ["done", "ok", "yes"]},
    {"✖️", "heavy_multiplication_x", "Symbols", [], ["cancel", "close"]},
    {"➕", "heavy_plus_sign", "Symbols", ["plus"], ["add", "more"]},
    {"➖", "heavy_minus_sign", "Symbols", ["minus"], ["remove", "less"]},
    {"❓", "question", "Symbols", [], ["ask", "help", "why"]},
    {"❗", "exclamation", "Symbols", ["heavy_exclamation_mark"], ["important", "alert"]},
    {"‼️", "bangbang", "Symbols", [], ["urgent", "important"]},
    {"⁉️", "interrobang", "Symbols", [], ["what", "surprise"]},
    {"⚠️", "warning", "Symbols", ["caution"], ["alert", "danger", "careful"]},
    {"🚨", "rotating_light", "Symbols", ["siren"], ["incident", "urgent", "alert", "p0"]},
    {"🛑", "stop_sign", "Symbols", ["octagonal_sign"], ["halt", "block", "blocker"]},
    {"⛔", "no_entry", "Symbols", [], ["blocked", "forbidden"]},
    {"🚫", "no_entry_sign", "Symbols", [], ["ban", "disable", "no"]},
    {"💯", "100", "Symbols", ["hundred"], ["perfect", "score", "agree", "full"]},
    {"♻️", "recycle", "Symbols", [], ["refactor", "reuse", "loop"]},
    {"🔄", "arrows_counterclockwise", "Symbols", ["refresh", "sync"], ["reload", "retry"]},
    {"🔁", "repeat", "Symbols", [], ["loop", "again"]},
    {"➡️", "arrow_right", "Symbols", [], ["next", "forward"]},
    {"⬅️", "arrow_left", "Symbols", [], ["back", "previous"]},
    {"⬆️", "arrow_up", "Symbols", [], ["upgrade", "bump", "up"]},
    {"⬇️", "arrow_down", "Symbols", [], ["downgrade", "down"]},
    {"🔴", "red_circle", "Symbols", [], ["error", "fail", "live", "stop"]},
    {"🟠", "large_orange_circle", "Symbols", ["orange_circle"], ["warn", "pending"]},
    {"🟡", "large_yellow_circle", "Symbols", ["yellow_circle"], ["caution", "waiting"]},
    {"🟢", "large_green_circle", "Symbols", ["green_circle"], ["ok", "online", "pass"]},
    {"🔵", "large_blue_circle", "Symbols", ["blue_circle"], ["info", "active"]},
    {"🟣", "large_purple_circle", "Symbols", ["purple_circle"], ["design", "review"]},
    {"⚫", "black_circle", "Symbols", [], ["dark", "dot"]},
    {"⚪", "white_circle", "Symbols", [], ["light", "empty"]},
    {"⭐", "star", "Symbols", [], ["favorite", "rating", "highlight"]},
    {"🌟", "star2", "Symbols", [], ["glow", "shine", "awesome"]},
    {"💫", "dizzy", "Symbols", [], ["spark", "magic"]},
    {"✨", "sparkles", "Symbols", ["sparkle"], ["clean", "polish", "new", "magic", "ai"]},
    {"💥", "boom", "Symbols", ["collision"], ["crash", "impact", "bang"]},
    {"💬", "speech_balloon", "Symbols", [], ["chat", "comment", "discuss"]},
    {"💭", "thought_balloon", "Symbols", [], ["idea", "thinking"]},
    {"👀", "eyes", "Symbols", [], ["look", "looking", "review", "watching", "seen"]},
    {"👁️", "eye", "Symbols", [], ["watch", "view", "observe"]},
    {"❤️", "heart", "Symbols", ["red_heart"], ["love", "like", "thanks"]},
    {"🧡", "orange_heart", "Symbols", [], ["love", "warm"]},
    {"💛", "yellow_heart", "Symbols", [], ["love", "gold"]},
    {"💚", "green_heart", "Symbols", [], ["love", "pine", "healthy"]},
    {"💙", "blue_heart", "Symbols", [], ["love", "trust"]},
    {"💜", "purple_heart", "Symbols", [], ["love"]},
    {"🖤", "black_heart", "Symbols", [], ["love", "dark"]},
    {"🤍", "white_heart", "Symbols", [], ["love", "clean"]},
    {"💔", "broken_heart", "Symbols", [], ["sad", "broke"]},
    {"💖", "sparkling_heart", "Symbols", [], ["love", "appreciate"]},
    {"🏁", "checkered_flag", "Symbols", [], ["finish", "complete", "done"]},
    {"🚩", "triangular_flag_on_post", "Symbols", ["red_flag"], ["flag", "risk", "warning"]},

    # --- Celebration ---
    {"🎉", "tada", "Celebration", ["party_popper", "party"],
     ["celebrate", "congrats", "ship", "yay"]},
    {"🎊", "confetti_ball", "Celebration", ["confetti"], ["celebrate", "party"]},
    {"🎈", "balloon", "Celebration", [], ["party", "birthday"]},
    {"🎁", "gift", "Celebration", [], ["present", "reward", "bonus"]},
    {"🏆", "trophy", "Celebration", ["win"], ["winner", "award", "champion", "first"]},
    {"🥇", "first_place_medal", "Celebration", ["gold_medal"], ["1st", "win", "top"]},
    {"🥈", "second_place_medal", "Celebration", ["silver_medal"], ["2nd"]},
    {"🥉", "third_place_medal", "Celebration", ["bronze_medal"], ["3rd"]},
    {"🏅", "sports_medal", "Celebration", ["medal"], ["award", "achievement"]},
    {"👑", "crown", "Celebration", [], ["king", "queen", "leader", "best"]},
    {"🎆", "fireworks", "Celebration", [], ["celebrate", "launch"]},
    {"🎇", "sparkler", "Celebration", [], ["celebrate", "spark"]},
    {"🥂", "clinking_glasses", "Celebration", ["cheers"], ["toast", "celebrate"]},
    {"🍾", "champagne", "Celebration", [], ["celebrate", "launch", "pop"]},
    {"💃", "dancer", "Celebration", [], ["party", "dance", "fun"]},
    {"🕺", "man_dancing", "Celebration", [], ["party", "dance", "fun"]},
    {"🎵", "musical_note", "Celebration", [], ["music", "sound"]},
    {"🎶", "notes", "Celebration", [], ["music", "song"]},
    {"🎸", "guitar", "Celebration", [], ["rock", "music"]},
    {"🥁", "drum", "Celebration", [], ["drumroll", "music"]}
  ]

  @catalog Enum.map(@raw_catalog, fn {emoji, shortcode, category, aliases, keywords} ->
             %{
               emoji: emoji,
               shortcode: shortcode,
               category: category,
               aliases: aliases,
               keywords: keywords,
               quick?: MapSet.member?(@quick_shortcodes, shortcode)
             }
           end)

  @shortcode_index Enum.reduce(@catalog, %{}, fn entry, acc ->
                     acc = Map.put(acc, entry.shortcode, entry.emoji)

                     Enum.reduce(entry.aliases, acc, fn alias_name, inner ->
                       Map.put_new(inner, alias_name, entry.emoji)
                     end)
                   end)

  @emoji_to_shortcode Map.new(@catalog, fn entry -> {entry.emoji, entry.shortcode} end)

  @doc "Ordered emoji picker categories."
  def categories, do: @categories

  @doc "Full curated standard Unicode emoji catalog."
  def catalog, do: @catalog

  @doc "Quick-access Slack reaction emojis."
  def quick_emojis, do: Enum.filter(@catalog, & &1.quick?)

  @doc "Returns entries for a named category (including `Quick`)."
  def by_category("Quick"), do: quick_emojis()
  def by_category(category), do: Enum.filter(@catalog, &(&1.category == category))

  @doc "Maximum allowed byte size for custom emoji uploads (512 KB)."
  def max_bytes, do: @max_bytes

  @doc "Allowed raster MIME types for custom emoji uploads."
  def allowed_content_types, do: @allowed_content_types

  @doc "Normalizes a shortcode string (trims, strips `:` wrappers, lowercases)."
  def normalize_shortcode(raw) when is_binary(raw) do
    raw
    |> String.trim()
    |> String.trim_leading(":")
    |> String.trim_trailing(":")
    |> String.downcase()
  end

  def normalize_shortcode(_), do: ""

  @doc "Returns true when `shortcode` matches `^[a-z0-9][a-z0-9_-]{0,31}$`."
  def valid_shortcode?(shortcode) when is_binary(shortcode) do
    Regex.match?(@shortcode_regex, shortcode)
  end

  def valid_shortcode?(_), do: false

  @doc "Returns true when `value` is a `:shortcode:` custom emoji token."
  def custom_token?(value) when is_binary(value) do
    Regex.match?(@custom_token_regex, value)
  end

  def custom_token?(_), do: false

  @doc "Extracts the bare shortcode from a `:shortcode:` custom token, or `nil`."
  def parse_custom_token(value) when is_binary(value) do
    case Regex.run(@custom_token_regex, value) do
      [_, shortcode] -> shortcode
      _ -> nil
    end
  end

  def parse_custom_token(_), do: nil

  @doc """
  Validates a reaction token for Sync.Events and local reactions without requiring a DB lookup.
  Accepts any safe standard Unicode emoji (<= 32 bytes, non-empty, no control/HTML/whitespace/slash chars)
  OR a valid `:shortcode:` custom token.
  """
  def valid_reaction_token?(value) when is_binary(value) do
    cond do
      value == "" or byte_size(value) > 40 or not String.valid?(value) ->
        false

      custom_token?(value) ->
        true

      true ->
        valid_unicode_emoji?(value)
    end
  end

  def valid_reaction_token?(_), do: false

  @doc """
  Validates a reaction value against standard Unicode emojis OR workspace custom emojis.
  Accepts a workspace_id integer, a map `%{shortcode => %CustomEmoji{}}`, a list of `%CustomEmoji{}`,
  or `nil` (token-format only).
  """
  def valid_reaction_emoji?(value, workspace_or_custom \\ nil)

  def valid_reaction_emoji?(value, workspace_or_custom) when is_binary(value) do
    case parse_custom_token(value) do
      nil ->
        valid_unicode_emoji?(value)

      shortcode ->
        case workspace_or_custom do
          nil ->
            true

          %Workspace{id: workspace_id} ->
            not is_nil(get_custom_emoji_by_shortcode(workspace_id, shortcode))

          workspace_id when is_integer(workspace_id) ->
            not is_nil(get_custom_emoji_by_shortcode(workspace_id, shortcode))

          custom_map when is_map(custom_map) ->
            Map.has_key?(custom_map, shortcode)

          custom_list when is_list(custom_list) ->
            Enum.any?(custom_list, &(&1.shortcode == shortcode))

          _ ->
            false
        end
    end
  end

  def valid_reaction_emoji?(_, _), do: false

  @doc "Returns true when `value` is a bounded, safe Unicode emoji string."
  def valid_unicode_emoji?(value) when is_binary(value) do
    cond do
      value == "" or byte_size(value) > 32 or not String.valid?(value) ->
        false

      Regex.match?(~r/[\x00-\x20\x7F<>\"'&\/\\]/u, value) ->
        false

      Map.has_key?(@emoji_to_shortcode, value) ->
        true

      true ->
        codepoints = String.to_charlist(value)
        has_emoji_cp? = Enum.any?(codepoints, &emoji_codepoint?/1)
        all_allowed_cp? = Enum.all?(codepoints, &allowed_emoji_sequence_codepoint?/1)
        has_emoji_cp? and all_allowed_cp?
    end
  end

  def valid_unicode_emoji?(_), do: false

  defp emoji_codepoint?(cp) do
    cp in 0x1F000..0x1FAFF or
      cp in 0x2600..0x27BF or
      cp in 0x2300..0x23FF or
      cp in 0x2B00..0x2BFF or
      cp in [
        0x00A9,
        0x00AE,
        0x203C,
        0x2049,
        0x2122,
        0x2139,
        0x2194,
        0x2195,
        0x2196,
        0x2197,
        0x2198,
        0x2199,
        0x21A9,
        0x21AA,
        0x25AA,
        0x25AB,
        0x25B6,
        0x25C0,
        0x25FB,
        0x25FC,
        0x25FD,
        0x25FE,
        0x3030,
        0x303D,
        0x3297,
        0x3299,
        0x20E3
      ]
  end

  defp allowed_emoji_sequence_codepoint?(cp) do
    emoji_codepoint?(cp) or
      cp in [0x200D, 0xFE0E, 0xFE0F, 0x20E3] or
      cp in 0x1F3FB..0x1F3FF or
      cp in 0xE0020..0xE007F or
      cp in ?0..?9 or
      cp in [?#, ?*]
  end

  @doc """
  Looks up a shortcode (with or without surrounding `:`) against workspace custom emojis
  first, then the standard curated catalog.
  Returns `{:custom, %CustomEmoji{}}`, `{:unicode, emoji}`, or `:error`.
  """
  def lookup_shortcode(shortcode, custom_emojis \\ %{})

  def lookup_shortcode(shortcode, custom_emojis) when is_binary(shortcode) do
    normalized = normalize_shortcode(shortcode)

    if normalized == "" do
      :error
    else
      case find_custom_emoji(normalized, custom_emojis) do
        %CustomEmoji{} = custom ->
          {:custom, custom}

        nil ->
          case Map.fetch(@shortcode_index, normalized) do
            {:ok, emoji} -> {:unicode, emoji}
            :error -> :error
          end
      end
    end
  end

  def lookup_shortcode(_, _), do: :error

  @doc "Returns the primary `:shortcode:` label for a reaction token or Unicode emoji."
  def reaction_label(token) when is_binary(token) do
    case parse_custom_token(token) do
      nil ->
        case Map.fetch(@emoji_to_shortcode, token) do
          {:ok, sc} -> ":#{sc}:"
          :error -> token
        end

      shortcode ->
        ":#{shortcode}:"
    end
  end

  def reaction_label(_), do: ""

  @doc """
  Searches both custom workspace emojis and the standard catalog by shortcode, aliases,
  keywords, or category.
  """
  def search(query, custom_emojis \\ []) when is_binary(query) do
    q = query |> String.trim() |> String.trim_leading(":") |> String.downcase()
    custom_list = normalize_custom_list(custom_emojis)

    custom_matches =
      custom_list
      |> Enum.filter(fn ce ->
        q == "" or String.contains?(String.downcase(ce.shortcode), q)
      end)
      |> Enum.map(fn ce ->
        %{
          kind: :custom,
          shortcode: ce.shortcode,
          emoji: ":#{ce.shortcode}:",
          custom: ce,
          category: "Custom",
          score: match_score(ce.shortcode, [], [], q, true)
        }
      end)

    standard_matches =
      @catalog
      |> Enum.filter(fn entry ->
        if q == "" do
          true
        else
          haystack =
            Enum.join([entry.shortcode, entry.category | entry.aliases ++ entry.keywords], " ")
            |> String.downcase()

          String.contains?(haystack, q)
        end
      end)
      |> Enum.map(fn entry ->
        %{
          kind: :standard,
          shortcode: entry.shortcode,
          emoji: entry.emoji,
          custom: nil,
          category: entry.category,
          score: match_score(entry.shortcode, entry.aliases, entry.keywords, q, false)
        }
      end)

    (custom_matches ++ standard_matches)
    |> Enum.sort_by(fn item -> {item.score, item.shortcode} end)
  end

  defp match_score(_sc, _aliases, _kw, "", true), do: 0
  defp match_score(_sc, _aliases, _kw, "", false), do: 1

  defp match_score(sc, aliases, _kw, q, custom?) do
    sc_down = String.downcase(sc)
    boost = if custom?, do: 0, else: 1

    cond do
      sc_down == q -> 0 + boost
      Enum.any?(aliases, &(String.downcase(&1) == q)) -> 2 + boost
      String.starts_with?(sc_down, q) -> 4 + boost
      Enum.any?(aliases, &String.starts_with?(String.downcase(&1), q)) -> 6 + boost
      String.contains?(sc_down, q) -> 8 + boost
      true -> 10 + boost
    end
  end

  # --- Custom Workspace Emojis (CRUD + Safe Raster Storage) ---

  @doc "Root directory for custom emoji raster files under the app state dir."
  def custom_emojis_dir(opts \\ []) do
    state_dir = Keyword.get(opts, :state_dir) || SpecFiles.state_dir()
    Path.join(state_dir, "custom_emojis")
  end

  @doc "Lists custom emojis for a workspace ordered by shortcode."
  def list_custom_emojis(nil), do: []

  def list_custom_emojis(%Workspace{id: workspace_id}), do: list_custom_emojis(workspace_id)

  def list_custom_emojis(workspace_id) when is_integer(workspace_id) do
    CustomEmoji
    |> where([e], e.workspace_id == ^workspace_id)
    |> order_by([e], asc: e.shortcode, asc: e.id)
    |> Repo.all()
  end

  @doc "Returns a `%{shortcode => %CustomEmoji{}}` map."
  def custom_emojis_map(nil), do: %{}
  def custom_emojis_map(map) when is_map(map) and not is_struct(map), do: map

  def custom_emojis_map(list) when is_list(list) do
    Map.new(list, &{&1.shortcode, &1})
  end

  def custom_emojis_map(%Workspace{id: id}), do: id |> list_custom_emojis() |> custom_emojis_map()

  def custom_emojis_map(id) when is_integer(id),
    do: id |> list_custom_emojis() |> custom_emojis_map()

  @doc "Serializes workspace custom emojis into a compact list for JS hooks."
  def serialize_custom_emojis(list) when is_list(list) do
    Enum.map(list, fn %CustomEmoji{} = ce ->
      %{
        id: ce.id,
        shortcode: ce.shortcode,
        url: "/custom-emojis/#{ce.id}"
      }
    end)
  end

  def serialize_custom_emojis(_), do: []

  def get_custom_emoji(id) when is_integer(id), do: Repo.get(CustomEmoji, id)

  def get_custom_emoji(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {int_id, ""} -> Repo.get(CustomEmoji, int_id)
      _ -> nil
    end
  end

  def get_custom_emoji(_), do: nil

  def get_custom_emoji_by_shortcode(workspace_id, shortcode)
      when is_integer(workspace_id) and is_binary(shortcode) do
    normalized = normalize_shortcode(shortcode)

    if valid_shortcode?(normalized) do
      Repo.get_by(CustomEmoji, workspace_id: workspace_id, shortcode: normalized)
    else
      nil
    end
  end

  def get_custom_emoji_by_shortcode(_, _), do: nil

  @doc """
  Creates a custom raster emoji for a workspace.
  Verifies shortcode format, file size (`<= 512 KB`), raster magic bytes
  (PNG/JPEG/GIF/WebP only — strictly rejects SVG and non-images), stores bytes
  under the state directory, persists metadata, and broadcasts a workspace update.
  """
  def create_custom_emoji(workspace_or_id, attrs, opts \\ [])

  def create_custom_emoji(%Workspace{id: workspace_id}, attrs, opts) do
    create_custom_emoji(workspace_id, attrs, opts)
  end

  def create_custom_emoji(workspace_id, attrs, opts)
      when is_integer(workspace_id) and is_map(attrs) do
    shortcode = normalize_shortcode(fetch_attr(attrs, :shortcode) || "")
    raw_filename = fetch_attr(attrs, :filename) || "emoji"
    declared_type = normalize_mime(fetch_attr(attrs, :content_type))
    created_by = fetch_attr(attrs, :created_by)

    with :ok <- validate_shortcode_ok(shortcode),
         {:ok, bytes} <- extract_bytes(attrs),
         :ok <- validate_size(byte_size(bytes)),
         {:ok, detected_type, ext} <- detect_raster_format(bytes),
         :ok <- validate_declared_content_type(declared_type, detected_type),
         clean_filename <- sanitize_filename(raw_filename, shortcode, ext),
         {:ok, rel_path, full_path} <- write_emoji_file(workspace_id, shortcode, ext, bytes, opts) do
      changeset =
        CustomEmoji.changeset(%CustomEmoji{}, %{
          workspace_id: workspace_id,
          shortcode: shortcode,
          filename: clean_filename,
          content_type: detected_type,
          byte_size: byte_size(bytes),
          storage_path: rel_path,
          created_by: created_by
        })

      case Repo.insert(changeset) do
        {:ok, emoji} ->
          Workspaces.broadcast(workspace_id, {:custom_emojis_updated, workspace_id})
          {:ok, emoji}

        {:error, changeset} ->
          File.rm(full_path)
          {:error, changeset}
      end
    end
  end

  @doc "Deletes a workspace custom emoji, removes its file on disk, and broadcasts an update."
  def delete_custom_emoji(workspace_or_id, emoji_id, opts \\ [])

  def delete_custom_emoji(%Workspace{id: workspace_id}, emoji_id, opts) do
    delete_custom_emoji(workspace_id, emoji_id, opts)
  end

  def delete_custom_emoji(workspace_id, emoji_id, opts) when is_integer(workspace_id) do
    with %CustomEmoji{workspace_id: ^workspace_id} = emoji <- get_custom_emoji(emoji_id),
         {:ok, deleted} <- Repo.delete(emoji) do
      case resolve_storage_path(deleted.storage_path, opts) do
        {:ok, full_path} -> File.rm(full_path)
        _ -> :ok
      end

      Workspaces.broadcast(workspace_id, {:custom_emojis_updated, workspace_id})
      {:ok, deleted}
    else
      nil -> {:error, :not_found}
      %CustomEmoji{} -> {:error, :forbidden}
      error -> error
    end
  end

  @doc "Safely reads the raster bytes for a persisted custom emoji."
  def read_custom_emoji_bytes(custom_emoji, opts \\ [])

  def read_custom_emoji_bytes(%CustomEmoji{storage_path: rel_path, content_type: ct}, opts)
      when ct in @allowed_content_types do
    with {:ok, full_path} <- resolve_storage_path(rel_path, opts),
         {:ok, bytes} <- File.read(full_path),
         {:ok, ^ct, _ext} <- detect_raster_format(bytes) do
      {:ok, bytes}
    else
      {:error, :enoent} -> {:error, :file_missing}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :corrupt_image}
    end
  end

  def read_custom_emoji_bytes(_, _), do: {:error, :unsupported_image_format}

  @doc "Detects raster image format strictly from magic bytes (PNG, JPEG, GIF, WebP only)."
  def detect_raster_format(<<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>),
    do: {:ok, "image/png", ".png"}

  def detect_raster_format(<<0xFF, 0xD8, 0xFF, _::binary>>),
    do: {:ok, "image/jpeg", ".jpg"}

  def detect_raster_format(<<"GIF87a", _::binary>>),
    do: {:ok, "image/gif", ".gif"}

  def detect_raster_format(<<"GIF89a", _::binary>>),
    do: {:ok, "image/gif", ".gif"}

  def detect_raster_format(<<"RIFF", _size::32, "WEBP", _::binary>>),
    do: {:ok, "image/webp", ".webp"}

  def detect_raster_format(_), do: {:error, :unsupported_image_format}

  # --- Private helpers ---

  defp find_custom_emoji(shortcode, custom_emojis)
       when is_map(custom_emojis) and not is_struct(custom_emojis) do
    Map.get(custom_emojis, shortcode)
  end

  defp find_custom_emoji(shortcode, custom_emojis) when is_list(custom_emojis) do
    Enum.find(custom_emojis, &(&1.shortcode == shortcode))
  end

  defp find_custom_emoji(shortcode, %Workspace{id: id}),
    do: get_custom_emoji_by_shortcode(id, shortcode)

  defp find_custom_emoji(shortcode, id) when is_integer(id),
    do: get_custom_emoji_by_shortcode(id, shortcode)

  defp find_custom_emoji(_, _), do: nil

  defp normalize_custom_list(list) when is_list(list), do: list
  defp normalize_custom_list(map) when is_map(map) and not is_struct(map), do: Map.values(map)
  defp normalize_custom_list(%Workspace{id: id}), do: list_custom_emojis(id)
  defp normalize_custom_list(id) when is_integer(id), do: list_custom_emojis(id)
  defp normalize_custom_list(_), do: []

  defp fetch_attr(attrs, key) do
    Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))
  end

  defp validate_shortcode_ok(shortcode) do
    if valid_shortcode?(shortcode), do: :ok, else: {:error, :invalid_shortcode}
  end

  defp extract_bytes(attrs) do
    cond do
      is_binary(fetch_attr(attrs, :bytes)) ->
        {:ok, fetch_attr(attrs, :bytes)}

      is_binary(fetch_attr(attrs, :path)) ->
        case File.read(fetch_attr(attrs, :path)) do
          {:ok, bytes} -> {:ok, bytes}
          {:error, _} -> {:error, :file_unreadable}
        end

      true ->
        {:error, :empty_file}
    end
  end

  defp validate_size(0), do: {:error, :empty_file}
  defp validate_size(size) when size > 0 and size <= @max_bytes, do: :ok
  defp validate_size(_), do: {:error, :file_too_large}

  defp normalize_mime(nil), do: nil

  defp normalize_mime(ct) when is_binary(ct) do
    case ct |> String.trim() |> String.downcase() |> String.split(";", parts: 2) |> hd() do
      "" -> nil
      "image/jpg" -> "image/jpeg"
      other -> other
    end
  end

  defp normalize_mime(_), do: nil

  defp validate_declared_content_type(nil, _detected), do: :ok

  defp validate_declared_content_type(declared, detected) do
    cond do
      declared not in @allowed_content_types ->
        {:error, :unsupported_image_format}

      declared != detected ->
        {:error, :content_type_mismatch}

      true ->
        :ok
    end
  end

  defp sanitize_filename(raw, shortcode, ext) do
    base =
      raw
      |> to_string()
      |> Path.basename()
      |> String.replace(~r/[\r\n\0\/\\]/, "_")
      |> String.trim()
      |> String.slice(0, 120)

    if base == "" or String.starts_with?(base, ".") or String.contains?(base, "..") do
      shortcode <> ext
    else
      base
    end
  end

  defp write_emoji_file(workspace_id, shortcode, ext, bytes, opts) do
    root = custom_emojis_dir(opts)
    ws_dir = Path.join(root, Integer.to_string(workspace_id))
    nonce = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
    rel_path = Path.join(Integer.to_string(workspace_id), "#{shortcode}-#{nonce}#{ext}")
    full_path = Path.join(root, rel_path)

    File.mkdir_p!(ws_dir)
    RuntimeConfig.atomic_write_private!(full_path, bytes)
    {:ok, rel_path, full_path}
  rescue
    _ -> {:error, :write_failed}
  end

  defp resolve_storage_path(rel_path, opts) when is_binary(rel_path) do
    if String.starts_with?(rel_path, "/") or String.contains?(rel_path, "..") or
         String.contains?(rel_path, <<0>>) do
      {:error, :invalid_path}
    else
      root = Path.expand(custom_emojis_dir(opts))
      expanded = Path.expand(Path.join(root, rel_path))

      if String.starts_with?(expanded, root <> "/") do
        {:ok, expanded}
      else
        {:error, :invalid_path}
      end
    end
  end

  defp resolve_storage_path(_, _), do: {:error, :invalid_path}
end
