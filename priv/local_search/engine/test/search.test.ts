import { afterEach, expect, test } from 'bun:test';
import { Database } from 'bun:sqlite';
import { createHash, createHmac } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startSearchService } from '../src/main';
import { chunkTableName } from '../src/storage/chunks';
import { LOCAL_EMBEDDING } from '../src/embedding/profile';
import { LocalHttpEmbeddingProvider } from '../src/embedding/local-provider';
import { loadServiceConfig } from '../src/config';
import { chunksFor } from '../client/chunk.mjs';
import { buildView, snapshot } from '../client/index.mjs';
import { execFileSync } from 'node:child_process';

const roots: string[] = [];
afterEach(() => {
  for (const path of roots.splice(0)) rmSync(path, { recursive: true, force: true });
});

const WORKSPACE = '11111111-1111-4111-8111-111111111111';
const CODE_ALPHA = 'code~alpha~main';
const CODE_BETA = 'code~beta~main';
const NOW = 1_700_000_000;
const AUTH_SECRET = 'search-test-auth-secret-that-is-at-least-32-bytes';
const AUTH_KEY = Buffer.from(AUTH_SECRET, 'utf8');

function disposableRoot(prefix: string): string {
  const root = mkdtempSync(join(tmpdir(), prefix));
  roots.push(root);
  return root;
}

function sha256(value: string | Uint8Array): string {
  return createHash('sha256').update(value).digest('hex');
}

function viewDigest(entries: Array<[string, string]>): string {
  const sorted = entries
    .slice()
    .sort((left, right) => Buffer.compare(Buffer.from(left[0], 'utf8'), Buffer.from(right[0], 'utf8')));
  return createHash('sha256')
    .update(Buffer.from(sorted.map(([path, hash]) => `${path}\t${hash}\n`).join(''), 'utf8'))
    .digest('hex');
}

function baseManifestPath(workspace: string, corpus: string): string {
  return `/internal/search/v1/workspaces/${workspace}/corpora/${corpus}/manifest`;
}

function baseUpsertPath(workspace: string, corpus: string): string {
  return `/internal/search/v1/workspaces/${workspace}/corpora/${corpus}/chunks:upsert`;
}

function baseCheckpointPath(workspace: string, corpus: string): string {
  return `/internal/search/v1/workspaces/${workspace}/corpora/${corpus}/checkpoint`;
}

function corpusSearchPath(workspace: string, corpus: string): string {
  return `/internal/search/v1/workspaces/${workspace}/corpora/${corpus}/search`;
}

interface WireResult {
  status: number;
  json: any;
}

async function send(service: { port: number }, input: {
  method: string;
  path: string;
  workspace?: string;
  scope: string;
  body?: unknown;
  clock: () => number;
}): Promise<WireResult> {
  const bytes = input.body === undefined
    ? Buffer.alloc(0)
    : Buffer.from(JSON.stringify(input.body), 'utf8');

  const claims = Buffer.from(JSON.stringify({
    workspace_id: input.workspace ?? WORKSPACE, scope: input.scope, exp: Math.floor(input.clock()) + 60,
  })).toString('base64url');
  const signature = createHmac('sha256', AUTH_KEY)
    .update(['v1', claims, input.method, input.path, sha256(bytes)].join('\n')).digest('base64url');
  const response = await fetch(`http://127.0.0.1:${service.port}${input.path}`, {
    method: input.method,
    headers: {
      'X-Search-Auth': `v1.${claims}.${signature}`,
      ...(input.method === 'GET' ? {} : { 'Content-Type': 'application/json' }),
    },
    body: input.method === 'GET' ? undefined : bytes,
  });
  return { status: response.status, json: await response.json() };
}

