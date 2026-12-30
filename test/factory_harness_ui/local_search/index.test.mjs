// bun --no-install test test/factory_harness_ui/local_search/index.test.mjs -t '<test name>'
import { expect, test } from "bun:test"
import { createHash } from "node:crypto"
import { execFileSync } from "node:child_process"
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { buildView, checkPoll, reconcile, snapshot } from "../../../priv/local_search/engine/client/index.mjs"

async function checkout(check) {
  const root = mkdtempSync(join(tmpdir(), "search-checkout-"))
  const git = (...args) => execFileSync("git", ["-C", root, ...args])
  const write = (path, text) => {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  try {
    git("init", "-q")
    await check({ root, git, write, repositories: { example: root } })
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

test("repeated dirty edits and deletion change only the affected manifest rows", () =>
  checkout(async ({ root, git, write, repositories }) => {
    const job = { kind: "code", repositories }
    write("unchanged.ex", "defmodule Stable do\nend")
    write("removed.ex", "defmodule Removed do\nend")
    write("app.ex", "defmodule App do\nend")
    git("add", ".")
    write("app.ex", "defmodule One do\nend")
    const first = snapshot(job)
    expect(first.dirty).toBe(true)
    const initial = await buildView(job, { files: {} })
    const files = Object.fromEntries([...initial].map(([path, { chunks, ...row }]) =>
      [path, { ...row, chunk_count: chunks.length }]))

    write("app.ex", "defmodule Two do\nend")
    utimesSync(join(root, "app.ex"), 1, 1)
    expect(snapshot(job).fingerprint).not.toBe(first.fingerprint)
    rmSync(join(root, "removed.ex"))
    const changed = await buildView(job, { files })
    expect(changed.has("removed.ex")).toBe(false)
    expect(changed.get("app.ex").chunks[0].content).toContain("Two")
    expect(changed.get("unchanged.ex")).toEqual(files["unchanged.ex"])
  }))

test("working tree policy excludes ignored, secret, session and symlink paths", () =>
  checkout(async ({ root, git, write, repositories }) => {
    write(".gitignore", "ignored.ex\ntracked.ex\n")
    write("tracked.ex", "ignored after staging")
    git("add", "-f", "tracked.ex")
    write("ignored.ex", "ignored")
    write(".env.ex", "secret")
    write("credentials.json/copied.ts", "secret")
    write("pi-sessions/skip.ts", "excluded")
    write("secrets.ex", "private")
    write("node_modules/dependency/index.ex", "dependency")
    write("client.min.js", "minified")
    write("assets/vendor/editor.mjs", "compiled vendor code")
    write("source.ex", "defmodule Example do\nend")
    symlinkSync("source.ex", join(root, "linked.ex"))
    const view = await buildView({ kind: "code", repositories }, { files: {} })
    expect([...view.keys()]).toEqual(["source.ex"])
  }))

test("architecture and workspace markdown use separate v1 paths", () =>
  checkout(async ({ root, write, repositories }) => {
    write("arch.md", "# Architecture")
    write("architecture.md", "# Architecture reference")
    write("docs/guide.md", "# Guide")
    write("plans/launch.md", "# Launch")
    write("threads/example/spec/spec.md", "# Spec")
    const architecture = await buildView({ kind: "architecture", repositories }, { files: {} })
    const job = { kind: "workspace_docs", threads: join(root, "threads"), repositories }
    const docs = await buildView(job, { files: {} })
    expect([...architecture.keys()].sort()).toEqual(["analysis/arch.md", "analysis/architecture.md", "analysis/docs/guide.md"])
    expect([...docs.keys()].sort()).toEqual(["plans/example/launch.md", "specs/threads/example/spec/spec.md"])
    const previous = snapshot(job)
    write("threads/example/spec/proposal.md", "# Proposal")
    expect(snapshot(job).fingerprint).not.toBe(previous.fingerprint)
  }))

test("workspace documents require lowercase roots but accept uppercase Markdown extensions", () =>
  checkout(async ({ write, repositories }) => {
    write("Plans/launch.md", "# Outside the document contract")
    write("research/launch.MD", "# Launch")
    const docs = await buildView({ kind: "workspace_docs", repositories }, { files: {} })
    expect([...docs.keys()]).toEqual(["research/example/launch.MD"])
    expect(docs.get("research/example/launch.MD").doc_kind).toBe("research")
  }))

test("large Markdown keeps a UTF-8 prefix but validates and identifies the whole file", () =>
  checkout(async ({ write, repositories }) => {
    const job = { kind: "workspace_docs", repositories }
    const prefix = "firstword " + "a".repeat((1 << 20) - 1 - "firstword ".length)
    const text = prefix + "文 omittedword"
    write("plans/partial.md", text)
    write("plans/binary.md", prefix + "文\0")
    write("plans/malformed.md", Buffer.concat([Buffer.from(text), Buffer.from([255])]))
    write("plans/huge.md", "x".repeat((16 << 20) + 1))
    write("plans/normal.md", "ordinary")
    const coverage = { trimmed: 0, oversized: 0 }
    const view = await buildView(job, { files: {} }, coverage)
    expect(coverage).toEqual({ trimmed: 1, oversized: 1 })
    expect([...view.keys()].sort()).toEqual(["plans/example/normal.md", "plans/example/partial.md"])
    const file = view.get("plans/example/partial.md")
    expect(file.chunks.map(chunk => chunk.content).join("") === prefix).toBe(true)
    expect(file.size_bytes).toBe(Buffer.byteLength(text))
    expect(file.content_hash).toBe(createHash("sha256").update(text).digest("hex"))
  }))

test("large contexts preserve full lexical text within the embedding byte limit", () =>
  checkout(async ({ write, repositories }) => {
    const text = ("文".repeat(800) + "\n").repeat(48)
    write("docs/long.md", text)
    const view = await buildView({ kind: "architecture", repositories }, { files: {} })
    const [chunk] = view.get("analysis/docs/long.md").chunks
    expect(chunk.content.trim()).toBe(text.trim())
    expect(Buffer.byteLength(chunk.contextualizedText)).toBeLessThanOrEqual(65536)
    expect(chunk.contextualizedText).not.toContain("\ufffd")
  }))

test("cold capture tolerates edits and converges on the next pass, including deletes", () =>
  checkout(async ({ root, write, repositories }) => {
    const job = { kind: "code", repositories }
    const manifest = { files: {}, incomplete_files: {}, state: { index_revision: null } }
    let latest
    const transport = {
      readManifest: async () => manifest,
      checkpoint: async body => ({ state: { status: "ready", source_revision: body.source_revision } }),
      async remove({ files }) {
        for (const { path } of files) delete manifest.files[path]
      },
      async upsert({ files }) {
        for (const { path, content_hash, size_bytes, mtime_ms, chunks } of files) {
          manifest.files[path] = { content_hash, size_bytes, mtime_ms, chunk_count: chunks.length }
          if (!latest) write("app.ex", "defmodule Latest do\nend")
          latest = chunks[0].content
        }
      },
    }

    const before = snapshot(job)
    write("app.ex", "defmodule Captured do\nend")
    const first = await reconcile(job, before, transport)
    expect(first.source_revision.kind).toBe("digest")
    expect(first.fingerprint).toBeNull()
    expect(latest).toContain("Captured")

    const second = await reconcile(job, snapshot(job), transport)
    expect(latest).toContain("Latest")
    expect(checkPoll({ ...job, previous: second.fingerprint })).toEqual({ unchanged: [] })

    rmSync(join(root, "app.ex"))
    const deleted = await reconcile(job, snapshot(job), transport)
    expect(deleted.delete_files).toBe(1)
    expect(manifest.files).toEqual({})
  }))

test("idle polls skip only unchanged corpora and never accept a missing checkout as empty", () =>
  checkout(async ({ root, repositories, write }) => {
    const job = { kind: "code", repositories }
    const docs = { kind: "workspace_docs", corpusId: "workspace_docs", repositories, threads: join(root, "threads") }
    write(".gitignore", "threads/")
    const previous = snapshot(job).fingerprint
    const checks = [
      { ...job, kind: "architecture", corpusId: "architecture~example~main", previous },
      { ...docs, previous: snapshot(docs).fingerprint },
    ]
    write("threads/topic/spec/spec.md", "# New plan")
    const poll = checkPoll({ ...job, previous, checks })
    expect(poll.unchanged).toEqual(["architecture~example~main"])
    rmSync(join(root, ".git"), { recursive: true })
    expect(() => snapshot(job)).toThrow("checkout-unavailable")
  }))

test("the packaged parser emits symbol context and resumes at the first missing file", () =>
  checkout(async ({ write, repositories }) => {
    const job = { kind: "code", repositories }
    write("app.ts", "class Example {\n  ready() { return true }\n}")
    for (let i = 0; i < 35; i++) write("module" + i + ".ex", "defmodule M" + i + " do\nend")
    const manifest = { files: {}, state: { index_revision: null } }
    const written = [], progress = []
    let interrupted = true
    const transport = {
      readManifest: async () => manifest,
      async upsert({ files }) {
        for (const { path, content_hash, size_bytes, mtime_ms, chunks } of files) {
          written.push(path)
          if (path === "app.ts") expect(chunks[0].symbol).toBe("Example")
          manifest.files[path] = { content_hash, size_bytes, mtime_ms, chunk_count: chunks.length }
        }
        if (interrupted) throw new Error("interrupted")
      },
      checkpoint: async body => ({ state: { status: "ready", source_revision: body.source_revision } }),
    }

    await expect(reconcile(job, snapshot(job), transport)).rejects.toThrow("interrupted")
    const committed = written.length
    expect(committed).toBeGreaterThan(0)
    expect(committed).toBeLessThan(36)
    interrupted = false
    const result = await reconcile(job, snapshot(job), transport, (done, total) => progress.push([done, total]))
    expect(result.upsert_files).toBe(36 - committed)
    expect(result.chunk_count).toBe(36)
    expect(written.length).toBe(36)
    expect(new Set(written).size).toBe(36)
    expect(progress[0]).toEqual([0, 36 - committed])
    expect(progress.at(-1)).toEqual([36 - committed, 36 - committed])
  }))

test("keyword checkpoints resume interrupted vector work without embedding completed files again", () =>
  checkout(async ({ write, repositories }) => {
    const keyword = { kind: "code", repositories, phase: "keyword" }
    const semantic = { ...keyword, phase: "semantic" }
    for (let i = 0; i < 40; i++) write("file" + i + ".ex", "defmodule Example" + i + " do\nend")
    const manifest = { files: {}, state: { index_revision: null } }
    const embedded = []
    const transport = {
      readManifest: async () => manifest,
      async upsert({ files, keyword_only }) {
        for (const { path, content_hash, if_content_hash, size_bytes, mtime_ms, chunks } of files) {
          expect(if_content_hash).toBe(manifest.files[path]?.content_hash ?? null)
          if (!keyword_only) embedded.push(path)
          manifest.files[path] = {
            content_hash, size_bytes, mtime_ms, chunk_count: chunks.length, pending_embedding: keyword_only,
          }
        }
      },
      async checkpoint({ source_revision }) {
        const keyword_only = Object.values(manifest.files).some(row => row.pending_embedding)
        return { state: { status: "ready", keyword_only, source_revision } }
      },
    }
    const revision = snapshot(keyword)
    const first = await reconcile(keyword, revision, transport)
    expect(first.keyword_only).toBe(true)
    expect(first.upsert_files).toBe(40)
    expect(embedded).toEqual([])

    const interrupted = await reconcile(semantic, revision, transport, done => done === 0)
    expect(interrupted.yielded).toBe(true)
    expect(embedded.length).toBeGreaterThan(0)
    expect(embedded.length).toBeLessThan(40)

    const retry = await reconcile(keyword, revision, transport)
    expect(retry.keyword_only).toBe(true)
    expect(retry.upsert_files).toBe(0)
    const done = await reconcile(semantic, revision, transport)
    expect(done.keyword_only).toBe(false)
    expect(done.source_revision).toEqual(first.source_revision)
    expect(embedded.length).toBe(40)
    expect(new Set(embedded).size).toBe(40)

    write("file7.ex", "defmodule Edited do\nend")
    embedded.length = 0
    const changed = snapshot(keyword)
    expect((await reconcile(keyword, changed, transport)).upsert_files).toBe(1)
    expect(embedded).toEqual([])
    expect((await reconcile(semantic, changed, transport)).keyword_only).toBe(false)
    expect(embedded).toEqual(["file7.ex"])
  }))
