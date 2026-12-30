// Source-aware Markdown <-> ProseMirror JSON conversion for the Document tab.
// Uses no DOM: the marked lexer and Tiptap packages come from the committed
// browser bundle so this module also runs in plain Node for tests.
import {marked} from "../vendor/tiptap.mjs"

const BLOCK_MARK_TYPES = new Set([
  "paragraph",
  "heading",
  "blockquote",
  "bulletList",
  "orderedList",
  "taskList",
  "listItem",
  "taskItem",
  "codeBlock",
  "horizontalRule",
  "table",
  "tableRow",
  "tableHeader",
  "tableCell",
  "sourceBlock",
])

const MARK_ORDER = ["link", "bold", "italic", "strike", "code"]
const ENTITY_RE = /&(?:#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]+);/
const FOOTNOTE_REF_RE = /\[\^[^\]\s]+\]/
const FOOTNOTE_DEF_RE = /^ {0,3}\[\^[^\]]+\]:/
const FRONT_MATTER_LINE_RE = /^---[ \t]*$/

// ---------------------------------------------------------------------------
// Link policy (REQ-14)

export function linkPolicy(href) {
  if (typeof href !== "string") return "blocked"

  // Ignore leading whitespace and embedded tabs, newlines and control chars.
  let cleaned = href.replace(/^[\s\p{Cc}\p{Cf}]+/u, "")
  cleaned = cleaned.replace(/[\p{Cc}\p{Cf}]/gu, "")

  const scheme = cleaned.match(/^([A-Za-z][A-Za-z0-9+.-]*):/)
  if (scheme) {
    const name = scheme[1].toLowerCase()
    if (name === "http" || name === "https" || name === "mailto") return "open"
    return "blocked"
  }

  return "edit"
}

// ---------------------------------------------------------------------------
// Lexing helpers

function lexBlocks(source) {
  return new marked.Lexer({gfm: true}).lex(source)
}

function lexInline(source) {
  return new marked.Lexer({gfm: true}).inlineTokens(source || "", [])
}

function stripTrailingNewlines(raw) {
  const match = raw.match(/\n+$/)
  if (!match) return {source: raw, trailing: ""}
  return {source: raw.slice(0, raw.length - match[0].length), trailing: match[0]}
}

// Front matter starts at the first character with a `---` line and ends at the
// next `---` line (both may have trailing spaces/tabs). No closing line means
// it is not front matter.
function detectFrontMatter(lf) {
  const firstNl = lf.indexOf("\n")
  if (firstNl === -1) return null
  const firstLine = lf.slice(0, firstNl)
  if (!FRONT_MATTER_LINE_RE.test(firstLine)) return null

  let pos = firstNl + 1
  while (pos <= lf.length) {
    const nextNl = lf.indexOf("\n", pos)
    const end = nextNl === -1 ? lf.length : nextNl
    const line = lf.slice(pos, end)
    if (FRONT_MATTER_LINE_RE.test(line)) {
      return {source: lf.slice(0, end), end}
    }
    if (nextNl === -1) break
    pos = nextNl + 1
  }
  return null
}

// ---------------------------------------------------------------------------
// Inline conversion

function addMark(marks, mark) {
  if (!mark) return marks
  if (marks.some((m) => m.type === mark.type)) return marks
  return [...marks, mark]
}

function textNode(text, marks) {
  if (!text) return null
  const node = {type: "text", text}
  if (marks && marks.length > 0) node.marks = marks.map(cloneMark)
  return node
}

function cloneMark(mark) {
  const copy = {type: mark.type}
  if (mark.attrs) {
    const attrs = {}
    for (const key of Object.keys(mark.attrs)) {
      const value = mark.attrs[key]
      if (value !== undefined && value !== null && value !== "") attrs[key] = value
    }
    if (Object.keys(attrs).length > 0) copy.attrs = attrs
  }
  return copy
}

function sourceToken(raw, reason) {
  return {type: "sourceToken", attrs: {source: raw, reason: reason || "inline source"}}
}

function splitPlainText(raw, marks, out) {
  // Soft line breaks in a paragraph may become spaces inside an edited block.
  const normalized = raw.replace(/\r?\n/g, " ")
  if (!normalized) return

  let index = 0
  const pushText = (value) => {
    const node = textNode(value, marks)
    if (node) out.push(node)
  }

  while (index < normalized.length) {
    const rest = normalized.slice(index)
    const entityMatch = rest.match(ENTITY_RE)
    const footnoteMatch = rest.match(FOOTNOTE_REF_RE)
    let match = null
    let reason = null
    if (entityMatch && footnoteMatch) {
      if (entityMatch.index <= footnoteMatch.index) {
        match = entityMatch
        reason = "HTML entity"
      } else {
        match = footnoteMatch
        reason = "footnote reference"
      }
    } else if (entityMatch) {
      match = entityMatch
      reason = "HTML entity"
    } else if (footnoteMatch) {
      match = footnoteMatch
      reason = "footnote reference"
    }

    if (!match) {
      pushText(rest)
      break
    }

    if (match.index > 0) pushText(rest.slice(0, match.index))
    out.push(sourceToken(match[0], reason))
    index += match.index + match[0].length
  }
}

function isInlineLinkRaw(raw) {
  return /^\[(?:[^\]\\]|\\.)*\]\(/.test(raw)
}

