// Per-step adapter for Claude and Codex (stdio MCP), Pi (extension), and
// Antigravity (one shell command). All three use the installed local reader.
import { execFile } from "node:child_process"
import { dirname, isAbsolute } from "node:path"
import { createInterface } from "node:readline"
import { promisify } from "node:util"

const run = promisify(execFile)
const name = "local_search"
const description = "Search this checkout's code, architecture, or workspace documents. Verify hits against the working tree."
const collections = ["code", "architecture", "workspace_docs"]
const inputSchema = {
  type: "object",
  properties: {
    collection: { type: "string", enum: collections },
    query: { type: "string", minLength: 1, maxLength: 8192 },
  },
  required: ["collection", "query"],
  additionalProperties: false,
}

async function search(input, signal) {
  const { query, collection } = input ?? {}
  if (!collections.includes(collection) || typeof query !== "string" || !query.trim()
    || Buffer.byteLength(query) > 8192 || query.includes("\0")) {
    return failure("Supply a collection and a non-empty query of at most 8192 bytes.")
  }

  const { FACTORY_SEARCH_BUN: bun, FACTORY_SEARCH_CLI: cli, FACTORY_SEARCH_REPO: repo,
    PATHGUIDED_SEARCH_LOCAL_WORKSPACE, PATHGUIDED_SEARCH_URL, PATHGUIDED_SEARCH_TOKEN } = process.env
  const unavailable = () => failure("Local search is unavailable. Inspect the checkout directly.")
  if (!isAbsolute(bun ?? "") || !isAbsolute(cli ?? "") || !repo || !PATHGUIDED_SEARCH_LOCAL_WORKSPACE
    || !/^http:\/\/127\.0\.0\.1:\d+$/.test(PATHGUIDED_SEARCH_URL) || !PATHGUIDED_SEARCH_TOKEN) {
    return unavailable()
  }

  const args = ["--no-install", "--no-env-file", "--config=/dev/null", cli,
    collection === "code" ? "code_search" : "document_search", "--workspace", "local"]
  if (collection !== "code") args.push("--collection", collection)
  if (collection !== "workspace_docs") args.push("--repo-id", repo)
  try {
    // Keep provider keys, proxy settings and project configuration out of the CLI.
    const { stdout } = await run(bun, [...args, "--query", query], {
      cwd: dirname(cli), signal, timeout: 15_000, maxBuffer: 256 * 1024,
      env: { PATHGUIDED_SEARCH_LOCAL_WORKSPACE, PATHGUIDED_SEARCH_URL, PATHGUIDED_SEARCH_TOKEN },
    })
    const result = JSON.parse(stdout)
    if (!Array.isArray(result.hits) || !result.corpus_freshness) return unavailable()
    return { content: [{ type: "text", text: JSON.stringify(result) }] }
  } catch {
    // execFile errors include argv and untrusted output. Never log them.
    return unavailable()
  }
}

function failure(text) {
  return { isError: true, content: [{ type: "text", text }] }
}

export default function register(pi) {
  pi.registerTool({
    name, label: "Local search", description, parameters: inputSchema,
    async execute(_id, input, signal) {
      const result = await search(input, signal)
      if (result.isError) throw new Error(result.content[0].text)
      return { ...result, details: {} }
    },
  })
}

async function serve() {
  for await (const line of createInterface({ input: process.stdin })) {
    let request
    try {
      request = JSON.parse(line)
    } catch {
      console.log(JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Invalid JSON" } }))
      continue
    }
    if (request?.id == null) continue // Notifications need no reply.
    const response = { jsonrpc: "2.0", id: request.id }
    switch (request.method) {
      case "initialize":
        response.result = {
          protocolVersion: request.params?.protocolVersion ?? "2025-11-25",
          capabilities: { tools: {} },
          serverInfo: { name: "factory_local", version: "1.0.0" },
        }
        break
      case "ping":
        response.result = {}
        break
      case "tools/list":
        response.result = { tools: [{ name, description, inputSchema, annotations: { readOnlyHint: true, openWorldHint: false } }] }
        break
      case "tools/call":
        response.result = request.params?.name === name
          ? await search(request.params.arguments)
          : failure("Unknown tool")
        break
      default:
        response.error = { code: -32601, message: "Unknown method" }
    }
    console.log(JSON.stringify(response))
  }
}

if (import.meta.main) {
  const [, , collection, query] = process.argv
  if (collection === "--mcp") {
    await serve()
  } else {
    const result = await search({ collection, query })
    console.log(result.content[0].text)
    if (result.isError) process.exitCode = 1
  }
}
