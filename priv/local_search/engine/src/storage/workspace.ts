// Workspace-local native stores and publication/recovery primitives.
//
// Each verified workspace owns its own directory, SQLite WAL catalog and Lance
// directory. Corpus table names are derived from the portable corpus id; no
// caller path becomes a filesystem path. Published native versions are tagged
// before the catalog advances, and any unpublished native tail is restored away
// when a workspace reopens for writing.
import { createHash, randomBytes } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import * as lancedb from '@lancedb/lancedb';
import { Catalog, readCatalogWorkspaceId, type CorpusRow } from './catalog';
import { createChunkSchema, chunkTableName, type ChunkRow } from './chunks';
import { LOCAL_EMBEDDING } from '../embedding/profile';
import type { CorpusDescriptor } from './corpus';
export class WorkspaceCorruptError extends Error {
  constructor() {
    super('workspace store is corrupt or unavailable');
    this.name = 'WorkspaceCorruptError';
  }
}

interface LoggerLike {
  error(entry: Record<string, unknown>): void;
}

export interface WorkspaceStoreRegistryOptions {
  dataRoot: string;
  logger?: LoggerLike;
  /** Wall-clock milliseconds for version retention; a test seam. */
  clock?: () => number;
  /** Minimum row count before building an IVF_HNSW_SQ vector index; a test seam. */
  vectorIndexMinRows?: number;
}

export interface NativeWrite {
  corpusId: string;
  deletePaths: string[];
  rows: ChunkRow[];
  tag: string;
}

function sqlString(value: string): string {
  return `'${value.replaceAll("'", "''")}'`;
}

function pathPredicate(paths: readonly string[]): string {
  if (paths.length === 1) return `path = ${sqlString(paths[0])}`;
  return `path IN (${paths.map(sqlString).join(', ')})`;
}

export const NATIVE_LEXICAL_COLUMN = 'lexical_text';
export const NATIVE_VECTOR_COLUMN = 'vector';
export const VECTOR_INDEX_MIN_ROWS = 4_096;

/**
 * How long maintenance keeps a native version after it was written or after the
 * catalog stopped referencing it. A search holds a pinned version for one
 * request, which ingress cuts off at 30 seconds; five minutes leaves a wide
 * margin for slow reads and for skew between Lance's version timestamps and
 * this process's clock, while keeping only minutes of publication history.
 */
export const VERSION_RETENTION_GRACE_MS = 5 * 60_000;
const MAX_PINNED_TABLE_CACHE = 32;
// Amortize later local compactions over roughly four ordinary upserts.
const LOCAL_CHECKPOINT_PENDING_ROWS = 128;

// Build the lexical index once per table. Rebuilding it on every write cost
// time proportional to the whole table, so large corpora's upserts outran the
// request deadline. Lance searches rows the index does not cover yet with a
// flat scan, excludes deleted and replaced rows, and maintenance's optimize()
// merges new rows into the index.
async function ensureLexicalFtsIndex(table: lancedb.Table): Promise<void> {
  const indices = await table.listIndices();
  if (indices.some((index) => index.indexType === 'FTS' && index.columns.includes(NATIVE_LEXICAL_COLUMN))) {
    return;
  }
  await table.createIndex(NATIVE_LEXICAL_COLUMN, {
    config: lancedb.Index.fts(),
    replace: true,
    waitTimeoutSeconds: 30,
  });
}

function vectorIndexPartitions(rowCount: number): number {
  return Math.max(1, Math.min(rowCount, Math.max(2, Math.min(32, Math.floor(rowCount / 256)))));
}

