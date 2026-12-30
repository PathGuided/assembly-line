// Workspace-local SQLite WAL catalog.
//
// The catalog is the single atomic publication point: complete native chunk
// writes are protected first, then this transaction advances the manifest and
// version pointers together. The embedding cache lives in the same local file
// but is not catalog state; losing cache rows can never reset a corpus.
import { Database } from 'bun:sqlite';
import { LOCAL_EMBEDDING, type EmbeddingProfile } from '../embedding/profile';
import type { CorpusDescriptor, CorpusKind } from './corpus';

export type CorpusStatus = 'not_indexed' | 'updating' | 'ready' | 'incompatible';

export interface ManifestEntry {
  pending_embedding?: boolean;
  content_hash: string;
  mtime_ms: number;
  size_bytes: number;
  chunk_count: number;
  // Digest of the canonical wire chunk array. Chunk text lives only in the
  // native store; this keeps the kit's same-hash/different-chunks check valid
  // without persisting document text in SQLite.
  chunk_digest: string;
  // Set when the file was assembled from a multi-part upload; such chunks are
  // never compared with a complete wire array.
  part_count?: number;
}

/** A multi-part upload whose last part has not landed. */
export interface IncompleteEntry {
  pending_embedding?: boolean;
  content_hash: string;
  mtime_ms: number;
  size_bytes: number;
  doc_kind: string | null;
  part_count: number;
  chunk_count: number;
  part_digests: string[];
}

export interface CorpusRow {
  corpus_id: string;
  corpus_kind: CorpusKind;
  repo_id: string | null;
  checkout_id: string | null;
  status: CorpusStatus;
  index_revision: string | null;
  source_revision_kind: string | null;
  source_revision_value: string | null;
  indexed_at: string | null;
  embedding_model: string;
  embedding_dimensions: number;
  embedding_instruction_version: string;
  manifest: Record<string, ManifestEntry>;
  incomplete_files: Record<string, IncompleteEntry>;
  chunks_version: number | null;
  checkpoint_version: number | null;
  checkpoint_keyword_only: boolean;
}

export interface CacheEntry {
  key: string;
  model: string;
  dimensions: number;
  instruction_version: string;
  vector: Uint8Array;
}

export interface CacheSummary {
  key: string;
  model: string;
  dimensions: number;
  instruction_version: string;
  vectorBytes: number;
}

export class CatalogCorruptError extends Error {
  constructor() {
    super('workspace catalog is corrupt');
    this.name = 'CatalogCorruptError';
  }
}

export class StaleCatalogStateError extends Error {
  constructor() {
    super('catalog state changed during an exclusive operation');
    this.name = 'StaleCatalogStateError';
  }
}

interface CorpusDbRow {
  corpus_id: string;
  corpus_kind: CorpusKind;
  repo_id: string | null;
  checkout_id: string | null;
  status: CorpusStatus;
  index_revision: string | null;
  source_revision_kind: string | null;
  source_revision_value: string | null;
  indexed_at: string | null;
  embedding_model: string;
  embedding_dimensions: number;
  embedding_instruction_version: string;
  manifest_json: string;
  chunks_version: number | null;
  checkpoint_version: number | null;
  checkpoint_keyword_only: number;
  incomplete_json: string | null;
}

const SCHEMA = `
  CREATE TABLE IF NOT EXISTS catalog_meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS corpora (
    corpus_id TEXT PRIMARY KEY,
    corpus_kind TEXT NOT NULL,
    repo_id TEXT,
    checkout_id TEXT,
    status TEXT NOT NULL,
    index_revision TEXT,
    source_revision_kind TEXT,
    source_revision_value TEXT,
    indexed_at TEXT,
    embedding_model TEXT NOT NULL,
    embedding_dimensions INTEGER NOT NULL,
    embedding_instruction_version TEXT NOT NULL,
    manifest_json TEXT NOT NULL,
    chunks_version INTEGER,
    checkpoint_version INTEGER,
    checkpoint_keyword_only INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  );

  -- Multi-part uploads in progress, written in the same transaction as the
  -- corpus manifest. A corpus without a row has none.
  CREATE TABLE IF NOT EXISTS corpus_incomplete_files (
    corpus_id TEXT PRIMARY KEY,
    incomplete_json TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS embedding_cache (
    cache_key TEXT PRIMARY KEY,
    model TEXT NOT NULL,
    dimensions INTEGER NOT NULL,
    instruction_version TEXT NOT NULL,
    vector BLOB NOT NULL,
    created_at TEXT NOT NULL
  );
`;

