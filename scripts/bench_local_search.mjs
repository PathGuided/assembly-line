// From the UI checkout, after exporting the local reader environment:
// bun --no-env-file scripts/bench_local_search.mjs [--repo assembly-line] [--mode hybrid] [--repeat-spacing 1]
// Use a freshly started search server for cold query vectors. Hybrid runs first;
// vector runs reuse those embeddings. Keep this answer key outside the indexed
// snapshots. Each question targets one specific file in the first five chunks.
import { parseArgs } from "node:util"

const questions = {
  "assembly-line": [
    ["symbol", "resolve_loopback_port", "lib/factory_harness_ui/runtime_config.ex"],
    ["symbol", "reconcile_orphaned_runs", "lib/factory_harness_ui/runtime/reconciler.ex"],
    ["concept", "Where do interactive searches jump ahead of background embedding work?", "lib/factory_harness_ui/search/embedder.ex"],
    ["concept", "What keeps progress chatter and linked Markdown files out of the thread index?", "lib/factory_harness_ui/search/indexer.ex"],
    ["concept", "How can the model picker keep working if a planner CLI hangs during refresh?", "lib/factory_harness_ui/model_catalog.ex"],
    ["concept", "How are keyword hits and semantic neighbors combined into one ranked list?", "lib/factory_harness_ui/search.ex"],
    ["flow", "When a thread changes several times during indexing, what schedules a second pass?", "lib/factory_harness_ui/search/indexer.ex"],
    ["flow", "Where does the design asset request check that its thread belongs to this workspace before resolving a file?", "lib/factory_harness_ui_web/controllers/design_asset_controller.ex"],
    ["flow", "After a detached builder reconnects, where do we tail the event log and save the last sequence?", "lib/factory_harness_ui/runtime/run_server.ex"],
    ["docs", "Which restart flags let me preview a Modulator bundle refresh without rebuilding?", "analysis/README.md"],
  ],
}

const { values } = parseArgs({ options: {
  repo: { type: "string", multiple: true }, mode: { type: "string" }, "repeat-spacing": { type: "string", default: "0" },
} })
const modes = ["hybrid", "vector", "bm25"]
const origin = process.env.PATHGUIDED_SEARCH_URL
const workspace = process.env.PATHGUIDED_SEARCH_LOCAL_WORKSPACE
const token = process.env.PATHGUIDED_SEARCH_TOKEN
const snapshots = new Map()

async function search(repo, mode, [bucket, query, expected]) {
  const kind = expected.startsWith("analysis/") ? "architecture"
    : expected.startsWith("research/") ? "workspace_docs" : "code"
  const selector = kind === "workspace_docs" ? { corpus_kind: kind } : { corpus_kind: kind, repo_id: repo }
  const corpus = kind === "workspace_docs" ? kind : [kind, repo, "main"].join("~")
  // Distinct raw LRU keys with the same BGE tokens for an under-load repeat.
  const input = query + " ".repeat(Number(values["repeat-spacing"]))
  const body = JSON.stringify({ contract_version: 1, selectors: [selector], query: input, mode, limit: 5,
    ...(mode === "hybrid" ? { degraded_ok: true } : {}) })
  const start = performance.now()
  const response = await fetch(origin + "/api/v1/workspaces/" + workspace + "/search", {
    method: "POST", redirect: "error", signal: AbortSignal.timeout(40_000),
    headers: { "Content-Type": "application/json", Authorization: "Bearer " + token }, body,
  })
  if (!response.ok) throw new Error(corpus + " returned HTTP " + response.status + " for " + mode)
  const result = await response.json()
  const ms = Math.round((performance.now() - start) * 100) / 100

  // Reject any response from a different embedding stack.
  const view = result.corpus_freshness?.[0]
  if (response.headers.get("x-search-embedding-model") !== "BAAI/bge-small-en-v1.5"
    || response.headers.get("x-search-embedding-dimensions") !== "384"
    || response.headers.get("x-search-embedding-instruction-version") !== "bge-small-v1"
    || result.status !== "ok" || result.workspace_id !== workspace || result.mode !== mode
    || result.degraded || (result.served_mode && result.served_mode !== mode)
    || result.corpus_freshness?.length !== 1 || view?.corpus?.corpus_id !== corpus
    || view.state?.status !== "ready" || !view.state.index_revision || !view.state.source_revision
    || !Array.isArray(result.hits) || result.hits.length > 5
    || result.hits.some(hit => hit.corpus_id !== corpus || !hit.path)) {
    throw new Error("Invalid, incomplete or degraded local response for " + corpus + " (" + mode + ")")
  }
  const revision = view.state.index_revision
  if (snapshots.has(corpus) && snapshots.get(corpus).index !== revision) {
    throw new Error(corpus + " changed during evaluation. Retry after indexing completes.")
  }
  snapshots.set(corpus, { index: revision, source: view.state.source_revision })
  const paths = result.hits.map(hit => hit.path)
  return { repo, bucket, query, expected, paths, rank: paths.indexOf(expected) + 1 || null, ms }
}

function summarize(rows) {
  const times = rows.map(row => row.ms).sort((a, b) => a - b)
  const percentile = p => times[Math.ceil(p * times.length) - 1]
  const hits = rows.filter(row => row.rank !== null)
  return {
    queries: rows.length,
    hits: hits.length,
    recall_at_5: Number((hits.length / rows.length).toFixed(4)),
    mrr_at_5: Number((hits.reduce((sum, row) => sum + 1 / row.rank, 0) / rows.length).toFixed(4)),
    p50_ms: percentile(0.5), p95_ms: percentile(0.95),
  }
}

function grouped(rows, field) {
  return Object.fromEntries([...new Set(rows.map(row => row[field]))].map(value =>
    [value, summarize(rows.filter(row => row[field] === value))]))
}

async function main() {
  if (!/^[0-9]$/.test(values["repeat-spacing"])) throw new Error("--repeat-spacing must be 0 through 9")
  if (Object.entries(process.env).some(([key, value]) => /^(https?|all)_proxy$/i.test(key) && value)) {
    throw new Error("Unset proxy variables for the local benchmark.")
  }
  if (values.repo?.some(repo => !Object.hasOwn(questions, repo))) throw new Error("Unknown --repo")
  if (values.mode !== undefined && !modes.includes(values.mode)) throw new Error("Unknown --mode")
  if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(origin) || !/^[a-f0-9-]{36}$/.test(workspace) || !token) {
    throw new Error("Export the loopback reader environment before running this benchmark.")
  }

  const summary = {}
  const results = {}
  for (const mode of values.mode ? [values.mode] : modes) {
    const rows = []
    for (const [repo, cases] of Object.entries(questions)) {
      if (!values.repo || values.repo.includes(repo)) {
        for (const question of cases) rows.push(await search(repo, mode, question))
      }
    }
    summary[mode] = summarize(rows)
    results[mode] = { by_repo: grouped(rows, "repo"), by_bucket: grouped(rows, "bucket"), rows }
  }
  console.log(JSON.stringify({ summary, snapshots: Object.fromEntries(snapshots), results }, null, 2))
}

main().catch(error => {
  console.error("Local search benchmark failed.", error.message)
  process.exitCode = 1
})
