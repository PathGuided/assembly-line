// bun --no-install test test/factory_harness_ui/local_search/planner_search.test.mjs -t 'scoped CLI'
import { expect, test } from "bun:test"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

test("MCP passes a literal query and freshness through the scoped CLI without leaking provider settings", async () => {
  const root = mkdtempSync(join(tmpdir(), "local search "))
  try {
    const cli = join(root, "cli.mjs")
    writeFileSync(cli, `
      const env = process.env
      if (env.OPENROUTER_API_KEY || env.HTTPS_PROXY || env.SEARCH_AUTH_SECRET
        || env.PATHGUIDED_SEARCH_TOKEN !== "reader") process.exit(1)
      console.log(JSON.stringify({ hits: [], corpus_freshness: [{ freshness: "stale" }], args: process.argv.slice(2) }))
    `)
    const query = 'lookup "$HOME" --repo-id another'
    const input = [
      { id: 1, method: "tools/list" },
      { id: 2, method: "tools/call", params: { name: "local_search", arguments: { collection: "architecture", query } } },
      { id: 3, method: "tools/call", params: { name: "publish", arguments: {} } },
    ]
    const adapter = join(import.meta.dir, "../../../priv/planner_search.mjs")
    const child = Bun.spawn([process.execPath, "--no-env-file", "--no-install", adapter, "--mcp"], {
      env: {
        FACTORY_SEARCH_CLI: cli, FACTORY_SEARCH_BUN: process.execPath, FACTORY_SEARCH_REPO: "selected",
        PATHGUIDED_SEARCH_URL: "http://127.0.0.1:4123", PATHGUIDED_SEARCH_TOKEN: "reader",
        PATHGUIDED_SEARCH_LOCAL_WORKSPACE: "22222222-2222-2222-2222-222222222222",
        OPENROUTER_API_KEY: "provider", SEARCH_AUTH_SECRET: "publisher", HTTPS_PROXY: "proxy",
      },
      stdin: new Blob(input.map(request => JSON.stringify({ jsonrpc: "2.0", ...request }) + "\n")),
      stdout: "pipe",
    })
    const lines = (await child.stdout.text()).trim().split("\n").map(line => JSON.parse(line).result)
    expect(await child.exited).toBe(0)
    expect(lines[0].tools.map(tool => tool.name)).toEqual(["local_search"])
    const result = JSON.parse(lines[1].content[0].text)
    expect(result.args).toEqual(["document_search", "--workspace", "local", "--collection", "architecture",
      "--repo-id", "selected", "--query", query])
    expect(result.corpus_freshness).toEqual([{ freshness: "stale" }])
    expect(lines[2].isError).toBe(true)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