const CORPUS_COLUMNS = `
  corpora.corpus_id, corpus_kind, repo_id, checkout_id, status, index_revision,
  source_revision_kind, source_revision_value, indexed_at, embedding_model,
  embedding_dimensions, embedding_instruction_version, manifest_json,
  chunks_version, checkpoint_version, checkpoint_keyword_only, incomplete_json
`;

const CORPUS_FROM = `
  corpora LEFT JOIN corpus_incomplete_files
    ON corpus_incomplete_files.corpus_id = corpora.corpus_id
`;

function parseObject<T>(encoded: string): Record<string, T> {
  let value: unknown;
  try {
    value = JSON.parse(encoded);
  } catch {
    throw new CatalogCorruptError();
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new CatalogCorruptError();
  return value as Record<string, T>;
}

function parseManifest(encoded: string): Record<string, ManifestEntry> {
  return parseObject<ManifestEntry>(encoded);
}

function freezeCorpusRow(row: CorpusRow): CorpusRow {
  for (const entry of Object.values(row.manifest)) {
    Object.freeze(entry);
  }
  Object.freeze(row.manifest);
  for (const entry of Object.values(row.incomplete_files)) {
    Object.freeze(entry.part_digests);
    Object.freeze(entry);
  }
  Object.freeze(row.incomplete_files);
  return Object.freeze(row);
}

function rowToCorpus(row: CorpusDbRow): CorpusRow {
  return freezeCorpusRow({
    corpus_id: row.corpus_id,
    corpus_kind: row.corpus_kind,
    repo_id: row.repo_id,
    checkout_id: row.checkout_id,
    status: row.status,
    index_revision: row.index_revision,
    source_revision_kind: row.source_revision_kind,
    source_revision_value: row.source_revision_value,
    indexed_at: row.indexed_at,
    embedding_model: row.embedding_model,
    embedding_dimensions: row.embedding_dimensions,
    embedding_instruction_version: row.embedding_instruction_version,
    manifest: parseManifest(row.manifest_json),
    incomplete_files: row.incomplete_json === null ? {} : parseObject<IncompleteEntry>(row.incomplete_json),
    chunks_version: row.chunks_version,
    checkpoint_version: row.checkpoint_version,
    checkpoint_keyword_only: Boolean(row.checkpoint_keyword_only),
  });
}

export interface MutationCommit {
  descriptor: CorpusDescriptor;
  expectedRevision: string | null;
  manifest: Record<string, ManifestEntry>;
  incompleteFiles?: Record<string, IncompleteEntry>;
  indexRevision: string;
  chunksVersion: number | null;
  nowIso: string;
}

export interface CheckpointCommit {
  descriptor: CorpusDescriptor;
  expectedRevision: string | null;
  indexRevision: string;
  sourceRevision: { kind: string; value: string };
  indexedAt: string;
  manifest: Record<string, ManifestEntry>;
  chunksVersion: number | null;
  checkpointVersion: number | null;
  nowIso: string;
}

/** Read the durable workspace identity of an existing catalog without adopting it. */
export function readCatalogWorkspaceId(path: string): string {
  const db = new Database(path, { readwrite: true });
  try {
    const row = db
      .query('SELECT value FROM catalog_meta WHERE key = ?')
      .get('workspace_id') as { value: string } | null;
    if (!row || typeof row.value !== 'string' || row.value.length === 0) {
      throw new CatalogCorruptError();
    }
    return row.value;
  } finally {
    db.close();
  }
}

export class Catalog {
  private readonly db: Database;
  private readonly corpusCache = new Map<string, CorpusRow>();
  private readonly dataVersionQuery: ReturnType<Database['query']>;
  private lastDataVersion: number;

  readonly profile: EmbeddingProfile;

  constructor(path: string, options: { create: boolean; workspaceId: string }) {
    this.profile = LOCAL_EMBEDDING;
    // Bun 1.3.x rejects `create: false` on an existing SQLite file with
    // SQLITE_MISUSE. Existing catalogs are opened read-write explicitly; the
    // registry has already verified the file exists.
    this.db = options.create ? new Database(path, { create: true }) : new Database(path, { readwrite: true });
    this.db.exec('PRAGMA journal_mode = WAL');
    this.db.exec('PRAGMA synchronous = NORMAL');
    this.db.exec('PRAGMA busy_timeout = 5000');
    this.db.exec('PRAGMA foreign_keys = ON');
    this.db.exec(SCHEMA);

    try {
      this.db.transaction(() => this.bindIdentity(options.workspaceId)).immediate();
    } catch (error) {
      this.db.close();
      throw error;
    }
    this.dataVersionQuery = this.db.query('PRAGMA data_version');
    this.lastDataVersion = this.readDataVersion();
  }

  private bindIdentity(workspaceId: string): void {
    // Older stores only published fully embedded checkpoints.
    if (!this.db.query("SELECT 1 FROM pragma_table_info('corpora') WHERE name = 'checkpoint_keyword_only'").get()) {
      this.db.exec('ALTER TABLE corpora ADD COLUMN checkpoint_keyword_only INTEGER NOT NULL DEFAULT 0');
    }
    const workspace = this.db
      .query('SELECT value FROM catalog_meta WHERE key = ?')
      .get('workspace_id') as { value: string } | null;
    if (workspace) {
      if (workspace.value !== workspaceId) throw new CatalogCorruptError();
    } else {
      // Only a brand-new catalog may claim its workspace identity. A file with
      // prior state but no identity is not adoptable.
      const metaCount = (this.db.query('SELECT count(*) AS n FROM catalog_meta').get() as { n: number }).n;
      const corpusCount = (this.db.query('SELECT count(*) AS n FROM corpora').get() as { n: number }).n;
      if (metaCount !== 0 || corpusCount !== 0) throw new CatalogCorruptError();
      this.db.query('INSERT INTO catalog_meta (key, value) VALUES (?, ?)').run(
        'workspace_id',
        workspaceId,
      );
    }
    this.db.query(
      'INSERT INTO catalog_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO NOTHING',
    ).run('schema_version', '1');

    const existing = this.db.query("SELECT value FROM catalog_meta WHERE key = 'embedding_profile'")
      .get() as { value: string } | null;
    const profile = JSON.stringify(this.profile);
    if ((existing && existing.value !== profile) || (!existing && workspace)) {
      throw new CatalogCorruptError();
    }
    const mismatch = this.db.query(`
      SELECT 1 FROM corpora WHERE embedding_model != ? OR embedding_dimensions != ?
        OR embedding_instruction_version != ? LIMIT 1
    `).get(this.profile.model, this.profile.dimensions, this.profile.instruction_version);
    if (mismatch) throw new CatalogCorruptError();
    if (!existing) {
      this.db.query("INSERT INTO catalog_meta (key, value) VALUES ('embedding_profile', ?)").run(profile);
    }
  }

  private readDataVersion(): number {
    const row = this.dataVersionQuery.get() as { data_version?: number } | null;
    return typeof row?.data_version === 'number' ? row.data_version : 0;
  }

  private syncCorpusCache(): void {
    const current = this.readDataVersion();
    if (current !== this.lastDataVersion) {
      this.corpusCache.clear();
      this.lastDataVersion = current;
    }
  }

  getCorpus(corpusId: string): CorpusRow | null {
    this.syncCorpusCache();
    const cached = this.corpusCache.get(corpusId);
    if (cached !== undefined) return cached;
    const row = this.db
      .query(`SELECT ${CORPUS_COLUMNS} FROM ${CORPUS_FROM} WHERE corpora.corpus_id = ?`)
      .get(corpusId) as CorpusDbRow | null;
    if (!row) return null;
    const parsed = rowToCorpus(row);
    this.corpusCache.set(corpusId, parsed);
    return parsed;
  }

  listCorpora(): CorpusRow[] {
    this.syncCorpusCache();
    const idRows = this.db
      .query('SELECT corpus_id FROM corpora ORDER BY corpus_id')
      .all() as Array<{ corpus_id: string }>;
    const result: CorpusRow[] = [];
    for (const { corpus_id } of idRows) {
      const cached = this.corpusCache.get(corpus_id);
      if (cached !== undefined) {
        result.push(cached);
        continue;
      }
      const row = this.db
        .query(`SELECT ${CORPUS_COLUMNS} FROM ${CORPUS_FROM} WHERE corpora.corpus_id = ?`)
        .get(corpus_id) as CorpusDbRow | null;
      if (row) {
        const parsed = rowToCorpus(row);
        this.corpusCache.set(corpus_id, parsed);
        result.push(parsed);
      }
    }
    return result;
  }

  ensureCorpus(descriptor: CorpusDescriptor, nowIso: string): CorpusRow {
    this.db.query(`
      INSERT INTO corpora (
        corpus_id, corpus_kind, repo_id, checkout_id, status, index_revision,
        source_revision_kind, source_revision_value, indexed_at, embedding_model,
        embedding_dimensions, embedding_instruction_version, manifest_json,
        chunks_version, checkpoint_version, created_at, updated_at
      ) VALUES (?, ?, ?, ?, 'not_indexed', NULL, NULL, NULL, NULL, ?, ?, ?, '{}', NULL, NULL, ?, ?)
      ON CONFLICT(corpus_id) DO NOTHING
    `).run(
      descriptor.corpus_id,
      descriptor.corpus_kind,
      descriptor.repo_id,
      descriptor.checkout_id,
      this.profile.model,
      this.profile.dimensions,
      this.profile.instruction_version,
      nowIso,
      nowIso,
    );
    this.corpusCache.delete(descriptor.corpus_id);
    const row = this.getCorpus(descriptor.corpus_id);
    if (!row) throw new CatalogCorruptError();
    return row;
  }

  commitMutation(commit: MutationCommit): void {
    const corpusId = commit.descriptor.corpus_id;
    const manifestJson = JSON.stringify(commit.manifest);
    this.corpusCache.delete(corpusId);
    try {
      this.transaction(() => {
        // Omitted incomplete files leave the stored set unchanged.
        if (commit.incompleteFiles) this.writeIncomplete(corpusId, commit.incompleteFiles);
        const existing = this.getCorpus(corpusId);
        if (!existing) {
          if (commit.expectedRevision !== null) throw new StaleCatalogStateError();
          this.db.query(`
            INSERT INTO corpora (
              corpus_id, corpus_kind, repo_id, checkout_id, status, index_revision,
              source_revision_kind, source_revision_value, indexed_at, embedding_model,
              embedding_dimensions, embedding_instruction_version, manifest_json,
              chunks_version, checkpoint_version, created_at, updated_at
            ) VALUES (?, ?, ?, ?, 'updating', ?, NULL, NULL, NULL, ?, ?, ?, ?, ?, NULL, ?, ?)
          `).run(
            corpusId,
            commit.descriptor.corpus_kind,
            commit.descriptor.repo_id,
            commit.descriptor.checkout_id,
            commit.indexRevision,
            this.profile.model,
            this.profile.dimensions,
            this.profile.instruction_version,
            manifestJson,
            commit.chunksVersion,
            commit.nowIso,
            commit.nowIso,
          );
          return;
        }

        if (existing.index_revision !== commit.expectedRevision) throw new StaleCatalogStateError();
        this.db.query(`
          UPDATE corpora
             SET status = 'updating',
                 index_revision = ?,
                 manifest_json = ?,
                 chunks_version = ?,
                 updated_at = ?
           WHERE corpus_id = ?
        `).run(
          commit.indexRevision,
          manifestJson,
          commit.chunksVersion,
          commit.nowIso,
          corpusId,
        );
      });
    } finally {
      this.corpusCache.delete(corpusId);
    }
  }

  commitCheckpoint(commit: CheckpointCommit): void {
    const corpusId = commit.descriptor.corpus_id;
    const manifestJson = JSON.stringify(commit.manifest);
    // The working manifest changes while the published snapshot remains
    // searchable. Persist vector readiness alongside the checkpoint pointer.
    const keywordOnly = Number(Object.values(commit.manifest).some(entry => entry.pending_embedding));
    this.corpusCache.delete(corpusId);
    try {
      this.transaction(() => {
        const existing = this.getCorpus(corpusId);
        if (!existing) {
          if (commit.expectedRevision !== null) throw new StaleCatalogStateError();
          this.db.query(`
            INSERT INTO corpora (
              corpus_id, corpus_kind, repo_id, checkout_id, status, index_revision,
              source_revision_kind, source_revision_value, indexed_at, embedding_model,
              embedding_dimensions, embedding_instruction_version, manifest_json,
              chunks_version, checkpoint_version, checkpoint_keyword_only, created_at, updated_at
            ) VALUES (?, ?, ?, ?, 'ready', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          `).run(
            corpusId,
            commit.descriptor.corpus_kind,
            commit.descriptor.repo_id,
            commit.descriptor.checkout_id,
            commit.indexRevision,
            commit.sourceRevision.kind,
            commit.sourceRevision.value,
            commit.indexedAt,
            this.profile.model,
            this.profile.dimensions,
            this.profile.instruction_version,
            manifestJson,
            commit.chunksVersion,
            commit.checkpointVersion,
            keywordOnly,
            commit.nowIso,
            commit.nowIso,
          );
          return;
        }

        if (existing.index_revision !== commit.expectedRevision) throw new StaleCatalogStateError();
        this.db.query(`
          UPDATE corpora
             SET status = 'ready',
                 index_revision = ?,
                 source_revision_kind = ?,
                 source_revision_value = ?,
                 indexed_at = ?,
                 manifest_json = ?,
                 chunks_version = ?,
                 checkpoint_version = ?,
                 checkpoint_keyword_only = ?,
                 updated_at = ?
           WHERE corpus_id = ?
        `).run(
          commit.indexRevision,
          commit.sourceRevision.kind,
          commit.sourceRevision.value,
          commit.indexedAt,
          manifestJson,
          commit.chunksVersion,
          commit.checkpointVersion,
          keywordOnly,
          commit.nowIso,
          corpusId,
        );
      });
    } finally {
      this.corpusCache.delete(corpusId);
    }
  }

  private writeIncomplete(corpusId: string, incomplete: Record<string, IncompleteEntry>): void {
    if (Object.keys(incomplete).length === 0) {
      this.db.query('DELETE FROM corpus_incomplete_files WHERE corpus_id = ?').run(corpusId);
      return;
    }
    this.db.query(`
      INSERT INTO corpus_incomplete_files (corpus_id, incomplete_json) VALUES (?, ?)
      ON CONFLICT(corpus_id) DO UPDATE SET incomplete_json = excluded.incomplete_json
    `).run(corpusId, JSON.stringify(incomplete));
  }

  getCacheEntry(key: string): CacheEntry | null {
    const row = this.db
      .query('SELECT cache_key, model, dimensions, instruction_version, vector FROM embedding_cache WHERE cache_key = ?')
      .get(key) as {
        cache_key: string;
        model: string;
        dimensions: number;
        instruction_version: string;
        vector: Uint8Array;
      } | null;
    if (!row) return null;
    return {
      key: row.cache_key,
      model: row.model,
      dimensions: row.dimensions,
      instruction_version: row.instruction_version,
      vector: row.vector instanceof Uint8Array ? row.vector : new Uint8Array(row.vector),
    };
  }

  putCacheEntries(entries: readonly CacheEntry[], nowIso: string): void {
    if (entries.length === 0) return;
    const statement = this.db.query(`
      INSERT INTO embedding_cache (cache_key, model, dimensions, instruction_version, vector, created_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(cache_key) DO UPDATE SET
        model = excluded.model,
        dimensions = excluded.dimensions,
        instruction_version = excluded.instruction_version,
        vector = excluded.vector,
        created_at = excluded.created_at
    `);
    this.transaction(() => {
      for (const entry of entries) {
        statement.run(
          entry.key,
          entry.model,
          entry.dimensions,
          entry.instruction_version,
          entry.vector,
          nowIso,
        );
      }
    });
  }

  deleteCacheEntry(key: string): void {
    this.db.query('DELETE FROM embedding_cache WHERE cache_key = ?').run(key);
  }

  cacheEntries(): CacheSummary[] {
    const rows = this.db.query(
      `SELECT cache_key, model, dimensions, instruction_version, length(vector) AS vector_bytes
         FROM embedding_cache ORDER BY cache_key`,
    ).all() as Array<{
      cache_key: string;
      model: string;
      dimensions: number;
      instruction_version: string;
      vector_bytes: number;
    }>;
    return rows.map((row) => ({
      key: row.cache_key,
      model: row.model,
      dimensions: row.dimensions,
      instruction_version: row.instruction_version,
      vectorBytes: row.vector_bytes,
    }));
  }

  close(): void {
    this.corpusCache.clear();
    this.db.close();
  }

  private transaction(work: () => void): void {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      work();
      this.db.exec('COMMIT');
    } catch (error) {
      try {
        this.db.exec('ROLLBACK');
      } catch {
        // Preserve the original failure.
      }
      throw error;
    }
  }
}