function convertInlineTokens(tokens, marks = []) {
  const out = []
  const list = Array.isArray(tokens) ? tokens : []

  for (const token of list) {
    switch (token.type) {
      case "text": {
        const raw = token.raw !== undefined ? token.raw : token.text || ""
        splitPlainText(raw, marks, out)
        break
      }
      case "escape": {
        const node = textNode(token.text !== undefined ? token.text : token.raw, marks)
        if (node) out.push(node)
        break
      }
      case "strong": {
        const inner = convertInlineTokens(
          token.tokens || lexInline(token.raw),
          addMark(marks, {type: "bold"})
        )
        out.push(...inner)
        break
      }
      case "em": {
        const inner = convertInlineTokens(
          token.tokens || lexInline(token.raw),
          addMark(marks, {type: "italic"})
        )
        out.push(...inner)
        break
      }
      case "del": {
        const inner = convertInlineTokens(
          token.tokens || lexInline(token.raw),
          addMark(marks, {type: "strike"})
        )
        out.push(...inner)
        break
      }
      case "codespan": {
        const value = token.text !== undefined ? token.text : token.raw
        const node = textNode(value, addMark(marks, {type: "code"}))
        if (node) out.push(node)
        break
      }
      case "br": {
        out.push({type: "hardBreak"})
        break
      }
      case "link": {
        const raw = token.raw || ""
        const href = token.href || ""
        const isAutolink = raw.startsWith("<") && raw.endsWith(">")
        const isBare = !raw.startsWith("[") && !isAutolink
        const inlineLink = isInlineLinkRaw(raw)
        if (!inlineLink && !isAutolink && !isBare) {
          out.push(sourceToken(raw, "reference link"))
          break
        }
        if (linkPolicy(href) === "blocked") {
          out.push(sourceToken(raw, "blocked link"))
          break
        }
        const attrs = {href}
        if (token.title) attrs.title = token.title
        const linkMark = {type: "link", attrs}
        const children = convertInlineTokens(
          token.tokens || lexInline(token.text || raw),
          addMark(marks, linkMark)
        )
        if (children.some((child) => child.type === "sourceToken")) {
          out.push(sourceToken(raw, "link with source token"))
        } else {
          out.push(...children)
        }
        break
      }
      case "image": {
        out.push(sourceToken(token.raw || "", "image"))
        break
      }
      case "html": {
        out.push(sourceToken(token.raw || token.text || "", "inline HTML"))
        break
      }
      case "checkbox":
        break
      default: {
        const raw = token.raw || token.text || ""
        if (raw) out.push(sourceToken(raw, `unknown inline syntax: ${token.type}`))
        break
      }
    }
  }

  return coalesceInline(out)
}

function sameMarks(a, b) {
  return JSON.stringify(normalizeMarks(a || [])) === JSON.stringify(normalizeMarks(b || []))
}

function coalesceInline(nodes) {
  const out = []
  for (const node of nodes) {
    if (!node) continue
    if (node.type === "text" && !node.text) continue
    const prev = out[out.length - 1]
    if (
      prev &&
      prev.type === "text" &&
      node.type === "text" &&
      sameMarks(prev.marks, node.marks)
    ) {
      prev.text += node.text
    } else {
      out.push(node)
    }
  }
  return out
}

// ---------------------------------------------------------------------------
// Block conversion

function attrsOrNone(attrs) {
  return attrs && Object.keys(attrs).length > 0 ? attrs : undefined
}

function inlineParagraph(inline) {
  const node = {type: "paragraph"}
  if (inline.length > 0) node.content = inline
  return node
}

function convertCell(cell, isHeader, align) {
  const tokens = cell.tokens || lexInline(cell.text || "")
  const inline = convertInlineTokens(tokens)
  const attrs = {}
  if (align === "left" || align === "center" || align === "right") attrs.align = align
  const node = {type: isHeader ? "tableHeader" : "tableCell"}
  const a = attrsOrNone(attrs)
  if (a) node.attrs = a
  node.content = [inlineParagraph(inline)]
  return node
}

function convertTable(token) {
  const aligns = token.align || []
  const columns = Math.max(
    (token.header || []).length,
    ...((token.rows || []).map((row) => row.length)),
    1
  )
  const rows = []
  const headerCells = (token.header || []).map((cell, index) =>
    convertCell(cell, true, aligns[index] || cell.align || null)
  )
  while (headerCells.length < columns) {
    headerCells.push(convertCell({text: "", tokens: []}, true, aligns[headerCells.length] || null))
  }
  rows.push({type: "tableRow", content: headerCells})

  for (const row of token.rows || []) {
    const cells = row.map((cell, index) =>
      convertCell(cell, false, aligns[index] || cell.align || null)
    )
    while (cells.length < columns) {
      cells.push(convertCell({text: "", tokens: []}, false, aligns[cells.length] || null))
    }
    rows.push({type: "tableRow", content: cells.slice(0, columns)})
  }

  return {ok: true, node: {type: "table", content: rows}}
}

function convertListItem(item) {
  const blocks = []
  const tokens = item.tokens || []
  for (const token of tokens) {
    if (token.type === "checkbox") continue
    if (token.type === "text") {
      const inline = convertInlineTokens(token.tokens || lexInline(token.text || ""))
      blocks.push(inlineParagraph(inline))
      continue
    }
    if (token.type === "space") continue
    const result = convertBlockToken(token)
    if (!result.ok) return result
    blocks.push(result.node)
  }
  if (blocks.length === 0) blocks.push({type: "paragraph"})
  const attrs = item.task ? {checked: item.checked === true} : undefined
  const node = {type: item.task ? "taskItem" : "listItem", content: blocks}
  const a = attrsOrNone(attrs)
  if (a) node.attrs = a
  return {ok: true, node}
}

function convertList(token) {
  if (token.ordered) {
    if ((token.items || []).some((item) => item.task)) {
      return {ok: false, reason: "ordered task list"}
    }
    const items = []
    for (const item of token.items || []) {
      const result = convertListItem(item)
      if (!result.ok) return result
      // An ordered list uses listItem nodes.
      if (result.node.type === "taskItem") return {ok: false, reason: "task list"}
      items.push(result.node)
    }
    const start = typeof token.start === "number" && token.start > 0 ? token.start : 1
    const node = {type: "orderedList", content: items}
    if (start !== 1) node.attrs = {start}
    return {ok: true, node}
  }

  const items = token.items || []
  const taskCount = items.filter((item) => item.task).length
  if (taskCount > 0 && taskCount !== items.length) {
    return {ok: false, reason: "mixed task list"}
  }
  const isTask = taskCount === items.length && items.length > 0
  const nodes = []
  for (const item of items) {
    const result = convertListItem(item)
    if (!result.ok) return result
    if (isTask) {
      result.node.type = "taskItem"
      result.node.attrs = {checked: item.checked === true}
      nodes.push(result.node)
    } else {
      result.node.type = "listItem"
      delete result.node.attrs
      nodes.push(result.node)
    }
  }
  return {ok: true, node: {type: isTask ? "taskList" : "bulletList", content: nodes}}
}