// Build an IVF_HNSW_SQ vector index once a table reaches `minRows`. Below the
// threshold, Lance flat-scans the column quickly without index overhead. Once
// created, subsequent upserts skip rebuilding (Lance flat-scans unindexed delta
// rows alongside the index) and maintenance's optimize() merges new rows into
// the index.
async function ensureVectorIndex(table: lancedb.Table, minRows: number): Promise<void> {
  const indices = await table.listIndices();
  if (indices.some((index) => index.columns.includes(NATIVE_VECTOR_COLUMN))) {
    return;
  }
  const rowCount = await table.countRows();
  if (rowCount === 0 || rowCount < minRows) return;
  await table.createIndex(NATIVE_VECTOR_COLUMN, {
    config: lancedb.Index.hnswSq({
      distanceType: 'cosine',
      numPartitions: vectorIndexPartitions(rowCount),
      m: 20,
      efConstruction: 150,
    }),
    replace: true,
    waitTimeoutSeconds: 60,
  });
}

async function protect(table: lancedb.Table, tag: string, version: number): Promise<void> {
  const tags = await table.tags();
  let existing: number | null = null;
  try {
    existing = await tags.getVersion(tag);
  } catch {
    existing = null;
  }
  if (existing === version) return;
  if (existing !== null) throw new WorkspaceCorruptError();
  await tags.create(tag, version);
}

export class WorkspaceStore {
  readonly workspaceId: string;
  readonly directory: string;
  readonly lanceDirectory: string;
  private readonly catalog: Catalog;
  private readonly chunkSchema: lancedb.SchemaLike;
  private readonly logger?: LoggerLike;
  private readonly lanes = new Map<string, Promise<void>>();
  private readonly clock: () => number;
  private readonly vectorIndexMinRows: number;
  // Versions the catalog stopped referencing, kept in memory because every
  // reader that could still hold one runs in this process.
  private readonly retired = new Map<string, Array<{ version: number; at: number }>>();
  // Tables that have been optimized since their last write, commit or restore.
  // Idle maintenance skips these unless versions older than the grace window
  // are ready to be pruned.
  private readonly cleanTables = new Set<string>();
  // Bounded LRU cache of checked-out native table handles keyed by `${name}@${version}`.
  // Avoids repeating tableNames() + openTable() + listVersions() + checkout() on every search.
  private readonly pinnedTables = new Map<string, Promise<lancedb.Table>>();
  private connectionPromise: Promise<lancedb.Connection> | null = null;
  private recoveryPromise: Promise<void> | null = null;
  private unrecoverable = false;
  private closed = false;

  constructor(input: {
    workspaceId: string;
    directory: string;
    catalog: Catalog;
    logger?: LoggerLike;
    clock?: () => number;
    vectorIndexMinRows?: number;
  }) {
    this.workspaceId = input.workspaceId;
    this.directory = input.directory;
    this.lanceDirectory = join(input.directory, 'lance');
    this.catalog = input.catalog;
    this.chunkSchema = createChunkSchema(input.catalog.profile.dimensions);
    this.logger = input.logger;
    this.clock = input.clock ?? Date.now;
    this.vectorIndexMinRows = input.vectorIndexMinRows ?? VECTOR_INDEX_MIN_ROWS;
  }

  corpus(corpusId: string): CorpusRow | null {
    return this.catalog.getCorpus(corpusId);
  }

  listCorpora(): CorpusRow[] {
    return this.catalog.listCorpora();
  }

  checkpointVersion(corpusId: string): number | null {
    return this.catalog.getCorpus(corpusId)?.checkpoint_version ?? null;
  }

  ensureCorpus(descriptor: CorpusDescriptor, nowIso: string): CorpusRow {
    return this.catalog.ensureCorpus(descriptor, nowIso);
  }

  cacheEntries(): ReturnType<Catalog['cacheEntries']> {
    return this.catalog.cacheEntries();
  }

  getCacheEntry(key: string): ReturnType<Catalog['getCacheEntry']> {
    return this.catalog.getCacheEntry(key);
  }

  putCacheEntries(entries: Parameters<Catalog['putCacheEntries']>[0], nowIso: string): void {
    this.catalog.putCacheEntries(entries, nowIso);
  }

  deleteCacheEntry(key: string): void {
    this.catalog.deleteCacheEntry(key);
  }