function chunk(
  path: string,
  chunkIndex: number,
  content: string,
  overrides: { contextualizedText?: string; startLine?: number; endLine?: number } = {},
): any {
  const startLine = overrides.startLine ?? 1;
  const endLine = overrides.endLine ?? Math.max(1, content.split('\n').length);
  return {
    content,
    contextualizedText: overrides.contextualizedText ?? content,
    path,
    startLine,
    endLine,
    symbol: '',
    scope: '',
    language: 'typescript',
    chunkIndex,
  };
}

function fileReplace(
  path: string,
  content: string,
  ifContentHash: string | null,
  chunks: any[],
  docKind: string | null = null,
): any {
  return {
    path,
    if_content_hash: ifContentHash,
    content_hash: sha256(content),
    mtime_ms: 1_700_000_000_000,
    size_bytes: Buffer.byteLength(content, 'utf8'),
    doc_kind: docKind,
    chunks,
  };
}

function baseUpsertBody(files: any[]): any {
  return { contract_version: 1, embedding: LOCAL_EMBEDDING, files };
}

async function bootstrapBase(service: { port: number }, workspace: string, corpus: string, clock: () => number): Promise<WireResult> {
  return await send(service, {
    method: 'GET',
    path: baseManifestPath(workspace, corpus),
    workspace,
    scope: 'manifest',
    clock,
  });
}

async function upsertOnly(
  service: { port: number },
  input: { workspace?: string; corpus?: string; files: any[]; clock: () => number; keywordOnly?: boolean },
): Promise<WireResult> {
  return await send(service, {
    method: 'POST',
    path: baseUpsertPath(input.workspace ?? WORKSPACE, input.corpus ?? CODE_ALPHA),
    workspace: input.workspace ?? WORKSPACE,
    scope: 'base_write',
    body: { ...baseUpsertBody(input.files), keyword_only: input.keywordOnly },
    clock: input.clock,
  });
}

async function readyBase(
  service: { port: number },
  input: { workspace?: string; corpus?: string; files: any[]; clock: () => number; keywordOnly?: boolean },
): Promise<{ revision: string; manifest: Record<string, any>; digest: string }> {
  const workspace = input.workspace ?? WORKSPACE;
  const corpus = input.corpus ?? CODE_ALPHA;
  const before = await bootstrapBase(service, workspace, corpus, input.clock);
  expect(before.status).toBe(200);
  const upsert = await upsertOnly(service, {
    workspace,
    corpus,
    files: input.files,
    keywordOnly: input.keywordOnly,
    clock: input.clock,
  });
  expect(upsert.status).toBe(200);
  const manifest = { ...before.json.files };
  for (const file of input.files) manifest[file.path] = file;
  const digest = viewDigest(Object.keys(manifest).map((path) => [path, manifest[path].content_hash]));
  const checkpoint = await send(service, {
    method: 'POST',
    path: baseCheckpointPath(workspace, corpus),
    workspace,
    scope: 'base_write',
    body: {
      contract_version: 1,
      embedding: LOCAL_EMBEDDING,
      if_index_revision: upsert.json.state.index_revision,
      source_revision: { kind: 'digest', value: digest },
      view_digest: { algorithm: 'view_digest_v1', value: digest },
    },
    clock: input.clock,
  });
  expect(checkpoint.status).toBe(200);
  return { revision: checkpoint.json.state.index_revision, manifest, digest };
}

async function searchCorpus(
  service: { port: number },
  input: { corpus: string; body: unknown; clock: () => number; workspace?: string; scope?: string },
): Promise<WireResult> {
  return await send(service, {
    method: 'POST',
    path: corpusSearchPath(input.workspace ?? WORKSPACE, input.corpus),
    workspace: input.workspace ?? WORKSPACE,
    scope: input.scope ?? 'read',
    body: input.body,
    clock: input.clock,
  });
}

function baseSearchBody(input: {
  query: string;
  mode?: 'bm25' | 'vector' | 'hybrid';
}): object {
  return { contract_version: 1, ...input };
}

function workspaceDirectory(dataRoot: string, workspace: string): string {
  return join(dataRoot, 'workspaces', sha256(workspace));
}