function convertBlockToken(token, ctx = {}) {
  switch (token.type) {
    case "heading": {
      const level = Math.min(6, Math.max(1, Number(token.depth) || 1))
      const inline = convertInlineTokens(token.tokens || lexInline(token.text || token.raw))
      const node = {type: "heading", attrs: {level}}
      if (inline.length > 0) node.content = inline
      return {ok: true, node}
    }
    case "paragraph": {
      const raw = token.raw || ""
      if (FOOTNOTE_DEF_RE.test(raw)) {
        return {ok: false, reason: "footnote definition", protected: true}
      }
      const inline = convertInlineTokens(token.tokens || lexInline(token.text || raw))
      return {ok: true, node: inlineParagraph(inline)}
    }
    case "list":
      return convertList(token)
    case "blockquote": {
      const children = []
      for (const child of token.tokens || []) {
        if (child.type === "space") continue
        const result = convertBlockToken(child, ctx)
        if (!result.ok) return result
        children.push(result.node)
      }
      if (children.length === 0) children.push({type: "paragraph"})
      return {ok: true, node: {type: "blockquote", content: children}}
    }
    case "code": {
      const attrs = token.lang ? {language: token.lang} : undefined
      const node = {type: "codeBlock"}
      const a = attrsOrNone(attrs)
      if (a) node.attrs = a
      const text = token.text !== undefined ? token.text : ""
      if (text !== "") node.content = [{type: "text", text}]
      return {ok: true, node}
    }
    case "table":
      return convertTable(token)
    case "hr":
      return {ok: true, node: {type: "horizontalRule"}}
    case "html":
      return {ok: false, reason: "HTML block", protected: true}
    case "def":
      return {ok: false, reason: "link definition", protected: true}
    default:
      return {ok: false, reason: `unknown block syntax: ${token.type}`, protected: true}
  }
}

function collectDefs(tokens) {
  return tokens
    .filter((token) => token.type === "def")
    .map((token) => (token.raw || "").replace(/\n+$/, ""))
    .filter((raw) => raw !== "")
}

// ---------------------------------------------------------------------------
// Normalization and equality

function normalizeMark(mark) {
  const out = {type: mark.type}
  if (mark.attrs) {
    const attrs = {}
    for (const key of Object.keys(mark.attrs).sort()) {
      const value = mark.attrs[key]
      if (value === undefined || value === null || value === "") continue
      if (mark.type === "link" && (key === "target" || key === "rel" || key === "class")) continue
      attrs[key] = value
    }
    if (Object.keys(attrs).length > 0) out.attrs = attrs
  }
  return out
}

function normalizeMarks(marks) {
  if (!Array.isArray(marks) || marks.length === 0) return []
  const seen = new Set()
  const unique = []
  for (const mark of marks) {
    if (!mark || !mark.type || seen.has(mark.type)) continue
    seen.add(mark.type)
    unique.push(normalizeMark(mark))
  }
  unique.sort((a, b) => MARK_ORDER.indexOf(a.type) - MARK_ORDER.indexOf(b.type))
  return unique
}

function normalizeAttrs(type, attrs) {
  if (!attrs) return undefined
  const out = {}
  for (const key of Object.keys(attrs).sort()) {
    if (key === "reason") continue
    const value = attrs[key]
    if (value === undefined || value === null) continue
    if (type === "orderedList" && key === "start" && Number(value) === 1) continue
    if (type === "codeBlock" && key === "language" && value === "") continue
    if (type === "taskItem" && key === "checked" && value === false) continue
    if (type === "link" && key === "title" && value === "") continue
    if ((type === "tableCell" || type === "tableHeader") && key === "align" && !value) continue
    if ((type === "tableCell" || type === "tableHeader") && key === "colwidth" && !value) continue
    if ((type === "tableCell" || type === "tableHeader") && (key === "colspan" || key === "rowspan") && Number(value) === 1) continue
    out[key] = value
  }
  return Object.keys(out).length > 0 ? out : undefined
}

function normalizeNode(node) {
  if (node === null || node === undefined) return null
  if (typeof node !== "object") return node
  if (typeof node.toJSON === "function") return normalizeNode(node.toJSON())

  const out = {type: node.type}
  if (node.type === "text") {
    out.text = node.text || ""
    const marks = normalizeMarks(node.marks)
    if (marks.length > 0) out.marks = marks
    return out
  }

  const attrs = normalizeAttrs(node.type, node.attrs)
  if (attrs) out.attrs = attrs
  if (Array.isArray(node.content)) {
    const content = node.content.map(normalizeNode).filter((child) => child !== null)
    if (content.length > 0) out.content = content
  }
  return out
}

function normalizeDocNodes(nodes) {
  return (nodes || []).map(normalizeNode).filter((node) => node !== null)
}

function normalizedJson(node) {
  return JSON.stringify(normalizeNode(node))
}

function nodesEqual(a, b) {
  return normalizedJson(a) === normalizedJson(b)
}

// ---------------------------------------------------------------------------
// Canonical Markdown serialization (new and edited blocks)


