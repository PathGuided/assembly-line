// Compact curated Slack-style standard Unicode emoji catalog for client-side
// picker filtering and `:` colon composer autocomplete.
// Kept in sync with `FactoryHarnessUi.Emojis`.

export const EMOJI_CATEGORIES = [
  {id: "Quick", icon: "⚡", label: "Quick reactions"},
  {id: "Smileys", icon: "😀", label: "Smileys"},
  {id: "Gestures", icon: "👍", label: "Gestures"},
  {id: "Dev & Work", icon: "🚀", label: "Dev & Work"},
  {id: "Objects", icon: "☕", label: "Objects"},
  {id: "Symbols", icon: "✅", label: "Symbols"},
  {id: "Celebration", icon: "🎉", label: "Celebration"},
  {id: "Custom", icon: "✨", label: "Custom workspace emojis"},
]

const QUICK_SET = new Set([
  "+1", "heart", "tada", "raised_hands", "eyes", "rocket", "fire",
  "white_check_mark", "100", "sparkles", "pray", "clap", "joy",
  "thinking_face", "bug", "ship", "zap", "bulb",
])

// Compact tuples: [emoji, shortcode, category, aliases, keywords]
const RAW_EMOJIS = [
  // Smileys
  ["😀", "grinning", "Smileys", [], ["smile", "happy", "face"]],
  ["😃", "smiley", "Smileys", [], ["smile", "happy", "joy"]],
  ["😄", "smile", "Smileys", [], ["happy", "joy", "laugh"]],
  ["😁", "grin", "Smileys", [], ["happy", "teeth"]],
  ["😆", "laughing", "Smileys", ["satisfied"], ["happy", "haha", "lol"]],
  ["😅", "sweat_smile", "Smileys", [], ["phew", "relief", "hot"]],
  ["🤣", "rofl", "Smileys", [], ["lol", "laugh", "floor"]],
  ["😂", "joy", "Smileys", [], ["tears", "lol", "haha", "laugh"]],
  ["🙂", "slightly_smiling_face", "Smileys", [], ["smile", "ok", "fine"]],
  ["🙃", "upside_down_face", "Smileys", [], ["sarcasm", "silly"]],
  ["😉", "wink", "Smileys", [], ["flirt", "hint"]],
  ["😊", "blush", "Smileys", [], ["smile", "happy", "warm"]],
  ["😇", "innocent", "Smileys", [], ["angel", "halo"]],
  ["🥰", "smiling_face_with_3_hearts", "Smileys", ["hearts_face"], ["love", "adore"]],
  ["😍", "heart_eyes", "Smileys", [], ["love", "crush", "awesome"]],
  ["🤩", "star_struck", "Smileys", [], ["wow", "excited", "amazing"]],
  ["😘", "kissing_heart", "Smileys", [], ["love", "kiss"]],
  ["😋", "yum", "Smileys", [], ["delicious", "food", "tasty"]],
  ["😜", "stuck_out_tongue_winking_eye", "Smileys", ["wink_tongue"], ["playful", "prank"]],
  ["🤪", "zany_face", "Smileys", [], ["goofy", "wild", "crazy"]],
  ["🤨", "raised_eyebrow", "Smileys", [], ["skeptical", "hmm", "doubt"]],
  ["🧐", "monocle_face", "Smileys", [], ["inspect", "review", "curious"]],
  ["🤓", "nerd_face", "Smileys", [], ["geek", "smart", "code"]],
  ["😎", "sunglasses", "Smileys", [], ["cool", "chill", "slick"]],
  ["🥳", "partying_face", "Smileys", [], ["party", "celebrate", "woohoo"]],
  ["😏", "smirk", "Smileys", [], ["smug", "clever"]],
  ["😒", "unamused", "Smileys", [], ["meh", "annoyed"]],
  ["😞", "disappointed", "Smileys", [], ["sad", "bummer"]],
  ["😔", "pensive", "Smileys", [], ["sad", "thoughtful"]],
  ["😕", "confused", "Smileys", [], ["huh", "unsure"]],
  ["🥺", "pleading_face", "Smileys", [], ["please", "puppy"]],
  ["😢", "cry", "Smileys", [], ["sad", "tear"]],
  ["😭", "sob", "Smileys", [], ["crying", "sad", "loud"]],
  ["😤", "triumph", "Smileys", [], ["steam", "determined", "frustrated"]],
  ["😠", "angry", "Smileys", [], ["mad", "annoyed"]],
  ["🤯", "exploding_head", "Smileys", ["mind_blown"], ["wow", "shocked", "amazed"]],
  ["😳", "flushed", "Smileys", [], ["embarrassed", "shy"]],
  ["😱", "scream", "Smileys", [], ["omg", "shock", "horror"]],
  ["😰", "cold_sweat", "Smileys", [], ["nervous", "anxious"]],
  ["🤔", "thinking_face", "Smileys", ["thinking", "hmm"], ["think", "wonder", "question"]],
  ["🫣", "peeking_eye", "Smileys", [], ["nervous", "peek", "shy"]],
  ["🤭", "hand_over_mouth", "Smileys", [], ["oops", "giggle"]],
  ["🤫", "shushing_face", "Smileys", [], ["quiet", "secret"]],
  ["🫡", "saluting_face", "Smileys", ["salute"], ["respect", "aye", "roger", "on_it"]],
  ["🫠", "melting_face", "Smileys", ["melting"], ["oops", "hot", "awkward"]],
  ["😬", "grimacing", "Smileys", [], ["awkward", "yikes", "oops"]],
  ["🙄", "roll_eyes", "Smileys", [], ["ugh", "whatever"]],
  ["😴", "sleeping", "Smileys", [], ["tired", "zzz", "nap"]],
  ["🤒", "face_with_thermometer", "Smileys", ["sick"], ["ill", "fever"]],
  ["🤕", "face_with_head_bandage", "Smileys", ["hurt"], ["ouch", "injured"]],
  ["🥵", "hot_face", "Smileys", [], ["sweat", "spicy"]],
  ["🥶", "cold_face", "Smileys", [], ["freezing", "chilly"]],
  ["😵", "dizzy_face", "Smileys", [], ["whoa", "confused"]],
  ["🤠", "cowboy_hat_face", "Smileys", ["cowboy"], ["yeehaw", "howdy"]],
  ["👻", "ghost", "Smileys", [], ["spooky", "boo"]],
  ["💀", "skull", "Smileys", [], ["dead", "lol", "rip"]],
  ["🤖", "robot", "Smileys", ["robot_face"], ["ai", "bot", "agent", "automation"]],
  ["👾", "space_invader", "Smileys", [], ["game", "alien", "retro"]],

  // Gestures
  ["👍", "+1", "Gestures", ["thumbsup", "yes", "approve"], ["ok", "lgtm", "agree", "good"]],
  ["👎", "-1", "Gestures", ["thumbsdown", "no"], ["disagree", "bad", "reject"]],
  ["👌", "ok_hand", "Gestures", [], ["perfect", "good", "nice"]],
  ["✌️", "v", "Gestures", ["peace"], ["victory", "two"]],
  ["🤞", "crossed_fingers", "Gestures", [], ["luck", "hope"]],
  ["🤟", "love_you_gesture", "Gestures", [], ["rock", "love"]],
  ["🤘", "metal", "Gestures", [], ["rock", "awesome"]],
  ["🤙", "call_me_hand", "Gestures", ["shaka"], ["call", "chill"]],
  ["👈", "point_left", "Gestures", [], ["left", "direction"]],
  ["👉", "point_right", "Gestures", [], ["right", "direction", "next"]],
  ["👆", "point_up_2", "Gestures", [], ["up", "above", "this"]],
  ["👇", "point_down", "Gestures", [], ["down", "below"]],
  ["☝️", "point_up", "Gestures", [], ["one", "note", "idea"]],
  ["👋", "wave", "Gestures", [], ["hello", "hi", "bye", "welcome"]],
  ["✋", "raised_hand", "Gestures", ["hand"], ["stop", "highfive", "wait"]],
  ["👏", "clap", "Gestures", [], ["bravo", "applause", "congrats", "nice"]],
  ["🙌", "raised_hands", "Gestures", ["hooray"], ["celebrate", "yay", "woohoo", "praise"]],
  ["🫶", "heart_hands", "Gestures", [], ["love", "appreciate", "thanks"]],
  ["🤝", "handshake", "Gestures", [], ["deal", "agreed", "partner"]],
  ["🙏", "pray", "Gestures", ["thank_you", "please"], ["thanks", "grateful", "hope"]],
  ["💪", "muscle", "Gestures", [], ["strong", "flex", "power"]],
  ["✍️", "writing_hand", "Gestures", [], ["write", "note", "edit"]],
  ["🤦", "facepalm", "Gestures", [], ["doh", "oops", "smh"]],
  ["🤷", "shrug", "Gestures", [], ["idk", "dunno", "whatever"]],
  ["🙋", "raising_hand", "Gestures", [], ["me", "volunteer", "question"]],
  ["🧑‍💻", "technologist", "Gestures", ["developer", "coder"], ["dev", "engineer", "code"]],

  // Dev & Work
  ["🚀", "rocket", "Dev & Work", ["launch"], ["ship", "deploy", "fast", "release"]],
  ["🐛", "bug", "Dev & Work", [], ["issue", "defect", "fix", "debug"]],
  ["🚢", "ship", "Dev & Work", ["shipit"], ["deploy", "release", "merge", "launch"]],
  ["⚡", "zap", "Dev & Work", ["lightning"], ["fast", "power", "energy", "perf"]],
  ["💡", "bulb", "Dev & Work", ["idea"], ["tip", "insight", "light", "bright"]],
  ["🔧", "wrench", "Dev & Work", [], ["fix", "tool", "config", "repair"]],
  ["🔨", "hammer", "Dev & Work", [], ["build", "tool", "fix"]],
  ["🛠️", "hammer_and_wrench", "Dev & Work", ["tools"], ["build", "maintenance", "dev"]],
  ["⚙️", "gear", "Dev & Work", ["settings"], ["config", "engine", "system"]],
  ["🧪", "test_tube", "Dev & Work", [], ["test", "experiment", "qa", "lab"]],
  ["🔬", "microscope", "Dev & Work", [], ["inspect", "investigate", "research"]],
  ["🔭", "telescope", "Dev & Work", [], ["explore", "vision", "horizon"]],
  ["💻", "computer", "Dev & Work", ["laptop"], ["code", "dev", "work"]],
  ["🖥️", "desktop_computer", "Dev & Work", [], ["screen", "monitor", "workstation"]],
  ["⌨️", "keyboard", "Dev & Work", [], ["type", "code", "input"]],
  ["📱", "iphone", "Dev & Work", ["mobile"], ["phone", "responsive", "app"]],
  ["📡", "satellite", "Dev & Work", [], ["signal", "broadcast", "sync"]],
  ["🔌", "electric_plug", "Dev & Work", ["plug"], ["plugin", "connect", "api"]],
  ["🔋", "battery", "Dev & Work", [], ["power", "charge", "energy"]],
  ["💾", "floppy_disk", "Dev & Work", ["save"], ["store", "disk", "backup"]],
  ["📁", "file_folder", "Dev & Work", ["folder"], ["directory", "files"]],
  ["📂", "open_file_folder", "Dev & Work", [], ["directory", "open", "files"]],
  ["📄", "page_facing_up", "Dev & Work", ["doc"], ["document", "file", "spec"]],
  ["📝", "memo", "Dev & Work", ["notes"], ["write", "spec", "doc", "edit"]],
  ["📋", "clipboard", "Dev & Work", [], ["checklist", "plan", "paste"]],
  ["📌", "pushpin", "Dev & Work", ["pin"], ["pinned", "important", "bookmark"]],
  ["📍", "round_pushpin", "Dev & Work", [], ["location", "pin", "marker"]],
  ["📎", "paperclip", "Dev & Work", [], ["attach", "attachment", "file"]],
  ["🔗", "link", "Dev & Work", [], ["url", "chain", "connect", "reference"]],
  ["🔍", "mag", "Dev & Work", ["search"], ["find", "inspect", "zoom", "audit"]],
  ["🔎", "mag_right", "Dev & Work", [], ["search", "find", "inspect"]],
  ["🔒", "lock", "Dev & Work", [], ["secure", "private", "auth", "encrypted"]],
  ["🔓", "unlock", "Dev & Work", [], ["open", "unblocked", "access"]],
  ["🔑", "key", "Dev & Work", [], ["secret", "token", "auth", "password"]],
  ["🛡️", "shield", "Dev & Work", [], ["security", "protect", "guard", "safe"]],
  ["🧱", "bricks", "Dev & Work", [], ["build", "foundation", "infra"]],
  ["📦", "package", "Dev & Work", [], ["release", "bundle", "dep", "box"]],
  ["📤", "outbox_tray", "Dev & Work", [], ["send", "export", "upload"]],
  ["📥", "inbox_tray", "Dev & Work", [], ["receive", "import", "download"]],
  ["📊", "bar_chart", "Dev & Work", [], ["metrics", "stats", "analytics"]],
  ["📈", "chart_with_upwards_trend", "Dev & Work", ["stonks"], ["growth", "up", "metrics"]],
  ["📉", "chart_with_downwards_trend", "Dev & Work", [], ["down", "drop", "latency"]],
  ["🗓️", "calendar", "Dev & Work", ["spiral_calendar"], ["date", "schedule", "milestone"]],
  ["⏰", "alarm_clock", "Dev & Work", [], ["time", "deadline", "reminder"]],
  ["⏳", "hourglass_flowing_sand", "Dev & Work", ["hourglass"], ["waiting", "loading", "time"]],
  ["🧭", "compass", "Dev & Work", [], ["navigate", "explore", "direction", "guide"]],
  ["🏷️", "label", "Dev & Work", ["tag"], ["category", "release", "version"]],
  ["🔖", "bookmark", "Dev & Work", [], ["save", "reference", "mark"]],
  ["🧹", "broom", "Dev & Work", [], ["cleanup", "refactor", "tidy", "sweep"]],
  ["🧯", "fire_extinguisher", "Dev & Work", [], ["hotfix", "incident", "outage"]],

  // Objects
  ["☕", "coffee", "Objects", [], ["cafe", "morning", "caffeine", "break"]],
  ["🍵", "tea", "Objects", [], ["matcha", "drink", "calm"]],
  ["🍺", "beer", "Objects", [], ["cheers", "drink", "friday"]],
  ["🍕", "pizza", "Objects", [], ["food", "lunch", "party"]],
  ["🌮", "taco", "Objects", [], ["food", "tuesday"]],
  ["🍔", "hamburger", "Objects", ["burger"], ["food", "lunch"]],
  ["🍩", "doughnut", "Objects", ["donut"], ["sweet", "snack"]],
  ["🍪", "cookie", "Objects", [], ["snack", "browser", "sweet"]],
  ["🎂", "birthday", "Objects", ["cake"], ["celebrate", "party"]],
  ["🌱", "seedling", "Objects", [], ["grow", "new", "fresh", "green"]],
  ["🌲", "evergreen_tree", "Objects", ["pine"], ["tree", "forest", "nature"]],
  ["🌻", "sunflower", "Objects", [], ["flower", "bright", "happy"]],
  ["🌍", "earth_americas", "Objects", ["globe"], ["world", "global", "web"]],
  ["🌙", "crescent_moon", "Objects", ["moon"], ["night", "dark", "sleep"]],
  ["☀️", "sunny", "Objects", ["sun"], ["bright", "day", "light", "warm"]],
  ["⛅", "partly_sunny", "Objects", [], ["weather", "cloud"]],
  ["🌧️", "rain_cloud", "Objects", [], ["weather", "rain"]],
  ["❄️", "snowflake", "Objects", [], ["cold", "freeze", "winter"]],
  ["🌈", "rainbow", "Objects", [], ["color", "pride", "happy"]],
  ["🌊", "ocean", "Objects", ["water_wave"], ["wave", "sea", "flow"]],
  ["🔥", "fire", "Objects", ["lit", "flame"], ["hot", "awesome", "burn", "urgent"]],
  ["💧", "droplet", "Objects", [], ["water", "drop"]],
  ["💎", "gem", "Objects", ["diamond"], ["ruby", "precious", "quality"]],
  ["🧲", "magnet", "Objects", [], ["attract", "pull"]],
  ["🎧", "headphones", "Objects", [], ["music", "audio", "focus"]],
  ["🎤", "microphone", "Objects", ["mic"], ["voice", "speak", "audio"]],
  ["📣", "mega", "Objects", ["megaphone"], ["announce", "broadcast", "alert"]],
  ["🔔", "bell", "Objects", [], ["notify", "alert", "ping"]],
  ["🔕", "no_bell", "Objects", [], ["mute", "silent", "quiet"]],
  ["📚", "books", "Objects", [], ["docs", "read", "study", "library"]],
  ["📖", "book", "Objects", ["open_book"], ["read", "guide", "docs"]],
  ["✏️", "pencil2", "Objects", ["pencil"], ["edit", "write", "draft"]],
  ["🎨", "art", "Objects", ["palette"], ["design", "color", "ui", "ux"]],
  ["🧩", "jigsaw", "Objects", ["puzzle_piece"], ["component", "module", "fit"]],
  ["🎯", "dart", "Objects", ["bullseye", "target"], ["goal", "accurate", "hit"]],
  ["🎲", "game_die", "Objects", ["dice"], ["random", "chance"]],

  // Symbols
  ["✅", "white_check_mark", "Symbols", ["check", "done"], ["pass", "green", "verified", "ok"]],
  ["❌", "x", "Symbols", ["cross", "fail"], ["error", "no", "wrong", "delete"]],
  ["☑️", "ballot_box_with_check", "Symbols", [], ["checked", "task", "done"]],
  ["✔️", "heavy_check_mark", "Symbols", ["checkmark"], ["done", "ok", "yes"]],
  ["✖️", "heavy_multiplication_x", "Symbols", [], ["cancel", "close"]],
  ["➕", "heavy_plus_sign", "Symbols", ["plus"], ["add", "more"]],
  ["➖", "heavy_minus_sign", "Symbols", ["minus"], ["remove", "less"]],
  ["❓", "question", "Symbols", [], ["ask", "help", "why"]],
  ["❗", "exclamation", "Symbols", ["heavy_exclamation_mark"], ["important", "alert"]],
  ["‼️", "bangbang", "Symbols", [], ["urgent", "important"]],
  ["⁉️", "interrobang", "Symbols", [], ["what", "surprise"]],
  ["⚠️", "warning", "Symbols", ["caution"], ["alert", "danger", "careful"]],
  ["🚨", "rotating_light", "Symbols", ["siren"], ["incident", "urgent", "alert", "p0"]],
  ["🛑", "stop_sign", "Symbols", ["octagonal_sign"], ["halt", "block", "blocker"]],
  ["⛔", "no_entry", "Symbols", [], ["blocked", "forbidden"]],
  ["🚫", "no_entry_sign", "Symbols", [], ["ban", "disable", "no"]],
  ["💯", "100", "Symbols", ["hundred"], ["perfect", "score", "agree", "full"]],
  ["♻️", "recycle", "Symbols", [], ["refactor", "reuse", "loop"]],
  ["🔄", "arrows_counterclockwise", "Symbols", ["refresh", "sync"], ["reload", "retry"]],
  ["🔁", "repeat", "Symbols", [], ["loop", "again"]],
  ["➡️", "arrow_right", "Symbols", [], ["next", "forward"]],
  ["⬅️", "arrow_left", "Symbols", [], ["back", "previous"]],
  ["⬆️", "arrow_up", "Symbols", [], ["upgrade", "bump", "up"]],
  ["⬇️", "arrow_down", "Symbols", [], ["downgrade", "down"]],
  ["🔴", "red_circle", "Symbols", [], ["error", "fail", "live", "stop"]],
  ["🟠", "large_orange_circle", "Symbols", ["orange_circle"], ["warn", "pending"]],
  ["🟡", "large_yellow_circle", "Symbols", ["yellow_circle"], ["caution", "waiting"]],
  ["🟢", "large_green_circle", "Symbols", ["green_circle"], ["ok", "online", "pass"]],
  ["🔵", "large_blue_circle", "Symbols", ["blue_circle"], ["info", "active"]],
  ["🟣", "large_purple_circle", "Symbols", ["purple_circle"], ["design", "review"]],
  ["⚫", "black_circle", "Symbols", [], ["dark", "dot"]],
  ["⚪", "white_circle", "Symbols", [], ["light", "empty"]],
  ["⭐", "star", "Symbols", [], ["favorite", "rating", "highlight"]],
  ["🌟", "star2", "Symbols", [], ["glow", "shine", "awesome"]],
  ["💫", "dizzy", "Symbols", [], ["spark", "magic"]],
  ["✨", "sparkles", "Symbols", ["sparkle"], ["clean", "polish", "new", "magic", "ai"]],
  ["💥", "boom", "Symbols", ["collision"], ["crash", "impact", "bang"]],
  ["💬", "speech_balloon", "Symbols", [], ["chat", "comment", "discuss"]],
  ["💭", "thought_balloon", "Symbols", [], ["idea", "thinking"]],
  ["👀", "eyes", "Symbols", [], ["look", "looking", "review", "watching", "seen"]],
  ["👁️", "eye", "Symbols", [], ["watch", "view", "observe"]],
  ["❤️", "heart", "Symbols", ["red_heart"], ["love", "like", "thanks"]],
  ["🧡", "orange_heart", "Symbols", [], ["love", "warm"]],
  ["💛", "yellow_heart", "Symbols", [], ["love", "gold"]],
  ["💚", "green_heart", "Symbols", [], ["love", "pine", "healthy"]],
  ["💙", "blue_heart", "Symbols", [], ["love", "trust"]],
  ["💜", "purple_heart", "Symbols", [], ["love"]],
  ["🖤", "black_heart", "Symbols", [], ["love", "dark"]],
  ["🤍", "white_heart", "Symbols", [], ["love", "clean"]],
  ["💔", "broken_heart", "Symbols", [], ["sad", "broke"]],
  ["💖", "sparkling_heart", "Symbols", [], ["love", "appreciate"]],
  ["🏁", "checkered_flag", "Symbols", [], ["finish", "complete", "done"]],
  ["🚩", "triangular_flag_on_post", "Symbols", ["red_flag"], ["flag", "risk", "warning"]],

  // Celebration
  ["🎉", "tada", "Celebration", ["party_popper", "party"], ["celebrate", "congrats", "ship", "yay"]],
  ["🎊", "confetti_ball", "Celebration", ["confetti"], ["celebrate", "party"]],
  ["🎈", "balloon", "Celebration", [], ["party", "birthday"]],
  ["🎁", "gift", "Celebration", [], ["present", "reward", "bonus"]],
  ["🏆", "trophy", "Celebration", ["win"], ["winner", "award", "champion", "first"]],
  ["🥇", "first_place_medal", "Celebration", ["gold_medal"], ["1st", "win", "top"]],
  ["🥈", "second_place_medal", "Celebration", ["silver_medal"], ["2nd"]],
  ["🥉", "third_place_medal", "Celebration", ["bronze_medal"], ["3rd"]],
  ["🏅", "sports_medal", "Celebration", ["medal"], ["award", "achievement"]],
  ["👑", "crown", "Celebration", [], ["king", "queen", "leader", "best"]],
  ["🎆", "fireworks", "Celebration", [], ["celebrate", "launch"]],
  ["🎇", "sparkler", "Celebration", [], ["celebrate", "spark"]],
  ["🥂", "clinking_glasses", "Celebration", ["cheers"], ["toast", "celebrate"]],
  ["🍾", "champagne", "Celebration", [], ["celebrate", "launch", "pop"]],
  ["💃", "dancer", "Celebration", [], ["party", "dance", "fun"]],
  ["🕺", "man_dancing", "Celebration", [], ["party", "dance", "fun"]],
  ["🎵", "musical_note", "Celebration", [], ["music", "sound"]],
  ["🎶", "notes", "Celebration", [], ["music", "song"]],
  ["🎸", "guitar", "Celebration", [], ["rock", "music"]],
  ["🥁", "drum", "Celebration", [], ["drumroll", "music"]],
]