function hitPaths(response: WireResult): string[] {
  return response.json.hits.map((hit: any) => hit.path);
}

function localFixture() {
  const root = disposableRoot('search-local-');
  const clock = () => NOW;
  const calls: unknown[] = [];
  let available = true;
  const embedder = Bun.serve({
    hostname: '127.0.0.1',
    port: 0,
    async fetch(req) {
      const body = await req.json() as { kind: string; inputs: string[] };
      calls.push({ token: req.headers.get('authorization'), ...body });
      if (!available) return new Response(null, { status: 503 });
      return Response.json({
        model: 'BAAI/bge-small-en-v1.5',
        dimensions: 384,
        embeddings: body.inputs.map(() => [1, ...Array(383).fill(0)]),
      });
    },
  });
  const env = {
    SEARCH_AUTH_SECRET: AUTH_SECRET,
    SEARCH_PORT: '0',
    SEARCH_DATA_ROOT: root,
    SEARCH_EMBEDDING_PROFILE: 'local-bge-small',
    SEARCH_LOCAL_EMBEDDING_URL: `http://localhost:${embedder.port}/internal/embeddings`,
    SEARCH_LOCAL_EMBEDDING_TOKEN: 'local-test',
  };
  const boot = () => startSearchService({ env, now: clock });
  return { boot, calls, clock, root, embedder, disable: () => { available = false; } };
}

// bun test test/search.test.ts -t 'local BGE publishes'
test('local BGE publishes, reopens and searches with a raw query', async () => {
  const { boot, calls, clock, root, embedder, disable } = localFixture();
  const content = 'export const needle = 1;';
  const path = 'src/needle.ts';
  const files = [fileReplace(path, content, null, [chunk(path, 0, content)])];
  try {
    const first = await boot();
    try {
      const health = await fetch(`http://127.0.0.1:${first.port}/health`);
      expect(health.headers.get('x-search-embedding-dimensions')).toBe('384');
      const denied = await send(first, {
        method: 'GET', path: baseManifestPath(WORKSPACE, CODE_ALPHA), scope: 'read', clock,
      });
      expect(denied.status).toBe(403);
      await readyBase(first, { files, clock });
    } finally {
      await first.close();
    }
    const service = await boot();
    try {
      const store = await service.storage.openExisting(WORKSPACE);
      expect(store?.cacheEntries()[0]).toMatchObject({
        dimensions: 384, instruction_version: 'bge-small-v1', vectorBytes: 1536,
      });
      await readyBase(service, { files, clock, corpus: CODE_BETA });
      const lookup = await send(service, {
        method: 'POST', path: `/internal/search/v1/workspaces/${WORKSPACE}/search`, scope: 'read', clock,
        body: { contract_version: 1, query: 'needle', mode: 'bm25', selections: [{ corpus_id: CODE_ALPHA }] },
      });
      expect(hitPaths(lookup)).toEqual([path]);
      const missing = await searchCorpus(service, {
        workspace: '22222222-2222-4222-8222-222222222222',
        corpus: CODE_ALPHA, clock, body: baseSearchBody({ query: 'needle', mode: 'hybrid' }),
      });
      expect(missing.status).toBe(404);
      for (const mode of ['bm25', 'vector', 'hybrid'] as const) {
        const result = await searchCorpus(service, {
          corpus: CODE_ALPHA, clock, body: baseSearchBody({ query: 'needle', mode }),
        });
        expect(result.status).toBe(200);
        expect(hitPaths(result)).toEqual([path]);
        expect(result.json.degraded).toBeUndefined();
        expect(result.json.embedding).toEqual(LOCAL_EMBEDDING);
      }
      expect(calls).toEqual([
        { token: 'Bearer local-test', kind: 'document', inputs: [content] },
        { token: 'Bearer local-test', kind: 'query', inputs: ['needle'] },
      ]);
      disable();
      const fallback = await searchCorpus(service, {
        corpus: CODE_ALPHA, clock,
        body: { ...baseSearchBody({ query: 'needle export', mode: 'hybrid' }), degraded_ok: true },
      });
      expect(fallback.json.degraded).toEqual({ reason: 'embedding_unavailable', served_mode: 'bm25' });
      expect(hitPaths(fallback)).toEqual([path]);
    } finally {
      await service.close();
    }
  } finally {
    await embedder.stop(true);
  }
});