  commitMutation(commit: Parameters<Catalog['commitMutation']>[0]): void {
    this.assertWritable();
    const corpusId = commit.descriptor.corpus_id;
    const previous = this.corpusReferences(corpusId);
    const tableName = chunkTableName(corpusId);
    this.catalog.commitMutation(commit);
    this.cleanTables.delete(tableName);
    this.retire(tableName, previous);
  }

  commitCheckpoint(commit: Parameters<Catalog['commitCheckpoint']>[0]): void {
    this.assertWritable();
    const corpusId = commit.descriptor.corpus_id;
    const previous = this.corpusReferences(corpusId);
    const tableName = chunkTableName(corpusId);
    this.catalog.commitCheckpoint(commit);
    this.cleanTables.delete(tableName);
    this.retire(tableName, previous);
  }

  /** Serializes all writes and lifecycle decisions for one corpus. */
  runExclusive<T>(key: string, work: () => Promise<T>): Promise<T> {
    if (this.unrecoverable) return Promise.reject(new WorkspaceCorruptError());
    const previous = this.lanes.get(key) ?? Promise.resolve();
    const run = previous.then(() => work(), () => work());
    const tail = run.then(() => undefined, () => undefined);
    this.lanes.set(key, tail);
    tail.then(() => {
      if (this.lanes.get(key) === tail) this.lanes.delete(key);
    });
    return run;
  }

  /** Restore unpublished native tails to the catalog baseline once per open. */
  async ensureRecovered(): Promise<void> {
    this.assertWritable();
    if (!this.recoveryPromise) this.recoveryPromise = this.recover();
    await this.recoveryPromise;
  }

  async recoverCorpusNow(corpusId: string): Promise<void> {
    const row = this.catalog.getCorpus(corpusId);
    if (!row) return;
    await this.recoverCorpus(row);
  }

  markUnrecoverable(): void {
    this.unrecoverable = true;
    this.clearPinnedTables();
  }

  /**
   * Return whether maintenance needs to run on `name`: true when the table has
   * not been optimized since its last write/commit/restore (or since this store
   * opened), or when non-retained, non-tip versions have aged past the grace
   * window and can now be pruned.
   */
  async needsNativeOptimization(name: string): Promise<boolean> {
    if (!this.cleanTables.has(name)) return true;
    const connection = await this.connection();
    const names = await connection.tableNames();
    if (!names.includes(name)) return true;
    const table = await connection.openTable(name);
    const now = this.clock();
    const cutoff = now - VERSION_RETENTION_GRACE_MS;
    const versions = await table.listVersions();
    const tip = await table.version();
    const retained = new Set(this.referencedVersions(name));
    if (retained.size === 0) return true;
    for (const version of this.recentlyRetired(name, now)) {
      retained.add(version);
    }
    return versions.some(
      (entry) => entry.version !== tip && !retained.has(entry.version) && entry.timestamp.getTime() < cutoff,
    );
  }

  /**
   * Compact one native table at its current tip and prune the versions nothing
   * can still read. The catalog pointer is untouched: optimization never
   * changes table content, and any version it advances remains an unpublished
   * tail that recovery may discard.
   */
  async optimizeNativeTable(name: string): Promise<{ previousVersion: number; version: number }> {
    this.assertWritable();
    const connection = await this.connection();
    const names = await connection.tableNames();
    if (!names.includes(name)) throw new WorkspaceCorruptError();
    const table = await connection.openTable(name);
    const previousVersion = await table.version();
    const cleanupOlderThan = await this.releasePrunableVersions(table, name);
    // Lance runs compaction, then pruning, then index optimization; this
    // binding has no prune-only call.
    try {
      await table.optimize({ cleanupOlderThan });
    } finally {
      this.evictPinnedTablesFor(name);
    }
    // The table handle follows the optimized tip; OptimizeStats itself does
    // not expose the resulting version.
    const version = await table.version();
    this.cleanTables.add(name);
    return { previousVersion, version };
  }

