// Pure logic for TipTap rich chat composer triggers (@, #, /, :) and entity chips.
import {searchEmojis} from "./emoji_catalog.mjs"

export function findActiveTrigger(textBeforeCursor) {
  if (typeof textBeforeCursor !== "string") return null

  const emojiMatch = textBeforeCursor.match(/(?:^|[\s(])(:)([a-zA-Z0-9_+-]{1,32})$/)
  if (emojiMatch) {
    const trigger = emojiMatch[1]
    const query = emojiMatch[2]
    const tokenLength = trigger.length + query.length
    return {
      trigger,
      query,
      fromOffset: textBeforeCursor.length - tokenLength,
      toOffset: textBeforeCursor.length,
    }
  }

  const match = textBeforeCursor.match(/(?:^|[\s(])([@#/])([a-zA-Z0-9._-]{0,48})$/)
  if (!match) return null
  const trigger = match[1]
  const query = match[2] || ""
  const tokenLength = trigger.length + query.length
  return {
    trigger,
    query,
    fromOffset: textBeforeCursor.length - tokenLength,
    toOffset: textBeforeCursor.length,
  }
}

export function toolbarTriggerText(textBeforeCursor, token) {
  return findActiveTrigger(textBeforeCursor + token) ? token : " " + token
}

export function filterCatalogForTrigger(catalog, trigger, query) {
  const q = (query || "").trim().toLowerCase()
  const matches = item => {
    if (!q) return true
    const haystack = `${item.alias || ""} ${item.label || ""} ${item.id || ""} ${item.sublabel || ""}`.toLowerCase()
    return haystack.includes(q)
  }

  if (trigger === ":") {
    const items = searchEmojis(query, catalog.custom_emojis || [], 10).map(item => ({
      entity: "emoji",
      kind: item.kind,
      id: item.kind === "custom" ? String(item.id) : item.shortcode,
      shortcode: item.shortcode,
      alias: item.shortcode,
      emoji: item.emoji || null,
      url: item.url || null,
      label: `:${item.shortcode}:`,
      sublabel: item.category,
    }))
    return items.length > 0 ? [{title: "Emojis", entity: "emoji", items}] : []
  }

  if (trigger === "@") {
    const groups = [
      {title: "Models (Preferred)", entity: "model", items: (catalog.models || []).filter(matches).slice(0, 6)},
      {title: "Repositories", entity: "repo", items: (catalog.repos || []).filter(matches).slice(0, 6)},
      {title: "Surfaces", entity: "surface", items: (catalog.surfaces || []).filter(matches).slice(0, 6)},
      {title: "Journeys", entity: "journey", items: (catalog.journeys || []).filter(matches).slice(0, 6)},
      {title: "People", entity: "person", items: (catalog.people || []).filter(matches).slice(0, 6)},
    ].filter(g => g.items.length > 0)
    return groups
  }

  if (trigger === "#") {
    const items = (catalog.threads || []).filter(matches).slice(0, 8)
    return items.length > 0 ? [{title: "Channels", entity: "thread", items}] : []
  }

  if (trigger === "/") {
    const items = (catalog.skills || []).filter(matches).slice(0, 8)
    return items.length > 0 ? [{title: "Skills & Tools", entity: "skill", items}] : []
  }

  return []
}

export function emojiInsertText(item, textBeforeCursor = "") {
  if (!item) return ""
  if (item.kind === "custom") {
    const separator = /[a-zA-Z0-9]$/.test(textBeforeCursor) ? " " : ""
    return `${separator}:${item.shortcode}: `
  }
  return `${item.emoji} `
}

export function flattenGroups(groups) {
  const flat = []
  for (const group of groups) {
    for (const item of group.items) {
      flat.push(item)
    }
  }
  return flat
}

export function chipPrefix(entity) {
  if (entity === "thread") return "#"
  if (entity === "skill") return "/"
  if (entity === "emoji") return ":"
  return "@"
}

export function chipDisplayText(item) {
  if (item.entity === "emoji") return `:${item.shortcode || item.alias || item.id}:`
  if (["surface", "journey"].includes(item.entity)) return "@" + item.entity + ":" + item.id
  const prefix = chipPrefix(item.entity)
  const core = (item.alias || item.label || item.id || "").replace(/^[@#/]+/, "")
  return `${prefix}${core}`
}

export function serializeEditorDocument(docJson) {
  const entities = []
  const lines = []

  function walkBlock(node) {
    if (!node) return ""
    if (node.type === "text") return node.text || ""
    if (node.type === "entityChip" && node.attrs) {
      entities.push({
        entity: node.attrs.entity,
        id: node.attrs.id,
        alias: node.attrs.alias,
        label: node.attrs.label,
      })
      return chipDisplayText(node.attrs)
    }
    if (node.type === "hardBreak") return "\n"
    if (Array.isArray(node.content)) {
      return node.content.map(walkBlock).join("")
    }
    return ""
  }

  if (docJson && Array.isArray(docJson.content)) {
    for (const block of docJson.content) {
      lines.push(walkBlock(block))
    }
  }

  return {
    body: lines.join("\n").trim(),
    entities,
  }
}