// bun test test/search.test.ts -t 'component publication'
test('component publication changes search independently of the checkout and omits retired guides', async () => {
  const checkout = disposableRoot('arch-checkout-');
  execFileSync('git', ['init', '-q', checkout]);
  writeFileSync(join(checkout, 'README.md'), 'Overview');
  const publication = disposableRoot('arch-published-');
  mkdirSync(join(publication, 'analysis'));
  writeFileSync(join(publication, 'index.md'), 'Orders');
  writeFileSync(join(publication, 'targets.json'), 'private bookkeeping');
  const guide = 'analysis/components/checkout.md';
  writeFileSync(join(publication, 'analysis/checkout.md'),
    '# Checkout\n\nIdempotency keys prevent duplicate captures when the payment gateway times out.');
  const job = { kind: 'architecture', repositories: { alpha: checkout }, publication };
  const before = snapshot(job);
  const view = await buildView(job, { files: {} });
  expect([...view.keys()].sort()).toEqual(['analysis/README.md', guide, 'analysis/components/index.md']);
  const files = [...view].map(([path, row]) => ({ path, ...row, if_content_hash: null }));
  const { boot, clock, embedder } = localFixture();
  const corpus = 'architecture~alpha~main';
  try {
    const service = await boot();
    try {
      await readyBase(service, { corpus, files, clock, keywordOnly: true });
      const response = await searchCorpus(service, {
        corpus, clock, body: baseSearchBody({ query: 'duplicate captures', mode: 'bm25' }),
      });
      expect(hitPaths(response)).toEqual([guide]);
      expect(response.json.hits[0].symbol).toBe("Checkout");
    } finally {
      await service.close();
    }
  } finally {
    await embedder.stop(true);
  }
  const next = disposableRoot('arch-next-');
  mkdirSync(join(next, 'analysis'));
  writeFileSync(join(next, 'index.md'), 'New ownership');
  const after = { ...job, publication: next };
  expect(snapshot(after).fingerprint).not.toEqual(before.fingerprint);
  expect((await buildView(after, { files: {} })).has(guide)).toBe(false);
});

// bun test test/search.test.ts -t 'keyword search finds'
test('keyword search finds words beyond the embedding byte limit', async () => {
  const path = 'analysis/docs/guide.md';
  const corpus = 'architecture~alpha~main';
  const content = ('ordinary text '.repeat(110) + '\n').repeat(48) + 'nightingale';
  const chunks = await chunksFor(path, content);
  expect(chunks).toHaveLength(1);
  expect(chunks[0].contextualizedText).not.toContain('nightingale');
  const { boot, clock, embedder } = localFixture();
  try {
    const service = await boot();
    try {
      await readyBase(service, { corpus, files: [fileReplace(path, content, null, chunks)], clock });
      const result = await searchCorpus(service, {
        corpus, clock, body: baseSearchBody({ query: 'nightingale', mode: 'bm25' }),
      });
      expect(hitPaths(result)).toEqual([path]);
    } finally {
      await service.close();
    }
  } finally {
    await embedder.stop(true);
  }
});

