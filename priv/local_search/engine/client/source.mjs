// Repository files use Linguist's programming-language table. Markdown passes
// the same path, size and encoding checks but skips generated-code heuristics.
import { createHash } from "node:crypto"
import { constants } from "node:fs"
import { lstat, open } from "node:fs/promises"
import { join } from "node:path"
import { isSafePortablePath } from "../contracts/v1/validate.mjs"
import contract from "../contracts/v1/contract.json" with { type: "json" }
import languages from "./languages.json" with { type: "json" }

// File coverage is independent of the wire limit. Retain the first MiB,
// but validate and hash the whole file for freshness and agent line checks.
const indexLimit = 1 << 20
const scanLimit = 16 << 20
const privateNames = new Set([".gnupg", ".aws", ".kube", ".git-credentials", ".docker",
  "id_dsa", "id_ecdsa", ".htpasswd", ".pgpass", ".vault-token", "pi-sessions"])
const generatedDirs = new Set(["node_modules", "_build", ".next", ".nuxt", ".gradle", "__pycache__"])
const filenames = new Set(languages.filenames)
const { secret_basenames, secret_extensions, excluded_segments } = contract.policy

function isSensitive(segment) {
  const name = segment.toLowerCase()
  return excluded_segments.includes(name) || privateNames.has(name) ||
    /^\.?(credentials?|secrets?|service[-_]account)([._-]|$)/.test(name) ||
    name.startsWith(".workspace-save-") || /\.(jks|keystore)$/.test(name) ||
    secret_extensions.some(ext => name.endsWith(ext)) ||
    secret_basenames.some(rule => rule.endsWith("*") ? name.startsWith(rule.slice(0, -1)) : name === rule)
}

// Prefer exact filenames, then the longest known suffix. Extensionless
// scripts without a recognized filename must start with a shebang.
function language(base) {
  if (filenames.has(base)) return "code"
  const parts = base.toLowerCase().split(".")
  for (let i = 1; i < parts.length; i++) {
    const suffix = "." + parts.slice(i).join(".")
    if (Object.hasOwn(languages.extensions, suffix)) return languages.extensions[suffix] ? "code" : null
  }
  return base.lastIndexOf(".") > 0 ? null : "script"
}

function generated(bytes) {
  const head = bytes.subarray(0, 2048).toString("utf8").toLowerCase()
  if (head.includes("@generated") || head.includes("auto-generated")
    || (head.includes("code generated") && head.includes("do not edit"))) return true
  if (bytes.length <= 4096) return false
  let lines = 0, long = 0
  for (let start = 0; start < bytes.length; lines++) {
    const lf = bytes.indexOf(10, start)
    const end = lf < 0 ? bytes.length : lf
    if (end - start > 1000) long += end - start
    start = end + 1
  }
  return bytes.length / lines > 300 || long * 2 > bytes.length
}

async function capture(root, parts, coverage) {
  const ancestors = []
  let path = root
  for (const part of parts) {
    const info = await lstat(path)
    if (!info.isDirectory()) return null
    ancestors.push({ path, info })
    path = join(path, part)
  }
  const before = await lstat(path)
  if (!before.isFile()) return null
  if (before.size > scanLimit) {
    coverage.oversized++
    return null
  }
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const opened = await handle.stat()
    if (!opened.isFile() || opened.ino !== before.ino || opened.dev !== before.dev ||
        opened.size !== before.size) throw new Error("source-raced")
    const bytes = Buffer.allocUnsafe(Math.min(opened.size, indexLimit))
    const digest = createHash("sha256")
    const decoder = new TextDecoder("utf-8", { fatal: true })
    let offset = 0, text = ""
    const tail = opened.size > indexLimit ? Buffer.allocUnsafe(65536) : null
    while (offset < opened.size) {
      const keep = offset < bytes.length
      const buffer = keep ? bytes.subarray(offset) : tail
      const { bytesRead } = await handle.read(buffer, 0, Math.min(buffer.length, opened.size - offset), null)
      if (!bytesRead) throw new Error("source-raced")
      const block = buffer.subarray(0, bytesRead)
      if (block.includes(0)) return null
      offset += bytesRead
      digest.update(block)
      try {
        // Stream across a split code point. A character crossing the limit
        // is completed by the next decode and stays outside the excerpt.
        const decoded = decoder.decode(block, { stream: offset < opened.size })
        if (keep) text += decoded
      } catch {
        return null
      }
    }
    const after = await lstat(path)
    if (after.size !== opened.size || after.ctimeMs !== opened.ctimeMs ||
        after.dev !== opened.dev || after.ino !== opened.ino) throw new Error("source-raced")
    for (const ancestor of ancestors) {
      const current = await lstat(ancestor.path)
      if (!current.isDirectory() || ancestor.info.dev !== current.dev || ancestor.info.ino !== current.ino) {
        throw new Error("source-raced")
      }
    }
    return { bytes, text, content_hash: digest.digest("hex"), size_bytes: opened.size,
      mtime_ms: Math.trunc(opened.mtimeMs) }
  } finally {
    await handle.close()
  }
}

export async function readSource({ root, file, path }, corpusKind, coverage = { oversized: 0 }) {
  if (!isSafePortablePath(file) || !isSafePortablePath(path)) return null
  const parts = file.split("/")
  if (parts.some(isSensitive) || parts.slice(0, -1).some(part => generatedDirs.has(part.toLowerCase()))) return null
  // Keep authored entry points, but skip the bundled library beside them.
  if (/\.(?:[cm]?js|css)$/i.test(file) &&
      (/\.min\./i.test(file) || (/(^|\/)vendor\//i.test(file) && !/\.entry\./i.test(file)))) return null
  const kind = corpusKind === "code" ? language(parts.at(-1)) : "markdown"
  if (!kind) return null
  let result
  try {
    result = await capture(root, parts, coverage)
  } catch (error) {
    if (error.code === "ENOENT") return null // A tracked working-tree deletion.
    throw error
  }
  if (!result) return null
  const { bytes, ...source } = result
  if (kind === "script" && bytes.toString("utf8", 0, 2) !== "#!") return null
  if (kind !== "markdown" && generated(bytes)) return null
  return { path, ...source, trimmed: source.size_bytes > indexLimit }
}
