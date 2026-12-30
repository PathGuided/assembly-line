import contract from "../contracts/v1/contract.json" with { type: "json" }
import { validate, validateUpsert } from "../contracts/v1/validate.mjs"

const workspace = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const corpus = /^(?:workspace_docs|(?:code|architecture)~[a-z0-9][a-z0-9-]{0,63}~main)$/

export function connect(workspaceId, corpusId = null) {
  const origin = process.env.PATHGUIDED_SEARCH_URL
  const token = process.env.PATHGUIDED_SEARCH_TOKEN
  if (!token || !/^http:\/\/127\.0\.0\.1:[0-9]{1,5}$/.test(origin)
    || !workspace.test(workspaceId) || (corpusId !== null && !corpus.test(corpusId))) {
    throw new Error("invalid-gateway")
  }
  // Neither a proxy nor a redirect may see repository content or a bearer.
  if (Object.entries(process.env).some(([key, value]) => value && /^(https?|all)_proxy$/i.test(key))) {
    throw new Error("proxy-configured")
  }
  const prefix = origin + contract.prefixes.public.replace(":workspace_id", workspaceId)
  async function request(operation, body) {
    const { method, suffix } = contract.operations[operation]
    if (method === "POST") {
      const check = operation === "post_corpus_chunks_upsert"
        ? validateUpsert(operation, body, corpusId.split("~")[0]) : validate(operation, "request", body)
      if (!check.ok) throw new Error("invalid-request")
    }
    const data = body && JSON.stringify(body)
    if (data && Buffer.byteLength(data) > contract.limits.max_request_bytes) throw new Error("payload-too-large")
    const response = await fetch(prefix + suffix.replace(":corpus_id", corpusId), {
      method, redirect: "error", signal: AbortSignal.timeout(corpusId ? 45_000 : 10_000),
      headers: { authorization: "Bearer " + token, accept: "application/json", "content-type": "application/json" },
      body: data,
    }).catch(() => { throw new Error("transport-failed") })
    if (!response.ok) {
      await response.body?.cancel()
      throw new Error("gateway-" + response.status)
    }
    let size = 0
    const chunks = []
    for await (const chunk of response.body) {
      size += chunk.length
      if (size > 16 * 1024 * 1024) throw new Error("response-too-large")
      chunks.push(chunk)
    }
    const value = JSON.parse(Buffer.concat(chunks).toString("utf8"))
    if (!validate(operation, "response", value).ok) throw new Error("invalid-response")
    if (corpusId && (value.corpus.workspace_id !== workspaceId || value.corpus.corpus_id !== corpusId)) {
      throw new Error("wrong-corpus")
    }
    return value
  }
  return corpusId ? {
    readManifest: () => request("get_corpus_manifest"),
    upsert: body => request("post_corpus_chunks_upsert", body),
    remove: body => request("post_corpus_chunks_delete", body),
    checkpoint: body => request("post_corpus_checkpoint", body),
  } : { search: body => request("post_public_search", body) }
}