// bun test test/search.test.ts -t 'supervised EOF'
test('supervised EOF exits during a stalled upsert and preserves only completed embedding batches', async () => {
  const root = disposableRoot('search-stalled-');
  const started = Promise.withResolvers<void>();
  const release = Promise.withResolvers<void>();
  const embedder = Bun.serve({
    hostname: '127.0.0.1', port: 0,
    async fetch(req) {
      const { inputs } = await req.json() as { inputs: string[] };
      if (inputs.length === 1) {
        started.resolve();
        await release.promise;
      }
      return Response.json({
        model: 'BAAI/bge-small-en-v1.5', dimensions: 384,
        embeddings: inputs.map(() => [1, ...Array(383).fill(0)]),
      });
    },
  });
  const child = Bun.spawn([process.execPath, '--no-install', '--no-env-file', join(import.meta.dir, '../src/main.ts')], {
    env: {
      SEARCH_AUTH_SECRET: AUTH_SECRET, SEARCH_PORT: '0', SEARCH_DATA_ROOT: root,
      SEARCH_EMBEDDING_PROFILE: 'local-bge-small',
      SEARCH_LOCAL_EMBEDDING_URL: embedder.url.href, SEARCH_LOCAL_EMBEDDING_TOKEN: 'test',
      SEARCH_SUPERVISED: '1', SEARCH_DRAIN_TIMEOUT_MS: '100',
    },
    stdin: 'pipe', stdout: 'pipe',
  });
  try {
    const first = await child.stdout.getReader().read();
    const port = Number(new TextDecoder().decode(first.value).match(/127\.0\.0\.1:(\d+)/)?.[1]);
    const clock = () => Date.now() / 1000;
    expect((await bootstrapBase({ port }, WORKSPACE, CODE_ALPHA, clock)).status).toBe(200);
    const path = 'src/index.ts';
    const chunks = Array.from({ length: 33 }, (_, i) => chunk(path, i, `const item${i} = ${i};`));
    const files = [fileReplace(path, chunks.map((c) => c.content).join('\n'), null, chunks)];
    const upload = upsertOnly({ port }, { clock, files }).catch(() => null);
    await Promise.race([started.promise, upload.then(() => { throw new Error('upsert ended early'); })]);
    child.stdin.end();
    expect(await Promise.race([child.exited, Bun.sleep(2_000).then(() => 'still running')])).toBe(1);
    const db = new Database(join(workspaceDirectory(root, WORKSPACE), 'catalog.sqlite'), { readonly: true });
    try {
      expect(db.query('SELECT COUNT(*) AS n FROM embedding_cache').get()).toEqual({ n: 32 });
      expect(db.query('SELECT status FROM corpora').get()).toEqual({ status: 'not_indexed' });
    } finally {
      db.close();
    }
  } finally {
    release.resolve();
    if (child.exitCode === null) child.kill();
    await child.exited;
    await embedder.stop(true);
  }
});

// bun test test/search.test.ts -t 'local checkpoint'
test('local checkpoint publishes optimized FTS coverage without adopting an unpublished tail', async () => {
  const { boot, clock, embedder } = localFixture();
  const file = (name: string) =>
    fileReplace(name, name, null, [chunk(name, 0, name)]);
  try {
    const service = await boot();
    try {
      const first = file('src/first.ts');
      const last = file('src/last.ts');
      await bootstrapBase(service, WORKSPACE, CODE_ALPHA, clock);
      expect((await upsertOnly(service, { clock, files: [first] })).status).toBe(200);
      const { digest } = await readyBase(service, { clock, files: [last] });
      const store = (await service.storage.openExisting(WORKSPACE))!;
      const version = store.checkpointVersion(CODE_ALPHA)!;
      expect(store.corpus(CODE_ALPHA)?.chunks_version).toBe(version);
      const table = await store.openPinnedTable(chunkTableName(CODE_ALPHA), version);
      const fts = (await table.listIndices()).find((index) => index.indexType === 'FTS');
      expect(fts?.numUnindexedRows).toBe(0);
      expect(fts?.numIndexedRows).toBe(2);

      await bootstrapBase(service, WORKSPACE, CODE_BETA, clock);
      for (const entry of [first, last]) {
        expect((await upsertOnly(service, { corpus: CODE_BETA, clock, files: [entry] })).status).toBe(200);
      }
      const before = store.corpus(CODE_BETA)!;
      const tail = await store.writeChunks({
        corpusId: CODE_BETA, deletePaths: [first.path], rows: [], tag: 'unpublished',
      });
      expect(tail).toBeGreaterThan(before.chunks_version!);
      const result = await send(service, {
        method: 'POST', path: baseCheckpointPath(WORKSPACE, CODE_BETA), scope: 'base_write', clock,
        body: {
          contract_version: 1, embedding: LOCAL_EMBEDDING,
          if_index_revision: before.index_revision, source_revision: { kind: 'digest', value: digest },
          view_digest: { algorithm: 'view_digest_v1', value: digest },
        },
      });
      expect(result.status).toBe(200);
      expect(store.checkpointVersion(CODE_BETA)).toBe(before.chunks_version);
    } finally {
      await service.close();
    }
  } finally {
    await embedder.stop(true);
  }
});

