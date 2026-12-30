// bun --no-install test test/factory_harness_ui/local_search/cli.test.mjs -t '<test name>'
import { expect, test } from "bun:test"
import { fileURLToPath } from "node:url"

const cli = fileURLToPath(new URL("../../../priv/local_search/engine/client/cli.mjs", import.meta.url))
const workspace = "11111111-1111-4111-8111-111111111111"
const embedding = { model: "BAAI/bge-small-en-v1.5", dimensions: 384, instruction_version: "bge-small-v1" }

async function invoke(server, args, extra = {}) {
  const process = Bun.spawn([Bun.which("bun"), "--no-env-file", "--no-install", cli, ...args], {
    env: {
      PATHGUIDED_SEARCH_URL: "http://127.0.0.1:" + server.port,
      PATHGUIDED_SEARCH_LOCAL_WORKSPACE: workspace,
      PATHGUIDED_SEARCH_TOKEN: "reader-token",
      ...extra,
    },
    stdout: "pipe",
  })
  return { status: await process.exited, value: await new Response(process.stdout).json() }
}

function receipt(id) {
  const corpus = { workspace_id: id, corpus_id: "code~example~main", repo_id: "example",
    corpus_kind: "code", checkout_id: "main" }
  const state = { status: "ready", embedding, index_revision: "r2",
    source_revision: { kind: "digest", value: "c".repeat(64) }, indexed_at: "2026-01-01T00:00:00Z" }
  return {
    contract_version: 1, workspace_id: id, status: "ok", mode: "hybrid", limit: 5, embedding,
    degraded: { reason: "embedding_timeout", served_mode: "bm25" },
    corpus_freshness: [{ corpus, state, freshness: "unknown", worktree_id: null,
      worktree_overlay: "not_requested", overlay_state: null }],
    hits: [],
  }
}

test("the installed reader preserves degradation and rejects a different workspace receipt", async () => {
  let requested, owner = workspace
  const server = Bun.serve({ hostname: "127.0.0.1", port: 0, async fetch(request) {
    if (request.headers.get("authorization") !== "Bearer reader-token" ||
      new URL(request.url).pathname !== "/api/v1/workspaces/" + workspace + "/search") {
      return new Response(null, { status: 401 })
    }
    requested = await request.json()
    return Response.json(receipt(owner))
  } })
  try {
    const args = ["code_search", "--workspace", "local", "--repo-id", "example", "--query", "find behavior"]
    const result = await invoke(server, args)
    expect(result.status).toBe(0)
    expect(requested.selectors).toEqual([{ corpus_kind: "code", repo_id: "example" }])
    expect(result.value.served_mode).toBe("bm25")
    expect(result.value.degraded.reason).toBe("embedding_timeout")
    expect(result.value.corpus_freshness[0].state.source_revision.value).toBe("c".repeat(64))
    owner = "22222222-2222-4222-8222-222222222222"
    const denied = await invoke(server, args)
    expect(denied.status).toBe(1)
    expect(denied.value.reason).toBe("wrong-corpus")
    expect(denied.value.hits).toBeUndefined()
  } finally {
    server.stop(true)
  }
})

test("invalid scope, non-loopback and proxy configurations fail before sending queries", async () => {
  let calls = 0
  const server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch() { calls++; return new Response() } })
  try {
    const query = ["document_search", "--collection", "workspace_docs", "--query", "private phrases"]
    const results = [
      await invoke(server, ["code_search", "--query", "private phrases"]),
      await invoke(server, [...query, "--workspace", "different"]),
      await invoke(server, query, { HTTP_PROXY: "http://127.0.0.1:" + server.port }),
      await invoke(server, query, { PATHGUIDED_SEARCH_URL: "https://127.0.0.1:" + server.port }),
    ]
    expect(calls).toBe(0)
    for (const result of results) {
      expect(result.status).toBe(1)
      expect(JSON.stringify(result.value)).not.toMatch(/private phrases|reader-token/)
    }
  } finally {
    server.stop(true)
  }
})