export const STANDARD_EMOJIS = RAW_EMOJIS.map(([emoji, shortcode, category, aliases, keywords]) => ({
  kind: "standard",
  emoji,
  shortcode,
  category,
  aliases,
  keywords,
  quick: QUICK_SET.has(shortcode),
  search: [shortcode, category, ...aliases, ...keywords].join(" ").toLowerCase(),
}))

function scoreMatch(shortcode, aliases, q, isCustom) {
  const sc = shortcode.toLowerCase()
  const boost = isCustom ? 0 : 1
  if (sc === q) return 0 + boost
  if (aliases.some(a => a.toLowerCase() === q)) return 2 + boost
  if (sc.startsWith(q)) return 4 + boost
  if (aliases.some(a => a.toLowerCase().startsWith(q))) return 6 + boost
  if (sc.includes(q)) return 8 + boost
  return 10 + boost
}

export function normalizeCustomEmojis(customEmojis) {
  if (!Array.isArray(customEmojis)) return []
  return customEmojis
    .filter(ce => ce && typeof ce.shortcode === "string" && ce.shortcode.length > 0)
    .map(ce => ({
      kind: "custom",
      id: ce.id,
      shortcode: ce.shortcode,
      url: ce.url || `/custom-emojis/${ce.id}`,
      category: "Custom",
      aliases: [],
      keywords: ["custom"],
      quick: false,
      search: `${ce.shortcode} custom`.toLowerCase(),
    }))
}

export function searchEmojis(query, customEmojis = [], limit = 10) {
  const q = (query || "").trim().replace(/^:/, "").toLowerCase()
  if (!q) return []

  const results = []

  for (const ce of normalizeCustomEmojis(customEmojis)) {
    if (ce.search.includes(q)) {
      results.push({
        ...ce,
        score: scoreMatch(ce.shortcode, [], q, true),
      })
    }
  }

  for (const item of STANDARD_EMOJIS) {
    if (item.search.includes(q)) {
      results.push({
        ...item,
        score: scoreMatch(item.shortcode, item.aliases, q, false),
      })
    }
  }

  results.sort((a, b) => a.score - b.score || a.shortcode.localeCompare(b.shortcode))
  return results.slice(0, limit)
}