// bun test test/search.test.ts -t 'loopback configuration'
test('loopback configuration rejects remote sources and mismatched stores', async () => {
  const root = disposableRoot('search-config-');
  const env = {
    SEARCH_DATA_ROOT: root, SEARCH_AUTH_SECRET: AUTH_SECRET,
    SEARCH_LOCAL_EMBEDDING_TOKEN: 'test',
    SEARCH_LOCAL_EMBEDDING_URL: 'http://localhost:4000/internal/embeddings',
  };
  for (const invalid of [
    { SEARCH_HOST: '0.0.0.0' },
    { SEARCH_EMBEDDING_PROFILE: 'unknown' },
    { SEARCH_LOCAL_EMBEDDING_TOKEN: undefined },
    { SEARCH_LOCAL_EMBEDDING_URL: 'http://127.0.0.1@example.com/internal/embeddings' },
    { SEARCH_LOCAL_EMBEDDING_URL: 'http://localhost.example.com:4000' },
  ]) {
    expect(() => loadServiceConfig({ ...env, ...invalid })).toThrow();
  }
  writeFileSync(join(root, 'embedding-profile.json'), JSON.stringify({ ...LOCAL_EMBEDDING, dimensions: 1024 }));
  await expect(startSearchService({ env })).rejects.toThrow('workspace store');
});

// bun test test/search.test.ts -t 'local vectors'
test('local vectors must have 384 finite unit-length coordinates and redirects are refused', async () => {
  const responses = [
    [1, ...Array(1023).fill(0)],
    [2, ...Array(383).fill(0)],
    [1, null, ...Array(382).fill(0)],
  ];
  let requests = 0;
  const server = Bun.serve({
    hostname: '127.0.0.1',
    port: 0,
    fetch(req) {
      requests += 1;
      const row = responses.shift();
      if (!row) return Response.redirect(new URL('/different', req.url), 307);
      return Response.json({ model: 'BAAI/bge-small-en-v1.5', dimensions: 384, embeddings: [row] });
    },
  });
  try {
    const provider = new LocalHttpEmbeddingProvider({ url: server.url, token: 'test' });
    for (let i = 0; i < 3; i++) {
      await expect(provider.embedQuery('needle')).rejects.toThrow('embedding_provider_mismatch');
    }
    await expect(provider.embedQuery('needle')).rejects.toThrow('embedding_unavailable');
    expect(requests).toBe(4);
  } finally {
    await server.stop(true);
  }
});

