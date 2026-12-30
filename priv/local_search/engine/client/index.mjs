// One supervised pass over one local corpus.
import { execFileSync } from "node:child_process"
import { createHash } from "node:crypto"
import { lstatSync, readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { readSource } from "./source.mjs"
import { chunksFor } from "./chunk.mjs"
import { connect } from "./transport.mjs"
import { publish } from "./publish.mjs"
import contract from "../contracts/v1/contract.json" with { type: "json" }

function git(root, args) {
  const env = { ...process.env, GIT_TERMINAL_PROMPT: "0", GIT_NO_LAZY_FETCH: "1" }
  for (const key of Object.keys(env)) {
    if (key.startsWith("PATHGUIDED_SEARCH_") || /^GIT_(DIR|WORK_TREE|INDEX_FILE|COMMON_DIR|CONFIG.*)$/.test(key)) delete env[key]
  }
  return execFileSync("git", ["--no-optional-locks", "-c", "core.fsmonitor=false",
    "-c", "core.hooksPath=/dev/null", "-C", root, ...args],
    { encoding: "utf8", env, timeout: 15000, maxBuffer: 16 << 20, stdio: ["ignore", "pipe", "ignore"] })
}

function stat(path) {
  return lstatSync(path, { bigint: true, throwIfNoEntry: false })
}

// Status alone misses successive edits to an already dirty path. Include its
// nanosecond timestamps, and the staged blob IDs from porcelain v2.
function inspectRepo(root) {
  // Never fall through to a parent repository when a mount or worktree
  // disappears. An unreadable checkout is not an empty desired manifest.
  const checkout = stat(root)
  const gitEntry = stat(join(root, ".git"))
  if (!checkout?.isDirectory() || !(gitEntry?.isFile() || gitEntry?.isDirectory())) {
    throw new Error("checkout-unavailable")
  }
  const hash = createHash("sha256")
  const status = git(root, ["status", "--porcelain=v2", "-z", "--branch", "--no-ahead-behind", "--no-renames", "-uall"])
  hash.update(root).update(status)
  let dirty = false
  for (const line of status.split("\0")) {
    if (!line || line.startsWith("#")) continue
    dirty = true
    const path = line.replace(/^(?:1 (?:\S+ ){7}|u (?:\S+ ){9}|\? )/, "")
    const info = stat(join(root, path))
    if (info) hash.update(String(info.mtimeNs)).update(String(info.ctimeNs)).update(String(info.size))
  }
  return {
    identity: String(checkout.dev) + "/" + String(checkout.ino),
    sha: status.match(/^# branch\.oid ([0-9a-f]{40})\0/)?.[1] ?? null,
    dirty, digest: hash.digest("hex"),
  }
}

function* threadSpecs(root) {
  if (!root || !stat(root)?.isDirectory()) return
  for (const dir of readdirSync(root, { withFileTypes: true })) {
    if (!dir.isDirectory()) continue
    const folder = join(dir.name, "spec")
    if (!stat(join(root, folder))?.isDirectory()) continue
    for (const file of readdirSync(join(root, folder), { withFileTypes: true })) {
      if (file.isFile() && /\.md$/i.test(file.name)) yield join(folder, file.name)
    }
  }
}

export function snapshot(job, cache = new Map()) {
  const hash = createHash("sha256")
  const identities = []
  let revision = {}
  for (const [alias, root] of Object.entries(job.repositories)) {
    if (!cache.has(root)) cache.set(root, inspectRepo(root))
    const { identity, sha, dirty, digest } = cache.get(root)
    hash.update(alias).update(digest)
    identities.push(identity)
    revision = { sha, dirty }
  }
  if (job.kind === "architecture" && job.publication) {
    hash.update(job.publication)
    // A mixed checkout and published default-branch view has no single Git SHA.
    revision = {}
  }
  if (job.kind === "workspace_docs") {
    for (const file of threadSpecs(job.threads)) {
      const info = stat(join(job.threads, file))
      hash.update(file).update(String(info.mtimeNs)).update(String(info.ctimeNs))
    }
    revision = {}
  }
  return { fingerprint: hash.digest("hex"), ...revision, identities }
}

// Preserve the v1 path restrictions. The repository alias makes workspace
// documents unambiguous even when several projects use the same filename.
function* candidates(job) {
  for (const [alias, root] of Object.entries(job.repositories)) {
    const ignored = new Set(git(root, ["ls-files", "--cached", "--ignored", "--exclude-standard", "-z"]).split("\0"))
    const paths = git(root, ["ls-files", "--cached", "--others", "--exclude-standard", "-z"])
    for (const file of paths.split("\0")) {
      if (!file || ignored.has(file)) continue
      if (job.kind === "code") {
        yield { file, root, path: file }
      } else if (job.kind === "architecture" && /^(?:arch|architecture|readme|(?:docs|\.?specops)\/.+)\.md$/i.test(file)) {
        yield { file, root, path: "analysis/" + file }
      } else if (job.kind === "workspace_docs" && /^(?:specs|research|plans)\/.+\.[mM][dD]$/.test(file)) {
        yield { file, root, path: file.replace("/", "/" + alias + "/") }
      }
    }
  }
  if (job.kind === "architecture" && job.publication) {
    const root = job.publication
    if (!stat(root)?.isDirectory() || !stat(join(root, "analysis"))?.isDirectory()) throw new Error("publication-unavailable")
    yield { root, file: "index.md", path: "analysis/components/index.md", published: true }
    for (const name of readdirSync(join(root, "analysis")).sort()) {
      if (!/^[a-z0-9-]+\.md$/.test(name)) throw new Error("invalid-publication")
      yield { root, file: "analysis/" + name, path: "analysis/components/" + name, published: true }
    }
  }
  if (job.kind === "workspace_docs") {
    for (const file of threadSpecs(job.threads)) {
      yield { file, root: job.threads, path: "specs/threads/" + file }
    }
  }
}

export async function buildView(job, manifest, coverage = { trimmed: 0, oversized: 0 }) {
  const desired = new Map()
  if (job.kind === "workspace_docs" && job.threads && !stat(job.threads)?.isDirectory()
    && Object.keys(manifest.files).some(path => path.startsWith("specs/threads/"))) {
    throw new Error("threads-unavailable")
  }
  // Bound concurrent descriptor reads. Keep AST work serial and stable even
  // when reads complete out of order.
  async function* captured() {
    let batch = []
    for (const candidate of candidates(job)) {
      batch.push(readSource(candidate, job.kind, coverage).then(source => {
        if (!source && candidate.published) throw new Error("publication-unavailable")
        return source
      }))
      if (batch.length === 16) {
        yield* await Promise.all(batch)
        batch = []
      }
    }
    yield* await Promise.all(batch)
  }

  let total = 0
  for await (const source of captured()) {
    if (!source) continue
    const { path, text, mtime_ms, size_bytes, content_hash } = source
    total += Buffer.byteLength(text)
    if (total > (256 << 20) || desired.size >= 50000) throw new Error("budget-exceeded")
    if (source.trimmed) coverage.trimmed++
    const previous = manifest.files[path]
    if (previous?.content_hash === content_hash && (job.phase === "keyword" || !previous.pending_embedding)) {
      desired.set(path, previous)
      continue
    }
    const chunks = await chunksFor(path, text)
    if (chunks.length === 0) continue
    if (job.kind === "architecture" && path.startsWith("analysis/components/")) {
      const title = text.match(/^# ([^\r\n]{1,100})/)?.[1]
      if (title) for (const chunk of chunks) chunk.symbol = title
    }
    const doc_kind = job.kind === "workspace_docs" ? contract.policy.doc_kind_by_root[path.split("/")[0]] : null
    desired.set(path, { content_hash, size_bytes, mtime_ms, chunks, doc_kind })
  }
  return desired
}

// One Git observation per checkout when several corpora share a poll.
export function checkPoll(job) {
  const cache = new Map()
  const revision = snapshot(job, cache)
  if (revision.fingerprint !== job.previous) return { revision }
  const unchanged = []
  for (const check of job.checks ?? []) {
    try {
      if (snapshot(check, cache).fingerprint === check.previous) unchanged.push(check.corpusId)
    } catch {
      // Leave inaccessible checkouts queued for their own error telemetry.
    }
  }
  return { unchanged }
}

export async function reconcile(job, revision, transport, progress) {
  const manifest = await transport.readManifest()
  const start = performance.now()
  const coverage = { trimmed: 0, oversized: 0 }
  const view = await buildView(job, manifest, coverage)
  const chunkMs = Math.round(performance.now() - start)
  const after = snapshot(job)
  if (after.identities.some((id, i) => id !== revision.identities[i])) throw new Error("checkout-replaced")

  // Keep the captured bytes through retries, even if editing continues during
  // a long cold run. A moving tree gets a digest and one fresh poll. Only a
  // stable, clean checkout can assert a Git revision.
  const stable = after.fingerprint === revision.fingerprint
  let chunkCount = 0
  for (const row of view.values()) chunkCount += row.chunk_count ?? row.chunks.length
  const publishStart = performance.now()
  const source = stable && revision.sha && !revision.dirty ? { kind: "git", value: revision.sha } : null
  const result = await publish(transport, manifest, view, source, progress, job.phase)
  if (result.yielded) return result
  return {
    fingerprint: stable ? revision.fingerprint : null,
    sha: revision.sha, dirty: stable ? revision.dirty : true,
    ...result, ...coverage, chunk_count: chunkCount, chunk_ms: chunkMs,
    publish_ms: Math.round(performance.now() - publishStart),
  }
}

function onBattery() {
  try {
    if (process.platform === "darwin") {
      const report = execFileSync("/usr/bin/pmset", ["-g", "batt"], {
        encoding: "utf8", env: { LANG: "C" }, timeout: 1000, stdio: ["ignore", "pipe", "ignore"],
      })
      return report.includes("Battery Power")
    }
    if (process.platform === "linux") {
      const root = "/sys/class/power_supply"
      return readdirSync(root).some(name => {
        const path = join(root, name, "status")
        return stat(path) && readFileSync(path, "utf8").trim() === "Discharging"
      })
    }
  } catch {
    // Desktops and containers may have no battery or power status provider.
  }
  return false
}

async function run(job) {
  let yieldRequested = false
  if (job.phase === "semantic") process.stdin.on("data", () => { yieldRequested = true })
  const poll = checkPoll(job)
  if (poll.unchanged) return poll
  if (job.phase === "semantic" && job.keywordFingerprint && job.keywordFingerprint !== poll.revision.fingerprint) {
    return { yielded: true }
  }
  console.log(JSON.stringify({ running: true }))
  let lastBatch, lastCheck, battery
  return reconcile(job, poll.revision, connect(job.workspaceId, job.corpusId), async (completed, total) => {
    console.log(JSON.stringify({ progress: true, completed, total }))
    if (job.phase !== "semantic" || completed === total) return
    if (yieldRequested) return false
    const now = performance.now()
    if (!completed || now - lastCheck >= 15_000) {
      // Give a changing checkout a fresh keyword pass rather than blocking
      // its edits until the entire repository has been embedded.
      if (completed && snapshot(job).fingerprint !== poll.revision.fingerprint) return false
      battery = onBattery()
      lastCheck = now
    }
    // On battery, leave an idle interval between batches roughly equal
    // to time spent embedding, capped so the foreground stays responsive.
    if (completed && battery) await Bun.sleep(Math.min(2000, now - lastBatch))
    lastBatch = performance.now()
  })
}

if (import.meta.main) {
  // Closing the owning Port also cancels long writes on supervisor shutdown.
  process.stdin.on("end", () => process.exit(1)).resume()
  try {
    console.log(JSON.stringify(await run(JSON.parse(process.argv[2]))))
    process.exit(0)
  } catch (error) {
    // Never echo source bytes, credentials or full command lines into telemetry.
    const safe = [
      "checkout-unavailable", "checkout-replaced", "threads-unavailable", "source-raced",
      "budget-exceeded", "parser-unavailable", "file-too-large", "manifest-mismatch",
      "checkpoint-failed", "invalid-gateway", "proxy-configured", "transport-failed",
      "invalid-request", "invalid-response", "payload-too-large", "response-too-large", "wrong-corpus",
    ]
    const known = safe.includes(error.message) || /^gateway-[1-5][0-9]{2}$/.test(error.message)
    console.log(JSON.stringify({ error: known ? error.message : "worker-failed" }))
    process.exit(1)
  }
}
