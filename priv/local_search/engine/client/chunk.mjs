import { realpath } from "node:fs/promises"
import { relative, sep } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import contract from "../contracts/v1/contract.json" with { type: "json" }

const { max_mutation_chunks, max_request_bytes } = contract.limits
const encodedSize = value => Buffer.byteLength(JSON.stringify(value))
let parser

async function loadParser() {
  // Refuse a missing or incompatible install instead of accidentally resolving
  // a package from an ancestor of the local runtime.
  const root = await realpath(new URL("../node_modules/code-chunk/", import.meta.url))
  const entry = await realpath(fileURLToPath(import.meta.resolve("code-chunk")))
  if (relative(root, entry).startsWith(".." + sep)) throw new Error("parser-unavailable")
  const { chunk } = await import(pathToFileURL(entry).href)
  if (typeof chunk !== "function") throw new Error("parser-unavailable")
  return chunk
}

function passage(path, content, startLine, endLine, language, context) {
  // Bound only the embedding input. The lexical index retains all lines.
  const bytes = Buffer.from(context || "// " + path + "\n" + content)
  let end = Math.min(bytes.length, 65536)
  while ((bytes[end] & 0xc0) === 0x80) end--
  return { path, content, startLine, endLine, language, symbol: "", scope: "",
    contextualizedText: bytes.toString("utf8", 0, end) }
}

function windows(path, text, language) {
  const lines = text.split("\n"), chunks = []
  function add(start, end) {
    const content = lines.slice(start, end).join("\n")
    if (!content.trim()) return
    // A single generated line can exceed a whole mutation. Bound the JSON
    // payload and split at Unicode boundaries even within such a line.
    if (encodedSize(content) > max_request_bytes / 2) {
      if (end - start > 1) {
        const middle = Math.floor((start + end) / 2)
        add(start, middle)
        add(middle, end)
      } else {
        for (const piece of content.match(/.{1,32768}/gsu)) {
          if (piece.trim()) chunks.push(passage(path, piece, end, end, language))
        }
      }
    } else {
      chunks.push(passage(path, content, start + 1, end, language))
    }
  }
  for (let i = 0; i < lines.length; i += 50) add(i, Math.min(i + 60, lines.length))
  return chunks
}

export async function chunksFor(path, input) {
  const text = input.replace(/\r\n?/g, "\n")
  if (!text.trim()) return []
  const language = /\.tsx?$/i.test(path) ? "typescript" : /\.(?:jsx?|cjs|mjs)$/i.test(path) ? "javascript" : ""
  let chunks
  if (language) {
    const parse = await (parser ??= loadParser())
    try {
      const nodes = await parse(path, text, { contextMode: "full", siblingDetail: "signatures" })
      chunks = nodes.map(node => {
        const names = node.context?.scope?.map(scope => scope.name) ?? []
        return {
          ...passage(path, node.text, node.lineRange.start + 1, node.lineRange.end + 1, language, node.contextualizedText),
          symbol: names.at(-1) ?? "", scope: names.slice(0, -1).join("."),
        }
      })
    } catch {
      // In-progress edits can be unparsable. Fall back to line windows.
    }
  }
  if (!chunks?.length) chunks = windows(path, text, language)

  // Large nested scopes can repeat the same context hundreds of times.
  // Merge adjacent spans when that fits one upload, otherwise stream parts.
  const fits = rows => rows.length <= max_mutation_chunks && encodedSize(rows) <= max_request_bytes - 16384
  if (!fits(chunks)) {
    const lines = text.split("\n")
    for (let n = Math.ceil(chunks.length / max_mutation_chunks); ; n *= 2) {
      const merged = []
      for (let i = 0; i < chunks.length; i += n) {
        const group = chunks.slice(i, i + n)
        const first = Math.min(...group.map(c => c.startLine))
        const last = Math.max(...group.map(c => c.endLine))
        merged.push(passage(path, lines.slice(first - 1, last).join("\n"), first, last, language))
      }
      if (fits(merged)) { chunks = merged; break }
      if (merged.length === 1) { chunks = windows(path, text, language); break }
    }
  }
  return chunks.map((chunk, chunkIndex) => ({ ...chunk, chunkIndex }))
}