// bun test test/search.test.ts -t 'keyword checkpoint'
test('keyword checkpoint survives a restart during embedding and serves until hybrid publication', async () => {
  const { boot, calls, clock, root, embedder } = localFixture();
  const files = ['router', 'customer'].map(name => {
    const path = 'src/' + name + '.ts';
    return fileReplace(path, name, null, [chunk(path, 0, name)]);
  });
  const [router, customer] = files.map(file => ({ ...file, if_content_hash: file.content_hash }));
  const lookup = (service: { port: number }) => searchCorpus(service, {
    corpus: CODE_ALPHA, clock, body: { ...baseSearchBody({ query: 'customer' }), degraded_ok: true },
  });
  try {
    const cold = await startSearchService({
      env: { SEARCH_AUTH_SECRET: AUTH_SECRET, SEARCH_DATA_ROOT: root }, now: clock,
    });
    try {
      await readyBase(cold, { files, clock, keywordOnly: true });
      const early = await lookup(cold);
      expect(hitPaths(early)).toEqual([customer.path]);
      expect(early.json.degraded).toEqual({ reason: 'embedding_unavailable', served_mode: 'bm25' });
      expect(early.json.corpus_freshness[0].state).toMatchObject({ status: 'ready', keyword_only: true });
    } finally {
      await cold.close();
    }

    const warming = await boot();
    try {
      const before = await bootstrapBase(warming, WORKSPACE, CODE_ALPHA, clock);
      expect(before.json.files[router.path].pending_embedding).toBe(true);
      const strict = await searchCorpus(warming, {
        corpus: CODE_ALPHA, clock, body: baseSearchBody({ query: 'customer', mode: 'vector' }),
      });
      expect(strict.json.error.reason).toBe('embedding_unavailable');
      expect(hitPaths(await lookup(warming))).toEqual([customer.path]);
      expect(calls).toHaveLength(0);

      await readyBase(warming, { files: [router], clock });
      const mixed = await bootstrapBase(warming, WORKSPACE, CODE_ALPHA, clock);
      expect(mixed.json.files[router.path].pending_embedding).toBeUndefined();
      expect(mixed.json.files[customer.path].pending_embedding).toBe(true);
      expect(mixed.json.state.keyword_only).toBe(true);
      expect((await upsertOnly(warming, { files: [customer], clock })).status).toBe(200);
    } finally {
      await warming.close();
    }

    const resumed = await boot();
    try {
      const partial = await lookup(resumed);
      expect(partial.json.corpus_freshness[0]).toMatchObject({
        freshness: 'partial', state: { status: 'updating', keyword_only: true },
      });
      expect(hitPaths(partial)).toEqual([customer.path]);
      expect(calls).toHaveLength(2);
      await readyBase(resumed, { files: [customer], clock });
      const full = await lookup(resumed);
      expect(full.json.corpus_freshness[0].state.keyword_only).toBeUndefined();
      expect(full.json.degraded).toBeUndefined();
      expect(hitPaths(full)).toContain(customer.path);
      expect(calls).toHaveLength(3);
    } finally {
      await resumed.close();
    }
  } finally {
    await embedder.stop(true);
  }
});

// bun test test/search.test.ts -t 'multipart keyword'
test('multipart keyword upload cannot mix unembedded and embedded parts', async () => {
  const { boot, calls, clock, embedder } = localFixture();
  const path = 'src/reducer.ts';
  const part = (index: number) => ({
    ...fileReplace(path, 'left\nright', null, [chunk(path, index, index ? 'right' : 'left')]),
    part: { index, count: 2 },
  });
  const service = await boot();
  try {
    await bootstrapBase(service, WORKSPACE, CODE_ALPHA, clock);
    const write = (index: number, keywordOnly: boolean) =>
      upsertOnly(service, { files: [part(index)], clock, keywordOnly });
    expect((await write(0, true)).status).toBe(200);
    expect((await write(1, false)).status).toBe(409);
    expect(calls).toHaveLength(0);
    expect((await write(0, false)).status).toBe(200);
    expect((await write(1, false)).status).toBe(200);
    const manifest = await bootstrapBase(service, WORKSPACE, CODE_ALPHA, clock);
    expect(manifest.json.files[path].pending_embedding).toBeUndefined();
    expect(calls).toHaveLength(2);
  } finally {
    await service.close();
    await embedder.stop(true);
  }
});