// Escape leading block syntax so text that looked like inline content stays a
// paragraph when written back and reparsed.
function escapeBlockLeadingLine(line, index) {
  if (!line) return line
  const patterns = [
    [/^( {0,3})(#{1,6})(?!#)(?=[ \t]|$)/, (m) => `${m[1]}\\${m[0].slice(m[1].length)}`],
    [/^( {0,3})(>)/, (m) => `${m[1]}\\${m[0].slice(m[1].length)}`],
    [/^( {0,3})([-*_])(?:[ \t]*\2){2,}[ \t]*$/, (m) => `${m[1]}\\${m[0].slice(m[1].length)}`],
    [/^( {0,3})([-*+])(?=[ \t]|$)/, (m) => `${m[1]}\\${m[0].slice(m[1].length)}`],
    [/^( {0,3}\d{1,9})([.)])(?=[ \t]|$)/, (m) => `${m[1]}\\${m[0].slice(m[1].length)}`],
    [/^( {0,3})(`{3,}|~{3,})/, (m) => `${m[1]}\\${m[0].slice(m[1].length)}`],
  ]
  for (const [regex, replace] of patterns) {
    if (regex.test(line)) return line.replace(regex, (...args) => replace(args))
  }
  if (index === 0) {
    const linkDef = /^( {0,3})(\[[^\]\n]+\]:)/
    if (linkDef.test(line)) {
      const tokens = lexBlocks(line + "\n")
      if (tokens.length === 1 && tokens[0].type === "def") {
        return line.replace(linkDef, (...args) => `${args[1]}\\${args[0].slice(args[1].length)}`)
      }
    }
  }
  if (index > 0 && /^( {0,3})(=+)[ \t]*$/.test(line)) {
    return line.replace(/^( {0,3})(=+)[ \t]*$/, (...args) => `${args[1]}\\${args[0].slice(args[1].length)}`)
  }
  return line
}

function escapeBlockLeadingSyntax(text) {
  return String(text)
    .split("\n")
    .map((line, index) => escapeBlockLeadingLine(line, index))
    .join("\n")
}

function escapeBackslashes(text) {
  return text.replace(/\\/g, "\\\\")
}

function inlineIsPlain(source) {
  const tokens = lexInline(source)
  for (const token of tokens) {
    if (token.type === "escape") continue
    if (token.type === "text") {
      if (token.raw !== token.text) return false
      // Entities are decoded by Markdown renderers; keep them literal text.
      if (ENTITY_RE.test(token.raw)) return false
      continue
    }
    return false
  }
  return true
}

function inlineTokensInContext(source, ctx) {
  if (ctx && ctx.insideLink) {
    const wrapped = lexInline(`[${source}](https://example.invalid)`)
    if (wrapped.length === 1 && wrapped[0].type === "link" && Array.isArray(wrapped[0].tokens)) {
      return wrapped[0].tokens
    }
    return [{type: "html", raw: source, text: source}]
  }
  return lexInline(source)
}

function inlineIsPlainInContext(source, ctx) {
  if (ctx && ctx.insideLink) {
    const tokens = inlineTokensInContext(source, ctx)
    for (const token of tokens) {
      if (token.type === "escape") continue
      if (token.type === "text") {
        if (token.raw !== token.text) return false
        if (ENTITY_RE.test(token.raw)) return false
        continue
      }
      return false
    }
    return true
  }
  return inlineIsPlain(source)
}

function escapeInlineText(text, ctx = {}) {
  if (!text) return ""
  const value = text.replace(/\r?\n/g, " ")

  if (inlineIsPlainInContext(value, ctx)) return value

  // Iteratively escape the first character of the first markup token until
  // the text stays plain. Only characters that change parsing are escaped.
  let current = value
  for (let attempt = 0; attempt < 40; attempt += 1) {
    if (inlineIsPlainInContext(current, ctx)) return current
    const tokens = inlineTokensInContext(current, ctx)
    let changed = false
    for (const token of tokens) {
      if (token.type === "text" && token.raw === token.text && !ENTITY_RE.test(token.raw)) {
        continue
      }
      if (token.type === "escape") continue
      const raw = token.raw || token.text || ""
      const firstPunct = raw.search(/[\\`*_{}\[\]()#+\-.!<>~|&"':]/)
      if (firstPunct >= 0) {
        const index = current.indexOf(raw)
        if (index >= 0) {
          const pos = index + firstPunct
          current = current.slice(0, pos) + "\\" + current.slice(pos)
          changed = true
          break
        }
      }
    }
    if (!changed) break
  }

  if (inlineIsPlainInContext(current, ctx)) return current

  // Conservative fallback: escape ASCII punctuation that can start markup,
  // leaving intraword underscores alone (CommonMark does not emphasize them).
  let result = ""
  for (let i = 0; i < current.length; i += 1) {
    const ch = current[i]
    const prev = i > 0 ? current[i - 1] : ""
    const next = i + 1 < current.length ? current[i + 1] : ""
    const isWord = /[A-Za-z0-9]/u.test(prev) && /[A-Za-z0-9]/u.test(next)
    if ("\\`*_{}[]<>~|&!".includes(ch) && !(ch === "_" && isWord)) {
      result += `\\${ch}`
    } else {
      result += ch
    }
  }
  return result
}

function codeSpan(text) {
  const content = String(text)
  const runs = content.match(/`+/g) || []
  const longest = runs.reduce((max, run) => Math.max(max, run.length), 0)
  const fence = "`".repeat(longest + 1)
  const needsPad =
    content.startsWith("`") ||
    content.endsWith("`") ||
    (content.startsWith(" ") && content.endsWith(" ") && /\S/.test(content))
  return needsPad ? `${fence} ${content} ${fence}` : `${fence}${content}${fence}`
}

function escapeTitle(title) {
  return String(title).replace(/\\/g, "\\\\").replace(/"/g, '\\"')
}

function escapeLinkDestination(href) {
  const value = String(href)
  if (value === "" || /[\s()<>]/.test(value)) {
    return `<${value.replace(/>/g, "%3E")}>`
  }
  return value
}

function linkKey(mark) {
  if (!mark) return ""
  const attrs = mark.attrs || {}
  return `${attrs.href || ""}\u0000${attrs.title || ""}`
}

function markByType(node, type) {
  if (!node || !Array.isArray(node.marks)) return null
  return node.marks.find((mark) => mark.type === type) || null
}

function renderLeaf(node, ctx) {
  if (!node) return ""
  switch (node.type) {
    case "text": {
      if (markByType(node, "code")) return codeSpan(node.text || "")
      return escapeInlineText(node.text || "", ctx)
    }
    case "hardBreak":
      return ctx.table ? " " : "\\\n"
    case "sourceToken":
      return (node.attrs && node.attrs.source) || ""
    default:
      if (node.type === "image" || node.type === "html") {
        return (node.attrs && node.attrs.source) || ""
      }
      return ""
  }
}

function serializeInline(nodes, ctx = {}) {
  const list = coalesceInline(
    (nodes || []).map((node) => {
      if (node && node.type === "text" && typeof node.toJSON === "function") return node.toJSON()
      return node
    })
  ).filter(Boolean)
  if (list.length === 0) return ""

  const outerMarks = ["link", "bold", "italic", "strike"]

  function renderRange(range, level, activeCtx = ctx) {
    if (range.length === 0) return ""
    if (level >= outerMarks.length) {
      return range.map((node) => renderLeaf(node, activeCtx)).join("")
    }
    const markType = outerMarks[level]
    let out = ""
    let index = 0
    while (index < range.length) {
      const node = range[index]
      const mark = node.type === "text" ? markByType(node, markType) : null
      if (!mark) {
        const run = []
        let cursor = index
        while (cursor < range.length) {
          const candidate = range[cursor]
          const candidateMark =
            candidate.type === "text" ? markByType(candidate, markType) : null
          if (candidateMark) break
          run.push(candidate)
          cursor += 1
        }
        out += renderRange(run, level + 1, activeCtx)
        index = cursor
        continue
      }
      // Group consecutive text nodes carrying the same mark (and same link
      // destination for links) so outer marks are not closed and reopened
      // around every inner mark.
      const group = [node]
      const key = markType === "link" ? linkKey(mark) : ""
      let next = index + 1
      while (next < range.length) {
        const candidate = range[next]
        const candidateMark = candidate.type === "text" ? markByType(candidate, markType) : null
        if (!candidateMark) break
        if (markType === "link" && linkKey(candidateMark) !== key) break
        group.push(candidate)
        next += 1
      }
      if (markType === "link") {
        const attrs = mark.attrs || {}
        const href = attrs.href || ""
        const title = attrs.title
        if (linkPolicy(href) === "blocked") {
          out += renderRange(group, level + 1, activeCtx)
          index = next
          continue
        }
        const onlyLinkMark =
          group.length === 1 &&
          group[0].type === "text" &&
          (group[0].marks || []).length === 1 &&
          /^(https?:\/\/|mailto:)/i.test(href)
        const rawText = onlyLinkMark ? group[0].text : undefined
        const isAutolinkForm =
          onlyLinkMark &&
          rawText !== undefined &&
          (rawText === href ||
            `mailto:${rawText}` === href ||
            (href.startsWith("mailto:") && rawText === href.slice(7)))
        if (isAutolinkForm) {
          out += `<${rawText}>`
        } else {
          const inner = renderRange(group, level + 1, {...activeCtx, insideLink: true})
          const titlePart = title ? ` "${escapeTitle(title)}"` : ""
          out += `[${inner}](${escapeLinkDestination(href)}${titlePart})`
        }
      } else {
        // Markdown delimiters must touch non-whitespace on the inside.
        const inner = renderRange(group, level + 1, activeCtx)
        const core = inner.trim()
        if (core) {
          const delimiter = {bold: "**", italic: "*", strike: "~~"}[markType]
          const start = inner.length - inner.trimStart().length
          const end = start + core.length
          out += inner.slice(0, start) + delimiter + core + delimiter + inner.slice(end)
        } else {
          out += inner
        }
      }
      index = next
    }
    return out
  }

  return renderRange(list, 0)
}

function indentLines(text, prefix) {
  return text
    .split("\n")
    .map((line) => (line === "" ? "" : prefix + line))
    .join("\n")
}

function serializeList(node, ctx = {}) {
  const items = node.content || []
  if (node.type === "taskList") {
    return serializeListItems(items, () => "- ", ctx, true)
  }
  if (node.type === "orderedList") {
    const start =
      node.attrs && Number.isFinite(Number(node.attrs.start)) ? Number(node.attrs.start) : 1
    return serializeListItems(items, (index) => `${start + index}. `, ctx, false)
  }
  return serializeListItems(items, () => "- ", ctx, false)
}

function serializeListItems(items, markerForBase, ctx = {}, task = false) {
  const lines = []
  for (let index = 0; index < items.length; index += 1) {
    const item = items[index]
    let marker = markerForBase(index)
    if (task) {
      marker = item.attrs && item.attrs.checked ? "- [x] " : "- [ ] "
    }
    const blocks = item.content || []
    if (blocks.length === 0) {
      lines.push(marker.trimEnd())
      continue
    }
    const pad = " ".repeat(marker.length)
    const first = serializeBlock(blocks[0], ctx)
    const firstLines = first.split("\n")
    lines.push(marker + firstLines.shift())
    for (const line of firstLines) lines.push(line === "" ? "" : pad + line)
    for (let i = 1; i < blocks.length; i += 1) {
      const block = blocks[i]
      const nestedList = ["bulletList", "orderedList", "taskList"].includes(block.type)
      if (nestedList) {
        // Nested lists attach directly under the item without a blank line
        // unless the list was loose; canonical tight lists have none.
        const text = serializeBlock(block, ctx)
        for (const line of text.split("\n")) lines.push(line === "" ? "" : pad + line)
      } else {
        lines.push("")
        const text = serializeBlock(block, ctx)
        for (const line of text.split("\n")) lines.push(line === "" ? "" : pad + line)
      }
    }
  }
  return lines.join("\n")
}

function serializeBlock(node, ctx = {}) {
  if (!node) return ""
  if (typeof node.toJSON === "function") return serializeBlock(node.toJSON(), ctx)
  switch (node.type) {
    case "paragraph": {
      const inline = serializeInline(node.content || [], ctx)
      return ctx.table ? inline : escapeBlockLeadingSyntax(inline)
    }
    case "heading": {
      const level = Math.min(6, Math.max(1, (node.attrs && node.attrs.level) || 1))
      return `${"#".repeat(level)} ${serializeInline(node.content || [], ctx)}`
    }
    case "horizontalRule":
      return "---"
    case "blockquote": {
      const inner = (node.content || [])
        .map((child) => serializeBlock(child, ctx))
        .join("\n\n")
      return inner
        .split("\n")
        .map((line) => (line === "" ? ">" : `> ${line}`))
        .join("\n")
    }
    case "codeBlock": {
      const content = (node.content || []).map((child) => child.text || "").join("")
      const runs = content.match(/`+/g) || []
      const longest = runs.reduce((max, run) => Math.max(max, run.length), 0)
      const fence = "`".repeat(Math.max(3, longest + 1))
      const info = (node.attrs && node.attrs.language) || ""
      const body = content.endsWith("\n") || content === "" ? content : `${content}\n`
      return `${fence}${info}\n${body}${fence}`
    }
    case "bulletList":
    case "orderedList":
    case "taskList":
      return serializeList(node, ctx)
    case "listItem":
    case "taskItem": {
      const blocks = node.content || []
      return blocks.map((block) => serializeBlock(block, ctx)).join("\n\n")
    }
    case "table": {
      const rows = node.content || []
      if (rows.length === 0) return ""
      const cellInline = (cell) =>
        (cell.content || [])
          .map((child) => {
            if (child.type === "paragraph") {
              return serializeInline(child.content || [], {...ctx, table: true})
            }
            return serializeBlock(child, {...ctx, table: true})
          })
          .join(" ")
          // GFM splits cells before parsing inline code, links or plain text.
          .replace(/\r?\n/g, " ")
          .replace(/(\\*)\|/g, (pipe, slashes) => slashes.length % 2 ? pipe : "\\" + pipe)
      const headerRow = rows[0]
      const headerCells = (headerRow.content || []).map(cellInline)
      const aligns = (headerRow.content || []).map((cell) => cell.attrs && cell.attrs.align)
      const delimiter = aligns.map((align) => {
        if (align === "left") return ":--"
        if (align === "center") return ":-:"
        if (align === "right") return "--:"
        return "---"
      })
      const lines = []
      lines.push(`| ${headerCells.join(" | ")} |`)
      lines.push(`| ${delimiter.join(" | ")} |`)
      for (let i = 1; i < rows.length; i += 1) {
        const cells = (rows[i].content || []).map(cellInline)
        lines.push(`| ${cells.join(" | ")} |`)
      }
      return lines.join("\n")
    }
    case "sourceBlock":
      return (node.attrs && node.attrs.source) || ""
    default:
      return serializeInline(node.content || [], ctx)
  }
}

function serializeBlockTop(node, ctx = {}) {
  return serializeBlock(node, ctx)
}

// ---------------------------------------------------------------------------
// Parsing a source string into block records

function parseBodyTokens(lf, defsText, opts) {
  const tokens = lexBlocks(lf)
  const defs = collectDefs(tokens)
  const gaps = [""]
  const blocks = []
  let pending = ""

  for (const token of tokens) {
    if (token.type === "space") {
      pending += token.raw || ""
      continue
    }
    const raw = token.raw || ""
    const {source, trailing} = stripTrailingNewlines(raw)
    if (blocks.length === 0) {
      gaps[0] = pending
    } else {
      gaps[blocks.length] = pending
    }
    pending = trailing
    blocks.push({source, token})
  }
  gaps[blocks.length] = pending
  return {blocks, gaps, defs}
}

function isEditableCandidate(token) {
  return ["heading", "paragraph", "list", "blockquote", "code", "table", "hr"].includes(
    token.type
  )
}

function buildBlockRecord(source, token, opts = {}) {
  let node = null
  let editable = false
  let reason = null

  if (token.type === "frontMatter") {
    node = {type: "sourceBlock", attrs: {source, reason: "front matter"}}
    reason = "front matter"
  } else if (!isEditableCandidate(token)) {
    const converted = convertBlockToken(token, opts)
    reason = converted.reason || "unknown block syntax"
    if (token.type === "def" && /^ {0,3}\[\^/.test(source)) reason = "footnote definition"
    node = {type: "sourceBlock", attrs: {source, reason}}
  } else {
    const converted = convertBlockToken(token, opts)
    if (!converted.ok) {
      reason = converted.reason || "unsupported block syntax"
      node = {type: "sourceBlock", attrs: {source, reason}}
    } else {
      node = converted.node
      editable = true
      if (opts.roundtrip !== false) {
        const canonical = serializeBlockTop(node)
        if (canonical.trim() === "" && source.trim() !== "") {
          editable = false
          reason = "block does not round-trip"
        } else {
          const defsSuffix =
            opts.defs && opts.defs.length > 0 ? `\n\n${opts.defs.join("\n")}` : ""
          const reparsed = rawParse(canonical + defsSuffix, {roundtrip: false})
          const target = reparsed.blocks[0]
          if (!target || !nodesEqual(target.node, node)) {
            editable = false
            reason = "block does not round-trip"
          } else if (reparsed.blocks.length > 1 && !opts.defs?.length) {
            // Serialization produced more than one block from one block.
            const extra = reparsed.blocks.slice(1)
            if (extra.some((block) => block.token.type !== "def")) {
              editable = false
              reason = "block does not round-trip"
            }
          }
        }
      }
      if (!editable) {
        node = {type: "sourceBlock", attrs: {source, reason}}
      }
    }
  }

  return {source, editable, reason, node, token}
}

function rawParse(lf, opts = {}) {
  const fm = detectFrontMatter(lf)
  let body = lf
  let fmBlock = null
  if (fm) {
    body = lf.slice(fm.end)
    fmBlock = {source: fm.source, token: {type: "frontMatter", raw: fm.source}}
  }

  const {blocks: bodyBlocks, gaps: bodyGaps, defs} = parseBodyTokens(body, null, opts)
  const allDefs = [...defs]
  const records = []

  if (fmBlock) {
    records.push(buildBlockRecord(fmBlock.source, fmBlock.token, opts))
  }
  for (const entry of bodyBlocks) {
    const record = buildBlockRecord(entry.source, entry.token, {
      ...opts,
      defs: allDefs,
    })
    records.push(record)
  }

  let gaps
  if (fmBlock) {
    if (records.length > 1) {
      gaps = ["", ...bodyGaps]
    } else {
      gaps = ["", bodyGaps[0] || ""]
    }
  } else {
    gaps = bodyGaps
  }

  return {blocks: records, gaps, defs: allDefs}
}

// ---------------------------------------------------------------------------
// Join and separator rules

function normalMatchesListMerge(originalNodes, parsedNodes) {
  const a = normalizeDocNodes(originalNodes)
  const b = normalizeDocNodes(parsedNodes)

  if (JSON.stringify(a) === JSON.stringify(b)) return true

  const sameListType = (x, y) =>
    x &&
    y &&
    x.type === y.type &&
    ["bulletList", "orderedList", "taskList"].includes(x.type)

  let i = 0
  let j = 0
  while (i < a.length && j < b.length) {
    if (JSON.stringify(a[i]) === JSON.stringify(b[j])) {
      i += 1
      j += 1
      continue
    }
    if (!sameListType(a[i], b[j])) return false
    // Try merging a run of adjacent lists of the same kind.
    let merged = null
    let k = i
    let matched = false
    while (k < a.length && sameListType(a[i], a[k])) {
      if (k === i) {
        merged = {
          type: a[k].type,
          attrs: a[k].attrs ? {...a[k].attrs} : undefined,
          content: [...(a[k].content || [])],
        }
      } else {
        merged = {
          ...merged,
          content: [...(merged.content || []), ...(a[k].content || [])],
        }
      }
      const clean = normalizeNode(merged)
      if (JSON.stringify(clean) === JSON.stringify(b[j])) {
        matched = true
        k += 1
        break
      }
      k += 1
    }
    if (!matched) return false
    i = k
    j += 1
  }
  return i === a.length && j === b.length
}

function isBlankParagraph(node) {
  if (!node || node.type !== "paragraph") return false
  const content = node.content || []
  if (content.length === 0) return true
  return content.every(
    (child) =>
      (child.type === "text" && (!child.text || child.text === "")) ||
      (child.type === "hardBreak" ? false : false)
  )
}

function buildResult(prefix, blockStrings, between, suffix) {
  let out = prefix
  for (let i = 0; i < blockStrings.length; i += 1) {
    if (i > 0) out += between[i - 1]
    out += blockStrings[i]
  }
  out += suffix
  return out
}

function lcsMatch(originalNormalized, currentNormalized) {
  const a = originalNormalized.map(node => JSON.stringify(node))
  const b = currentNormalized.map(node => JSON.stringify(node))
  const n = a.length
  const m = b.length
  // Prefer same-position matches when an edit creates duplicate blocks.
  // One additional match always outweighs all position bonuses combined.
  const weight = Math.min(n, m) + 1
  const dp = Array.from({length: n + 1}, () => new Array(m + 1).fill(0))
  const matchScore = (i, j) =>
    a[i] === b[j] ? dp[i + 1][j + 1] + weight + (i === j ? 1 : 0) : -1
  for (let i = n - 1; i >= 0; i -= 1) {
    for (let j = m - 1; j >= 0; j -= 1) {
      dp[i][j] = Math.max(matchScore(i, j), dp[i + 1][j], dp[i][j + 1])
    }
  }
  const pairs = []
  let i = 0
  let j = 0
  while (i < n && j < m) {
    if (matchScore(i, j) === dp[i][j]) {
      pairs.push([i, j])
      i += 1
      j += 1
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      i += 1
    } else {
      j += 1
    }
  }
  return pairs
}

function joinBlocks(state, currentNodes) {
  const original = state.blocks
  const gaps = state.gaps
  const n = original.length
  const m = currentNodes.length

  const blockStrings = currentNodes.map((node, index) => {
    const matchedOrig = state.matchOrig[index]
    if (matchedOrig !== undefined && nodesEqual(node, original[matchedOrig].node)) {
      return original[matchedOrig].source
    }
    return serializeBlockTop(node)
  })

  const between = new Array(Math.max(0, m - 1)).fill("\n\n")
  const mOrig = state.matchOrig

  // Decompose into runs between matched anchors.
  const currentMatched = currentNodes.map((_, idx) => mOrig[idx])
  let cursor = 0
  // Leading anchor sequence: walk through all anchors.
  let i = 0
  while (i < m) {
    if (currentMatched[i] !== undefined) {
      // Adjacent matched blocks: separator comes from original gaps.
      if (i > 0 && currentMatched[i - 1] !== undefined && currentMatched[i] === currentMatched[i - 1] + 1) {
        between[i - 1] = gaps[currentMatched[i]]
      }
      i += 1
      continue
    }

    // Unmatched run [i, j)
    let j = i
    while (j < m && currentMatched[j] === undefined) j += 1
    const r = j - i
    const leftMatched = i > 0 ? currentMatched[i - 1] : undefined
    const rightMatched = j < m ? currentMatched[j] : undefined
    const L = leftMatched === undefined ? -1 : leftMatched
    const R = rightMatched === undefined ? n : rightMatched
    const k = R - L - 1

    if (r === k) {
      // Pair in order, keep every separator.
      if (L >= 0 && i > 0) between[i - 1] = gaps[L + 1]
      for (let offset = 0; offset < r; offset += 1) {
        if (offset > 0) {
          const currIdx = i + offset
          between[currIdx - 1] = gaps[L + 1 + offset]
        }
      }
      if (R < n && j < m) between[j - 1] = gaps[R]
    } else {
      // Keep outside separators, blank lines inside the run.
      if (r > 0) {
        if (L >= 0 && i > 0) between[i - 1] = gaps[L + 1]
        for (let offset = 1; offset < r; offset += 1) {
          between[i + offset - 1] = "\n\n"
        }
        if (R < n && j < m) between[j - 1] = gaps[R]
      } else if (L >= 0 && R < n && i > 0 && i < m) {
        // Empty run between two neighbors: one blank line.
        between[i - 1] = "\n\n"
      }
    }
    i = j
  }

  const prefix = gaps[0] || ""
  const suffix = gaps[n] || ""

  let result = buildResult(prefix, blockStrings, between, suffix)

  // If the joined document would be misread as front matter, write the first
  // rule as ***.
  const misread =
    !state.hasFrontMatter &&
    currentNodes.length > 0 &&
    currentNodes[0].type === "horizontalRule" &&
    detectFrontMatter(result) !== null
  if (misread) {
    blockStrings[0] = "***"
    result = buildResult(prefix, blockStrings, between, suffix)
  }

  // Rule 4: reparse and repair boundaries with one blank line when needed.
  for (let attempt = 0; attempt < Math.max(12, m + 2); attempt += 1) {
    const reparsed = rawParse(result, {roundtrip: false})
    const parsedNodes = reparsed.blocks.map((block) => block.node)
    if (normalMatchesListMerge(currentNodes, parsedNodes)) break

    if (between.length === 0) break
    const a = normalizeDocNodes(currentNodes)
    const b = normalizeDocNodes(parsedNodes)
    let mismatch = 0
    while (
      mismatch < a.length &&
      mismatch < b.length &&
      JSON.stringify(a[mismatch]) === JSON.stringify(b[mismatch])
    ) {
      mismatch += 1
    }
    let boundary = mismatch > 0 ? mismatch - 1 : 0
    if (boundary >= between.length) boundary = between.length - 1
    if (between[boundary] === "\n\n") {
      // Try the neighboring boundary if this one is already a blank line.
      if (boundary + 1 < between.length) boundary += 1
      else if (boundary - 1 >= 0) boundary -= 1
      else break
      if (between[boundary] === "\n\n") break
    }
    between[boundary] = "\n\n"
    result = buildResult(prefix, blockStrings, between, suffix)
    if (
      !state.hasFrontMatter &&
      currentNodes.length > 0 &&
      currentNodes[0].type === "horizontalRule" &&
      detectFrontMatter(result) !== null
    ) {
      blockStrings[0] = "***"
      result = buildResult(prefix, blockStrings, between, suffix)
    }
  }

  return result
}

// ---------------------------------------------------------------------------
// Public API

export function openMarkdown(source) {
  const originalSource = typeof source === "string" ? source : ""
  const lf = originalSource.replace(/\r\n/g, "\n")
  const parsed = rawParse(lf, {roundtrip: true})
  const hasFrontMatter = parsed.blocks.length > 0 && parsed.blocks[0].token.type === "frontMatter"

  const docNodes = parsed.blocks.map((block) => block.node)
  const doc = {type: "doc"}
  if (docNodes.length > 0) doc.content = docNodes

  const originalNormalized = normalizeDocNodes(docNodes)
  const state = {
    originalSource,
    lf,
    blocks: parsed.blocks,
    gaps: parsed.gaps,
    hasFrontMatter,
    originalNormalized,
  }

  function serialize(nextDoc) {
    let rawDoc = nextDoc
    if (rawDoc && typeof rawDoc.toJSON === "function") rawDoc = rawDoc.toJSON()
    let nextNodes
    if (Array.isArray(rawDoc)) {
      nextNodes = rawDoc
    } else if (rawDoc && rawDoc.type === "doc") {
      nextNodes = Array.isArray(rawDoc.content) ? rawDoc.content : []
    } else if (rawDoc && rawDoc.type) {
      nextNodes = [rawDoc]
    } else {
      nextNodes = []
    }

    // Empty top-level paragraphs are not written.
    nextNodes = nextNodes.filter((node) => !isBlankParagraph(node))

    // Rule: content cannot be inserted above front matter. Move it first.
    if (hasFrontMatter) {
      const fmSource = parsed.blocks[0].source
      const fmIndex = nextNodes.findIndex(
        (node) =>
          node &&
          node.type === "sourceBlock" &&
          ((node.attrs && node.attrs.source) || "") === fmSource
      )
      if (fmIndex > 0) {
        const fmNode = nextNodes[fmIndex]
        nextNodes = [fmNode, ...nextNodes.filter((_, idx) => idx !== fmIndex)]
      }
    }

    const currentNormalized = normalizeDocNodes(nextNodes)

    // Undo to the loaded state returns the exact original string.
    if (JSON.stringify(currentNormalized) === JSON.stringify(originalNormalized)) {
      return originalSource
    }

    // Source was empty or whitespace only.
    if (parsed.blocks.length === 0) {
      if (nextNodes.length === 0) return ""
      const strings = nextNodes.map((node) => serializeBlockTop(node))
      let result = strings.join("\n\n") + "\n"
      if (nextNodes[0].type === "horizontalRule" && detectFrontMatter(result)) {
        strings[0] = "***"
        result = strings.join("\n\n") + "\n"
      }
      return result
    }

    // Every block deleted.
    if (nextNodes.length === 0) return ""

    const pairs = lcsMatch(originalNormalized, currentNormalized)
    const matchOrig = new Array(nextNodes.length).fill(undefined)
    for (const [origIdx, currIdx] of pairs) {
      matchOrig[currIdx] = origIdx
    }
    state.matchOrig = matchOrig
    state.matchOrigReordered = matchOrig

    return joinBlocks(state, nextNodes)
  }

  const blocks = parsed.blocks.map((block) => ({
    source: block.source,
    editable: block.editable,
    reason: block.editable ? null : block.reason || "protected",
  }))

  return {
    doc,
    blocks,
    serialize,
  }
}

export default {openMarkdown, linkPolicy}