  /**
   * Choose the prune cutoff for one table and move its tags to match.
   *
   * Retained versions are the ones the catalog references now plus the ones it
   * stopped referencing within the grace window. Every retained version is
   * tagged (and Lance never prunes a tagged version or the latest version), so
   * the cutoff is simply `now - VERSION_RETENTION_GRACE_MS`. That lets Lance
   * prune both old pre-floor versions and stale untagged optimize/restore tails
   * created after a long-lived published version, while keeping every retained
   * version and every version within the grace window intact.
   */
  private async releasePrunableVersions(table: lancedb.Table, name: string): Promise<Date> {
    const now = this.clock();
    const stamps = new Map(
      (await table.listVersions()).map((entry) => [entry.version, entry.timestamp.getTime()]),
    );
    const referenced = this.referencedVersions(name);
    if (referenced.length === 0 || referenced.some((version) => !stamps.has(version))) {
      throw new WorkspaceCorruptError();
    }
    const retained = new Set(referenced);
    for (const version of this.recentlyRetired(name, now)) {
      if (stamps.has(version)) retained.add(version);
    }

    const cutoff = now - VERSION_RETENTION_GRACE_MS;

    const tags = await table.tags();
    const tagged = await tags.list();
    const taggedVersions = new Set(Object.values(tagged).map((contents) => contents.version));
    for (const version of retained) {
      if (!taggedVersions.has(version)) await tags.create(`keep_${version}`, version);
    }
    for (const [tag, contents] of Object.entries(tagged)) {
      if (retained.has(contents.version)) continue;
      const stamp = stamps.get(contents.version);
      if (stamp !== undefined && stamp < cutoff) await tags.delete(tag);
    }
    return new Date(cutoff);
  }

  /**
   * Restore the native tip to a catalog baseline after a maintenance failure.
   * A fresh handle is opened first because a checked-out handle cannot be
   * restored in place.
   */
  async restoreNativeTip(name: string, baseline: number): Promise<void> {
    this.assertWritable();
    const connection = await this.connection();
    const names = await connection.tableNames();
    if (!names.includes(name)) throw new WorkspaceCorruptError();
    const table = await connection.openTable(name);
    const versions = await table.listVersions();
    if (!versions.some((entry) => entry.version === baseline)) throw new WorkspaceCorruptError();
    const tip = await table.version();
    if (tip === baseline) return;
    if (tip < baseline) throw new WorkspaceCorruptError();
    await table.checkout(baseline);
    await table.restore();
    this.cleanTables.delete(name);
    this.evictPinnedTablesFor(name);
  }

  async openPinnedTable(name: string, version: number): Promise<lancedb.Table> {
    if (this.closed || this.unrecoverable) throw new WorkspaceCorruptError();
    const key = `${name}@${version}`;
    const cached = this.pinnedTables.get(key);
    if (cached) {
      this.pinnedTables.delete(key);
      this.pinnedTables.set(key, cached);
      const table = await cached;
      if (this.closed || this.unrecoverable) throw new WorkspaceCorruptError();
      return table;
    }

    const pending = (async (): Promise<lancedb.Table> => {
      const connection = await this.connection();
      const names = await connection.tableNames();
      if (!names.includes(name)) throw new WorkspaceCorruptError();
      const table = await connection.openTable(name);
      const versions = await table.listVersions();
      if (!versions.some((entry) => entry.version === version)) throw new WorkspaceCorruptError();
      await table.checkout(version);
      return table;
    })();

    this.pinnedTables.set(key, pending);
    if (this.pinnedTables.size > MAX_PINNED_TABLE_CACHE) {
      const oldest = this.pinnedTables.keys().next().value;
      if (oldest !== undefined) this.pinnedTables.delete(oldest);
    }

    try {
      const table = await pending;
      if (this.closed || this.unrecoverable) {
        if (this.pinnedTables.get(key) === pending) this.pinnedTables.delete(key);
        throw new WorkspaceCorruptError();
      }
      return table;
    } catch (error) {
      if (this.pinnedTables.get(key) === pending) this.pinnedTables.delete(key);
      throw error;
    }
  }

