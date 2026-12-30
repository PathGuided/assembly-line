// Read-only entry point for the local planning tools. The supplied workspace
// label is never used as authority. Only the app issues a workspace + token.
import { connect } from "./transport.mjs"
import contract from "../contracts/v1/contract.json" with { type: "json" }
import { pathMatchesPrefix } from "../contracts/v1/validate.mjs"

function parse([command, ...args]) {
  const supported = ["workspace", "query", "repo-id", "collection", "mode", "limit", "path-prefix", "doc-kind"]
  const options = {}
  for (let i = 0; i < args.length; i += 2) {
    const name = args[i].slice(2), value = args[i + 1]
    if (!args[i].startsWith("--") || !supported.includes(name) || Object.hasOwn(options, name) || !value) {
      throw new Error("invalid-request")
    }
    options[name] = value
  }
  const { query, mode = "hybrid", workspace = "local" } = options
  const limit = Number(options.limit ?? contract.limits.default_hits)
  if (workspace !== "local" || !query?.trim() || Buffer.byteLength(query) > contract.limits.max_query_utf8_bytes) {
    throw new Error("invalid-request")
  }

  let selector
  const collection = options.collection, repo = options["repo-id"]
  if (command === "code_search" && !collection || command === "document_search" && collection === "architecture") {
    if (!repo || options["doc-kind"]) throw new Error("invalid-request")
    selector = { corpus_kind: collection ?? "code", repo_id: repo }
  } else if (command === "document_search" && !repo) {
    selector = { corpus_kind: "workspace_docs" }
    if (collection === "workspace_docs") {
      if (options["doc-kind"]) selector.doc_kind = options["doc-kind"]
    } else if (["research", "plans", "specs"].includes(collection) && !options["doc-kind"]) {
      selector.doc_kind = contract.policy.doc_kind_by_root[collection]
    } else {
      throw new Error("invalid-request")
    }
  } else {
    throw new Error("invalid-request")
  }
  if (options["path-prefix"]) selector.path_prefix = options["path-prefix"]
  return { contract_version: 1, query, mode, limit, selectors: [selector], ...(mode === "hybrid" ? { degraded_ok: true } : {}) }
}

export async function search(args) {
  const request = parse(args)
  const workspace = process.env.PATHGUIDED_SEARCH_LOCAL_WORKSPACE
  const response = await connect(workspace).search(request)
  const [selector] = request.selectors
  const { corpus_kind, repo_id, doc_kind, path_prefix } = selector
  const expected = repo_id ? [corpus_kind, repo_id, "main"].join("~") : "workspace_docs"
  const [view] = response.corpus_freshness
  if (response.workspace_id !== workspace || response.mode !== request.mode || response.limit !== request.limit
    || response.corpus_freshness.length !== 1 || view.corpus.workspace_id !== workspace
    || view.corpus.corpus_id !== expected || response.hits.length > request.limit
    || response.hits.some(hit => hit.corpus_id !== expected || (doc_kind && hit.doc_kind !== doc_kind)
      || (path_prefix && !pathMatchesPrefix(hit.path, path_prefix)))) {
    throw new Error("wrong-corpus")
  }
  return {
    ...response, command: args[0], schemaVersion: 1, freshness: view.freshness,
    served_mode: response.degraded?.served_mode ?? response.mode,
    degraded: response.degraded ?? false,
  }
}

if (import.meta.main) {
  try {
    console.log(JSON.stringify(await search(process.argv.slice(2))))
  } catch (error) {
    // Never reflect the query, credentials, source text or raw HTTP errors.
    const reason = /^(invalid-request|invalid-gateway|gateway-\d+|proxy-configured|wrong-corpus)$/.test(error.message)
      ? error.message : "search-unavailable"
    console.log(JSON.stringify({ status: "error", reason, message: "Inspect the checkout directly." }))
    process.exitCode = 1
  }
}
