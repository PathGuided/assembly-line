import test from "node:test"
import assert from "node:assert/strict"
import {
  chipDisplayText,
  emojiInsertText,
  filterCatalogForTrigger,
  findActiveTrigger,
  serializeEditorDocument,
  toolbarTriggerText,
} from "./chat_composer_core.mjs"

test("detects @, #, and / triggers at word boundaries", () => {
  assert.deepEqual(findActiveTrigger("ask @op"), {
    trigger: "@",
    query: "op",
    fromOffset: 4,
    toOffset: 7,
  })
  assert.deepEqual(findActiveTrigger("see #oauth-pkce"), {
    trigger: "#",
    query: "oauth-pkce",
    fromOffset: 4,
    toOffset: 15,
  })
  assert.deepEqual(findActiveTrigger("/code-s"), {
    trigger: "/",
    query: "code-s",
    fromOffset: 0,
    toOffset: 7,
  })
  assert.equal(findActiveTrigger("email@example.com"), null)
})

// node --test --test-name-pattern="toolbar triggers" assets/js/chat_composer.test.mjs
test("toolbar triggers separate from a preceding word and preserve existing boundaries", () => {
  assert.equal(toolbarTriggerText("e", "@"), " @")
  assert.equal(toolbarTriggerText("e", "/"), " /")
  assert.equal(toolbarTriggerText(" ", "@"), "@")
  assert.equal(toolbarTriggerText("(", "/"), "/")
  assert.equal(toolbarTriggerText("", "@"), "@")
})

test("disambiguates @ naming collisions across models, repos, and people", () => {
  const catalog = {
    models: [{entity: "model", id: "vendor/atlas-2", alias: "atlas", label: "Atlas 2", sublabel: "Premium"}],
    repos: [{entity: "repo", id: "atlas", alias: "atlas", label: "atlas", sublabel: "/code/atlas"}],
    people: [{entity: "person", id: "u1", alias: "atlas", label: "Atlas Kim", sublabel: "Workspace member"}],
    threads: [{entity: "thread", id: "1", alias: "oauth-pkce", label: "#oauth-pkce", sublabel: "OAuth"}],
    skills: [{entity: "skill", id: "code-search", alias: "code-search", label: "/code-search", sublabel: "Search"}],
  }

  const groups = filterCatalogForTrigger(catalog, "@", "atlas")
  assert.equal(groups.length, 3)
  assert.deepEqual(
    groups.map(g => g.entity),
    ["model", "repo", "person"]
  )
})

test("serializes TipTap entity chips into markdown body and structured entity list", () => {
  const doc = {
    type: "doc",
    content: [
      {
        type: "paragraph",
        content: [
          {type: "entityChip", attrs: {entity: "model", id: "anthropic/claude-opus-4.7", alias: "opus", label: "Claude Opus 4.7"}},
          {type: "text", text: " "},
          {type: "entityChip", attrs: {entity: "skill", id: "architecture-map", alias: "architecture-map", label: "/architecture-map"}},
          {type: "text", text: " check "},
          {type: "entityChip", attrs: {entity: "repo", id: "assembly-line", alias: "assembly-line", label: "assembly-line"}},
          {type: "text", text: " against "},
          {type: "entityChip", attrs: {entity: "thread", id: "42", alias: "oauth-pkce", label: "#oauth-pkce"}},
        ],
      },
    ],
  }

  const serialized = serializeEditorDocument(doc)
  assert.equal(serialized.body, "@opus /architecture-map check @assembly-line against #oauth-pkce")
  assert.equal(serialized.entities.length, 4)
  assert.equal(chipDisplayText({entity: "thread", alias: "oauth-pkce"}), "#oauth-pkce")
})

test("graph chips retain typed canonical IDs when serialized", () => {
  for (const [entity, id] of [["journey", "JRNY-001"], ["surface", "SCRN-002"]]) {
    const item = {entity, id, alias: "login"}
    const [group] = filterCatalogForTrigger({[entity + "s"]: [item]}, "@", "login")
    const result = serializeEditorDocument({content: [{type: "entityChip", attrs: group.items[0]}]})
    assert.equal(chipDisplayText(item), "@" + entity + ":" + id)
    assert.equal(result.entities[0].id, id)
  }
})

test("detects : emoji triggers at word boundaries and ignores bare :, times, and URLs", () => {
  assert.deepEqual(findActiveTrigger(":roc"), {
    trigger: ":",
    query: "roc",
    fromOffset: 0,
    toOffset: 4,
  })
  assert.deepEqual(findActiveTrigger("ship it :+1"), {
    trigger: ":",
    query: "+1",
    fromOffset: 8,
    toOffset: 11,
  })
  assert.deepEqual(findActiveTrigger("(:fire"), {
    trigger: ":",
    query: "fire",
    fromOffset: 1,
    toOffset: 6,
  })
  assert.deepEqual(findActiveTrigger("nice :ship_it"), {
    trigger: ":",
    query: "ship_it",
    fromOffset: 5,
    toOffset: 13,
  })

  // Must NOT trigger on bare colon, timestamps, URLs, or mid-word colons
  assert.equal(findActiveTrigger(":"), null)
  assert.equal(findActiveTrigger("hello :"), null)
  assert.equal(findActiveTrigger("12:30"), null)
  assert.equal(findActiveTrigger("https://example.com"), null)
  assert.equal(findActiveTrigger("https://"), null)
  assert.equal(findActiveTrigger("foo:bar"), null)
  assert.equal(findActiveTrigger(":rocket: "), null)
})

test("filters standard and custom workspace emojis for : autocomplete and formats insert text", () => {
  const catalog = {
    custom_emojis: [{id: 42, shortcode: "shipit_parrot", url: "/custom-emojis/42"}],
  }

  const rocketGroups = filterCatalogForTrigger(catalog, ":", "roc")
  assert.equal(rocketGroups.length, 1)
  assert.equal(rocketGroups[0].entity, "emoji")
  assert.equal(rocketGroups[0].items[0].shortcode, "rocket")
  assert.equal(rocketGroups[0].items[0].emoji, "🚀")
  assert.equal(emojiInsertText(rocketGroups[0].items[0]), "🚀 ")

  const plusOneGroups = filterCatalogForTrigger(catalog, ":", "+1")
  assert.equal(plusOneGroups[0].items[0].shortcode, "+1")
  assert.equal(plusOneGroups[0].items[0].emoji, "👍")

  const customGroups = filterCatalogForTrigger(catalog, ":", "shipit")
  assert.equal(customGroups.length, 1)
  const custom = customGroups[0].items.find(i => i.kind === "custom")
  assert.ok(custom)
  assert.equal(custom.shortcode, "shipit_parrot")
  assert.equal(custom.url, "/custom-emojis/42")
  assert.equal(emojiInsertText(custom), ":shipit_parrot: ")
  assert.equal(emojiInsertText(custom, "Ship"), " :shipit_parrot: ")
  assert.equal(emojiInsertText(custom, "Ship "), ":shipit_parrot: ")
})