  /**
   * Write complete changed files, protect the resulting native version, and
   * return it. The caller publishes the catalog pointer afterwards; a failure
   * here leaves an unpublished tail that recovery discards.
   */
  async writeChunks(write: NativeWrite): Promise<number> {
    await this.ensureRecovered();
    const table = await this.ensureTable(write.corpusId);
    if (write.deletePaths.length > 0) {
      const rowCount = await table.countRows();
      if (rowCount > 0) await table.delete(pathPredicate(write.deletePaths));
    }
    if (write.rows.length > 0) await table.add(write.rows);
    await ensureLexicalFtsIndex(table);
    const version = await table.version();
    await protect(table, write.tag, version);
    this.cleanTables.delete(chunkTableName(write.corpusId));
    return version;
  }

  /** Establish and protect an empty native baseline for an empty checkpoint. */
  async ensureNativeBaseline(corpusId: string, tag: string): Promise<number> {
    await this.ensureRecovered();
    const table = await this.ensureTable(corpusId);
    await ensureLexicalFtsIndex(table);
    const version = await table.version();
    await protect(table, tag, version);
    this.cleanTables.delete(chunkTableName(corpusId));
    return version;
  }

  // Called inside the corpus writer lane. Queries read the checkpoint's exact
  // native version, so a later maintenance optimization cannot speed them up.
  async protectCheckpoint(corpusId: string, tag: string, version: number): Promise<number> {
    const connection = await this.connection();
    const name = chunkTableName(corpusId);
    const names = await connection.tableNames();
    if (!names.includes(name)) throw new WorkspaceCorruptError();
    const table = await connection.openTable(name);
    const row = this.corpus(corpusId);
    if (row?.chunks_version !== version) throw new WorkspaceCorruptError();
    // Never adopt an unpublished tail, including a maintenance or restore
    // version. The published version stays tagged until normal retention.
    if (await table.version() === version) {
      const fts = (await table.listIndices()).find((index) =>
        index.indexType === 'FTS' && index.columns.includes(NATIVE_LEXICAL_COLUMN));
      const pending = fts?.numUnindexedRows ?? 0;
      const compact = pending >= LOCAL_CHECKPOINT_PENDING_ROWS || (row.checkpoint_version === null && pending > 0);
      // Never train the vector index on a partially embedded corpus.
      const buildVectorIndex = !Object.values(row.manifest).some(entry => entry.pending_embedding);
      if (compact || buildVectorIndex) {
        try {
          if (compact) await table.optimize({ cleanupOlderThan: new Date(0) });
          if (buildVectorIndex) await ensureVectorIndex(table, this.vectorIndexMinRows);
          version = await table.version();
        } catch {
          // A partial optimize can have advanced the tip. Restore the
          // approved rows before falling back to the original checkpoint.
          this.loggerError({ event: 'checkpoint_optimization_failed', reason: 'native_error' });
          try {
            await this.restoreNativeTip(name, version);
          } catch (error) {
            this.markUnrecoverable();
            throw error;
          }
        }
      }
    }
    // A crash after tagging but before the SQLite commit can leave a tag
    // for an optimized version that recovery subsequently restored away.
    tag = `${tag}_${version}`;
    await protect(table, tag, version);
    return version;
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.clearPinnedTables();
    try {
      this.catalog.close();
    } catch {
      // Closing a simulated-crash store must not mask the original failure.
    }
  }

  private evictPinnedTablesFor(name: string): void {
    const prefix = `${name}@`;
    for (const key of this.pinnedTables.keys()) {
      if (key.startsWith(prefix)) this.pinnedTables.delete(key);
    }
  }

  private clearPinnedTables(): void {
    this.pinnedTables.clear();
  }

  private assertWritable(): void {
    if (this.unrecoverable) throw new WorkspaceCorruptError();
    if (this.closed) throw new WorkspaceCorruptError();
  }

  private async connection(): Promise<lancedb.Connection> {
    if (!this.connectionPromise) {
      this.connectionPromise = lancedb.connect(this.lanceDirectory);
    }
    return await this.connectionPromise;
  }

  private async ensureTable(corpusId: string): Promise<lancedb.Table> {
    return await this.ensureNamedTable(chunkTableName(corpusId), this.chunkSchema);
  }

  private async ensureNamedTable(name: string, schema: lancedb.SchemaLike): Promise<lancedb.Table> {
    const connection = await this.connection();
    const names = await connection.tableNames();
    if (names.includes(name)) return await connection.openTable(name);
    return await connection.createEmptyTable(name, schema, { mode: 'overwrite' });
  }

  private async recover(): Promise<void> {
    this.clearPinnedTables();
    for (const row of this.catalog.listCorpora()) {
      await this.recoverCorpus(row);
    }
  }

  private async recoverCorpus(row: CorpusRow): Promise<void> {
    const connection = await this.connection();
    const name = chunkTableName(row.corpus_id);
    this.evictPinnedTablesFor(name);
    const names = await connection.tableNames();
    const exists = names.includes(name);

    if (row.chunks_version === null) {
      // No catalog-published native baseline exists. That is valid only for a
      // still-unindexed corpus with an empty manifest; anything else is a
      // corrupt catalog rather than an interruptible first write.
      if (row.index_revision !== null || Object.keys(row.manifest).length > 0) {
        throw new WorkspaceCorruptError();
      }
      // Any table is an unacknowledged tail from an interrupted first write.
      if (exists) await connection.dropTable(name);
      return;
    }

    if (!exists) throw new WorkspaceCorruptError();
    const table = await connection.openTable(name);
    const versions = await table.listVersions();
    const known = new Set(versions.map((entry) => entry.version));
    if (!known.has(row.chunks_version)) throw new WorkspaceCorruptError();
    if (row.checkpoint_version !== null && !known.has(row.checkpoint_version)) {
      throw new WorkspaceCorruptError();
    }

    const tip = await table.version();
    if (tip < row.chunks_version) throw new WorkspaceCorruptError();
    if (tip > row.chunks_version) {
      this.loggerError({
        event: 'workspace_recovery',
        reason: 'discarded_unpublished_tail',
      });
      await table.checkout(row.chunks_version);
      await table.restore();
      this.cleanTables.delete(name);
    }
  }

  /** Versions the catalog references for one native table. */
  private referencedVersions(name: string): number[] {
    const row = this.catalog.listCorpora().find((entry) => chunkTableName(entry.corpus_id) === name);
    return row ? this.corpusReferences(row.corpus_id) : [];
  }

  private corpusReferences(corpusId: string): number[] {
    const row = this.catalog.getCorpus(corpusId);
    if (!row) return [];
    return [row.chunks_version, row.checkpoint_version]
      .filter((version): version is number => version !== null);
  }

  /** Record versions a catalog commit may have stopped referencing. */
  private retire(name: string, versions: readonly number[]): void {
    if (versions.length === 0) return;
    const at = this.clock();
    const entries = (this.retired.get(name) ?? [])
      .filter((entry) => at - entry.at < VERSION_RETENTION_GRACE_MS);
    for (const version of versions) entries.push({ version, at });
    this.retired.set(name, entries);
  }

  private recentlyRetired(name: string, now: number): number[] {
    const recent = (this.retired.get(name) ?? [])
      .filter((entry) => now - entry.at < VERSION_RETENTION_GRACE_MS);
    if (recent.length > 0) this.retired.set(name, recent);
    else this.retired.delete(name);
    return recent.map((entry) => entry.version);
  }

  private loggerError(entry: Record<string, unknown>): void {
    try {
      this.logger?.error(entry);
    } catch {
      // Logging never changes store behavior.
    }
  }
}

export class WorkspaceStoreRegistry {
  private readonly dataRoot: string;
  private readonly logger?: LoggerLike;
  private readonly clock?: () => number;
  private readonly vectorIndexMinRows?: number;
  private readonly stores = new Map<string, Promise<WorkspaceStore>>();

  constructor(options: WorkspaceStoreRegistryOptions) {
    this.dataRoot = options.dataRoot;
    // Reject a mixed data root before serving health, even for a new workspace.
    const marker = join(this.dataRoot, 'embedding-profile.json');
    if (existsSync(marker)) {
      if (readFileSync(marker, 'utf8') !== JSON.stringify(LOCAL_EMBEDDING)) throw new WorkspaceCorruptError();
    } else if (existsSync(join(this.dataRoot, 'workspaces'))) {
      throw new WorkspaceCorruptError();
    } else {
      writeFileSync(marker, JSON.stringify(LOCAL_EMBEDDING), { flag: 'wx', mode: 0o600 });
    }
    this.logger = options.logger;
    this.clock = options.clock;
    this.vectorIndexMinRows = options.vectorIndexMinRows;
  }

  workspaceDirectory(workspaceId: string): string {
    const digest = createHash('sha256').update(workspaceId, 'utf8').digest('hex');
    return join(this.dataRoot, 'workspaces', digest);
  }

  async openForWrite(workspaceId: string): Promise<WorkspaceStore> {
    const store = await this.open(workspaceId, true);
    await store.ensureRecovered();
    return store;
  }

  /** Discover durable workspace identities for bounded maintenance passes. */
  listWorkspaceIds(): string[] {
    const root = join(this.dataRoot, 'workspaces');
    if (!existsSync(root)) return [];
    const entries = readdirSync(root, { withFileTypes: true })
      .filter((entry) => entry.isDirectory())
      .sort((left, right) => (left.name < right.name ? -1 : left.name > right.name ? 1 : 0));
    const openByDir = new Map<string, string>();
    for (const workspaceId of this.stores.keys()) {
      const digest = createHash('sha256').update(workspaceId, 'utf8').digest('hex');
      openByDir.set(digest, workspaceId);
    }
    const ids: string[] = [];
    for (const entry of entries) {
      const catalogPath = join(root, entry.name, 'catalog.sqlite');
      if (!existsSync(catalogPath) || statSync(catalogPath).size === 0) continue;
      ids.push(openByDir.get(entry.name) ?? readCatalogWorkspaceId(catalogPath));
    }
    return ids;
  }

  async openExisting(workspaceId: string): Promise<WorkspaceStore | null> {
    const directory = this.workspaceDirectory(workspaceId);
    if (!existsSync(directory)) return null;
    const cached = this.stores.get(workspaceId);
    if (cached) return await cached;
    return await this.open(workspaceId, false);
  }

  async closeAll(): Promise<void> {
    const pending = [...this.stores.values()];
    this.stores.clear();
    for (const promise of pending) {
      try {
        const store = await promise;
        store.close();
      } catch {
        // A store that never opened owns nothing to close.
      }
    }
  }

  private async open(workspaceId: string, create: boolean): Promise<WorkspaceStore> {
    const cached = this.stores.get(workspaceId);
    if (cached) return await cached;

    const promise = this.create(workspaceId, create);
    this.stores.set(workspaceId, promise);
    try {
      return await promise;
    } catch (error) {
      if (this.stores.get(workspaceId) === promise) this.stores.delete(workspaceId);
      throw error;
    }
  }

  private async create(workspaceId: string, create: boolean): Promise<WorkspaceStore> {
    const directory = this.workspaceDirectory(workspaceId);
    const catalogPath = join(directory, 'catalog.sqlite');
    const catalogUsable = existsSync(catalogPath) && statSync(catalogPath).size > 0;

    if (!create) {
      if (!catalogUsable) throw new WorkspaceCorruptError();
    } else {
      // A workspace directory without a usable catalog is an existing workspace
      // whose publication pointer was lost, not a fresh workspace. Creating an
      // empty substitute here would silently orphan the native publication the
      // catalog used to point at.
      if (existsSync(directory) && !catalogUsable) throw new WorkspaceCorruptError();
      mkdirSync(join(directory, 'lance'), { recursive: true });
    }

    const catalog = new Catalog(catalogPath, { create, workspaceId });
    return new WorkspaceStore({
      workspaceId,
      directory,
      catalog,
      logger: this.logger,
      clock: this.clock,
      vectorIndexMinRows: this.vectorIndexMinRows,
    });
  }
}
