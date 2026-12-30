// Durable base-corpus publication handlers.
//
// A mutation evaluates the whole request through the canonical kit before any
// provider or store effect, embeds only complete replacement files, writes and
// protects a new native version, and only then advances the SQLite catalog
// pointer in one transaction. The manifest/checkpoint/delete operations follow
// the same order, so an interrupted write is never published.

import { createHash, randomBytes } from 'node:crypto';
import contract from '../../contracts/v1/contract.json';
import {
  buildSnippet,
  evaluateBaseMutation,
  evaluateCheckpoint,
  validateUpsert,
} from '../../contracts/v1/validate.mjs';
import type {
  HandlerOutcome,
  HandlerRegistry,
  OperationHandler,
  VerifiedRequest,
} from '../http/server';
import { corpusDescriptor, type CorpusDescriptor } from '../storage/corpus';
import { chunkRow, type ChunkRow } from '../storage/chunks';
import type { CorpusRow, IncompleteEntry, ManifestEntry } from '../storage/catalog';
import type { WorkspaceStore, WorkspaceStoreRegistry } from '../storage/workspace';
import { DocumentVectorCache } from '../embedding/cache';
import { EmbeddingError } from '../embedding/local-provider';
import { matchesProfile, LOCAL_EMBEDDING } from '../embedding/profile';
import type { EmbeddingService } from '../embedding/service';

const CONTRACT_VERSION = (contract as any).contract_version as number;

// A fixed-width cosine column needs finite, nonzero data even while an
// older native index exists. No vector search can read these checkpoints.
const PLACEHOLDER = new Float32Array(LOCAL_EMBEDDING.dimensions);
PLACEHOLDER[0] = 1;

let revisionCounter = 0;

interface LoggerLike {
  error(entry: Record<string, unknown>): void;
}

export interface BasePublisherOptions {
  storage: WorkspaceStoreRegistry;
  embedding: EmbeddingService;
  now: () => number;
  logger?: LoggerLike;
}

interface WireFile {
  path: string;
  if_content_hash: string | null;
  content_hash?: string;
  mtime_ms?: number;
  size_bytes?: number;
  doc_kind?: string | null;
  chunks?: WireChunk[];
  part?: { index: number; count: number };
}

// Native effect per requested file, as the canonical evaluator reports it.
type FileEffect = 'replace' | 'append' | 'remove' | 'metadata' | 'none';

interface WireChunk {
  content: string;
  contextualizedText: string;
  path: string;
  startLine: number;
  endLine: number;
  symbol: string;
  scope: string;
  language: string;
  chunkIndex: number;
}

function hasOwn(object: object, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(object, key);
}

function defineOwn<T>(target: Record<string, T>, key: string, value: T): void {
  Object.defineProperty(target, key, {
    value,
    enumerable: true,
    configurable: true,
    writable: true,
  });
}

function canonical(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`;
  if (value && typeof value === 'object') {
    const record = value as Record<string, unknown>;
    return `{${Object.keys(record)
      .sort()
      .map((key) => `${JSON.stringify(key)}:${canonical(record[key])}`)
      .join(',')}}`;
  }
  return JSON.stringify(value);
}

function chunksDigest(chunks: readonly unknown[] | undefined): string {
  // Reuse the kit-compatible canonical shape so equality here matches the
  // canonical evaluator's chunk comparison.
  return createHash('sha256').update(canonical(chunks ?? []), 'utf8').digest('hex');
}

/**
 * A later snippet render must be able to represent the declared span. The kit's
 * own snippet response invariants decide this; an untruncated snippet must end
 * exactly at the declared end line.
 */
function chunkRenderable(chunk: WireChunk): boolean {
  if (typeof chunk.content !== 'string') return false;
  if (!Number.isInteger(chunk.startLine) || !Number.isInteger(chunk.endLine)) return false;
  const snippet = buildSnippet({
    content: chunk.content,
    start_line: chunk.startLine,
    end_line: chunk.endLine,
  });
  if (!snippet.ok) return false;
  return snippet.snippet_truncated === true || snippet.snippet_end_line === chunk.endLine;
}

function wireEntry(entry: ManifestEntry): {
  pending_embedding?: boolean;
  content_hash: string;
  mtime_ms: number;
  size_bytes: number;
  chunk_count: number;
} {
  return {
    ...(entry.pending_embedding ? { pending_embedding: true } : {}),
    content_hash: entry.content_hash,
    mtime_ms: entry.mtime_ms,
    size_bytes: entry.size_bytes,
    chunk_count: entry.chunk_count,
  };
}

function wireManifest(manifest: Record<string, ManifestEntry>): Record<string, ReturnType<typeof wireEntry>> {
  const files: Record<string, ReturnType<typeof wireEntry>> = {};
  for (const path of Object.keys(manifest)) {
    defineOwn(files, path, wireEntry(manifest[path]));
  }
  return files;
}

function wireIncomplete(incomplete: Record<string, IncompleteEntry>): Record<string, {
  content_hash: string;
  part_count: number;
  parts_received: number;
}> {
  const files: Record<string, { content_hash: string; part_count: number; parts_received: number }> = {};
  for (const path of Object.keys(incomplete)) {
    const entry = incomplete[path];
    defineOwn(files, path, {
      content_hash: entry.content_hash,
      part_count: entry.part_count,
      parts_received: entry.part_digests.length,
    });
  }
  return files;
}

function storedEntry(file: WireFile): ManifestEntry {
  return {
    content_hash: String(file.content_hash),
    mtime_ms: Number(file.mtime_ms),
    size_bytes: Number(file.size_bytes),
    chunk_count: file.chunks?.length ?? 0,
    chunk_digest: chunksDigest(file.chunks),
  };
}

/** The manifest row of a file whose last part just landed. */
function assembledEntry(kitEntry: {
  content_hash: string;
  mtime_ms: number;
  size_bytes: number;
  chunk_count: number;
  part_count: number;
  part_digests: string[];
}): ManifestEntry {
  return {
    content_hash: kitEntry.content_hash,
    mtime_ms: kitEntry.mtime_ms,
    size_bytes: kitEntry.size_bytes,
    chunk_count: kitEntry.chunk_count,
    chunk_digest: createHash('sha256').update(kitEntry.part_digests.join('\n'), 'utf8').digest('hex'),
    part_count: kitEntry.part_count,
  };
}

/** Paths whose existing native chunks an effect must clear first. */
function clearedPaths(
  files: readonly WireFile[],
  effects: readonly FileEffect[],
  row: CorpusRow,
): string[] {
  return files
    .filter((file, index) => (effects[index] === 'replace' || effects[index] === 'remove')
      && (hasOwn(row.manifest, file.path) || hasOwn(row.incomplete_files, file.path)))
    .map((file) => file.path);
}

function isoSeconds(seconds: number): string {
  return new Date(Math.floor(seconds) * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

function nextRevision(now: () => number): string {
  revisionCounter += 1;
  return `rev_${Math.floor(now())}_${revisionCounter}_${randomBytes(4).toString('hex')}`;
}

function decodeBody(body: Uint8Array): unknown {
  const text = Buffer.from(body).toString('utf8');
  return JSON.parse(text);
}

interface StateRow {
  checkpoint_keyword_only: boolean;
  status: string;
  index_revision: string | null;
  source_revision_kind: string | null;
  source_revision_value: string | null;
  indexed_at: string | null;
}

function stateFor(row: StateRow) {
  return {
    ...(row.checkpoint_keyword_only ? { keyword_only: true } : {}),
    status: row.status,
    index_revision: row.index_revision,
    source_revision: row.source_revision_kind === null || row.source_revision_value === null
      ? null
      : { kind: row.source_revision_kind, value: row.source_revision_value },
    indexed_at: row.indexed_at,
    embedding: { ...LOCAL_EMBEDDING },
  };
}

function wireCorpus(descriptor: CorpusDescriptor) {
  return {
    workspace_id: descriptor.workspace_id,
    corpus_id: descriptor.corpus_id,
    corpus_kind: descriptor.corpus_kind,
    repo_id: descriptor.repo_id,
    checkout_id: descriptor.checkout_id,
  };
}

function ok(body: unknown): HandlerOutcome {
  return { ok: true, body };
}

function fail(reason: string): HandlerOutcome {
  return { ok: false, reason };
}

export class BasePublisher {
  private readonly storage: WorkspaceStoreRegistry;
  private readonly embedding: EmbeddingService;
  private readonly now: () => number;
  private readonly logger?: LoggerLike;

  constructor(options: BasePublisherOptions) {
    this.storage = options.storage;
    this.embedding = options.embedding;
    this.now = options.now;
    this.logger = options.logger;
  }

  private nowIso(): string {
    return isoSeconds(this.now());
  }

  private async guard(operation: string, work: () => Promise<HandlerOutcome>): Promise<HandlerOutcome> {
    try {
      return await work();
    } catch (error) {
      const reason = error instanceof EmbeddingError ? error.reason : 'internal_error';
      try {
        this.logger?.error({ event: 'publisher_failed', operation, reason });
      } catch {
        // Logging never affects the canonical failure surface.
      }
      return fail(reason);
    }
  }

  private descriptor(request: VerifiedRequest, corpusId: string): CorpusDescriptor | null {
    if (typeof corpusId !== 'string' || corpusId.length === 0) return null;
    return corpusDescriptor(request.workspaceId, corpusId);
  }

  manifest(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('get_corpus_manifest', async () => {
      const corpusId = request.params.corpus_id;
      const descriptor = this.descriptor(request, corpusId);
      if (!descriptor) return fail('not_found');
      const store = await this.storage.openForWrite(request.workspaceId);
      const row = store.ensureCorpus(descriptor, this.nowIso());
      return ok({
        contract_version: CONTRACT_VERSION,
        corpus: wireCorpus(descriptor),
        state: stateFor(row),
        files: wireManifest(row.manifest),
        incomplete_files: wireIncomplete(row.incomplete_files),
      });
    });
  }

  status(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('get_corpus_status', async () => {
      const corpusId = request.params.corpus_id;
      const descriptor = this.descriptor(request, corpusId);
      if (!descriptor) return fail('not_found');
      const store = await this.storage.openExisting(request.workspaceId);
      if (!store) return fail('not_found');
      const row = store.corpus(corpusId);
      if (!row) return fail('not_found');
      const chunkCount = Object.values(row.manifest)
        .reduce((total, entry) => total + entry.chunk_count, 0);
      return ok({
        contract_version: CONTRACT_VERSION,
        corpus: wireCorpus(descriptor),
        state: stateFor(row),
        file_count: Object.keys(row.manifest).length,
        chunk_count: chunkCount,
      });
    });
  }

  upsert(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('post_corpus_chunks_upsert', async () => {
      const corpusId = request.params.corpus_id;
      const descriptor = this.descriptor(request, corpusId);
      if (!descriptor) return fail('not_found');

      let value: any;
      try {
        value = decodeBody(request.body);
      } catch {
        return fail('invalid_request');
      }
      const validated = validateUpsert('post_corpus_chunks_upsert', value, descriptor.corpus_kind);
      if (!validated.ok) return fail(validated.reason);

      const files = value.files as WireFile[];
      for (const file of files) {
        for (const chunk of file.chunks ?? []) {
          // Check the complete batch before any provider or store effect.
          if (!chunkRenderable(chunk)) return fail('invalid_request');
        }
      }

      const store = await this.storage.openForWrite(request.workspaceId);
      return await store.runExclusive(corpusId, async () => {
        const row = store.corpus(corpusId);
        if (!row) return fail('not_found');
        const rowFailure = this.rowFailure(row);
        if (rowFailure) return fail(rowFailure);

        const currentManifest = row.manifest;
        const evaluation = evaluateBaseMutation({
          current: {
            index_revision: row.index_revision,
            files: this.kitCurrentFiles(currentManifest, files),
            incomplete_files: row.incomplete_files,
          },
          action: 'upsert',
          keyword_only: value.keyword_only,
          corpus_kind: descriptor.corpus_kind,
          files,
          next_index_revision: nextRevision(this.now),
        });
        if (!evaluation.ok) return fail(evaluation.reason);

        const nextManifest = this.buildNextManifest(
          currentManifest,
          evaluation,
          files,
          'upsert',
        );
        if (!nextManifest.ok) return fail('internal_error');
        if (!evaluation.changed) {
          return ok(this.mutationBody(descriptor, row, [], evaluation.unchanged_files));
        }

        const effects = evaluation.effects as FileEffect[];
        const nativeTouched = files.filter((_, index) => effects[index] === 'replace' || effects[index] === 'append');
        const deletePaths = clearedPaths(files, effects, row);

        const rows: ChunkRow[] = [];
        let chunksVersion = row.chunks_version;
        if (nativeTouched.length > 0 || chunksVersion === null) {
          if (nativeTouched.length > 0) {
            const vectors = value.keyword_only ? null : await this.embedding.documentVectors(
              new DocumentVectorCache(store, () => this.nowIso(), this.embedding.profile),
              nativeTouched.flatMap(file => (file.chunks ?? []).map(chunk => chunk.contextualizedText)),
            );
            let cursor = 0;
            for (const file of nativeTouched) {
              for (const chunk of file.chunks ?? []) {
                rows.push(chunkRow({
                  chunk,
                  docKind: file.doc_kind ?? null,
                  contentHash: String(file.content_hash),
                  vector: vectors === null ? PLACEHOLDER : vectors[cursor],
                }));
                cursor += 1;
              }
            }
          }

          chunksVersion = await this.writeNative({
            store,
            corpusId,
            deletePaths,
            rows,
            revision: evaluation.index_revision,
          });
        }

        await this.publishMutation(store, {
          descriptor,
          expectedRevision: row.index_revision,
          manifest: nextManifest.files,
          incompleteFiles: evaluation.incomplete_files,
          indexRevision: evaluation.index_revision,
          chunksVersion,
          nowIso: this.nowIso(),
        });

        const updated = store.corpus(corpusId);
        if (!updated) return fail('internal_error');
        return ok(this.mutationBody(
          descriptor,
          updated,
          evaluation.changed_files,
          evaluation.unchanged_files,
        ));
      });
    });
  }

  delete(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('post_corpus_chunks_delete', async () => {
      const corpusId = request.params.corpus_id;
      const descriptor = this.descriptor(request, corpusId);
      if (!descriptor) return fail('not_found');

      let value: any;
      try {
        value = decodeBody(request.body);
      } catch {
        return fail('invalid_request');
      }

      const store = await this.storage.openExisting(request.workspaceId);
      if (!store) return fail('not_found');
      await store.ensureRecovered();
      return await store.runExclusive(corpusId, async () => {
        const row = store.corpus(corpusId);
        if (!row) return fail('not_found');
        const rowFailure = this.rowFailure(row);
        if (rowFailure) return fail(rowFailure);
        if (!Array.isArray(value?.files) || value.files.length === 0) return fail('invalid_request');

        const currentManifest = row.manifest;
        const revision = nextRevision(this.now);
        const evaluation = evaluateBaseMutation({
          current: {
            index_revision: row.index_revision,
            files: this.kitCurrentFiles(currentManifest, value.files),
            incomplete_files: row.incomplete_files,
          },
          action: 'delete',
          files: value.files,
          next_index_revision: revision,
        });
        if (!evaluation.ok) return fail(evaluation.reason);

        const nextManifest = this.buildNextManifest(
          currentManifest,
          evaluation,
          value.files,
          'delete',
        );
        if (!nextManifest.ok) return fail('internal_error');
        if (!evaluation.changed) {
          return ok(this.mutationBody(descriptor, row, [], evaluation.unchanged_files));
        }

        const deletePaths = clearedPaths(value.files as WireFile[], evaluation.effects as FileEffect[], row);

        let chunksVersion = row.chunks_version;
        if (deletePaths.length > 0) {
          chunksVersion = await this.writeNative({
            store,
            corpusId,
            deletePaths,
            rows: [],
            revision: evaluation.index_revision,
          });
        }

        await this.publishMutation(store, {
          descriptor,
          expectedRevision: row.index_revision,
          manifest: nextManifest.files,
          incompleteFiles: evaluation.incomplete_files,
          indexRevision: evaluation.index_revision,
          chunksVersion,
          nowIso: this.nowIso(),
        });

        const updated = store.corpus(corpusId);
        if (!updated) return fail('internal_error');
        return ok(this.mutationBody(
          descriptor,
          updated,
          evaluation.changed_files,
          evaluation.unchanged_files,
        ));
      });
    });
  }

  checkpoint(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('post_corpus_checkpoint', async () => {
      const corpusId = request.params.corpus_id;
      const descriptor = this.descriptor(request, corpusId);
      if (!descriptor) return fail('not_found');

      let value: any;
      try {
        value = decodeBody(request.body);
      } catch {
        return fail('invalid_request');
      }

      const store = await this.storage.openExisting(request.workspaceId);
      if (!store) return fail('not_found');
      await store.ensureRecovered();
      return await store.runExclusive(corpusId, async () => {
        const row = store.corpus(corpusId);
        if (!row) return fail('not_found');
        const rowFailure = this.rowFailure(row);
        if (rowFailure) return fail(rowFailure);

        const current = row.index_revision === null
          ? null
          : {
            index_revision: row.index_revision,
            files: this.kitCheckpointFiles(row.manifest),
            incomplete_files: row.incomplete_files,
          };
        const evaluation = evaluateCheckpoint({
          current,
          request: value,
          publisher_verified: true,
          next_index_revision: nextRevision(this.now),
        });
        if (!evaluation.ok) return fail(evaluation.reason);

        const indexRevision = evaluation.index_revision;
        let chunksVersion = row.chunks_version;
        if (chunksVersion === null) {
          chunksVersion = await store.ensureNativeBaseline(corpusId, `chk_${indexRevision}`);
        } else {
          chunksVersion = await store.protectCheckpoint(corpusId, `chk_${indexRevision}`, chunksVersion);
        }

        const indexedAt = this.nowIso();
        store.commitCheckpoint({
          descriptor,
          expectedRevision: row.index_revision,
          indexRevision,
          sourceRevision: evaluation.source_revision,
          indexedAt,
          manifest: row.manifest,
          chunksVersion,
          checkpointVersion: chunksVersion,
          nowIso: indexedAt,
        });

        const updated = store.corpus(corpusId);
        if (!updated) return fail('internal_error');
        return ok({
          contract_version: CONTRACT_VERSION,
          corpus: wireCorpus(descriptor),
          state: stateFor(updated),
        });
      });
    });
  }

  private rowFailure(row: CorpusRow): string | null {
    if (!matchesProfile(row, this.embedding.profile)) {
      return 'embedding_incompatible';
    }
    if (row.index_revision !== null && row.chunks_version === null) return 'internal_error';
    return null;
  }

  /**
   * Write complete files and restore the catalog baseline on failure.
   */
  private async writeNative(input: {
    store: WorkspaceStore;
    corpusId: string;
    deletePaths: string[];
    rows: ChunkRow[];
    revision: string;
  }): Promise<number> {
    let version: number;
    try {
      version = await input.store.writeChunks({
        corpusId: input.corpusId,
        deletePaths: input.deletePaths,
        rows: input.rows,
        tag: `pub_${input.revision}`,
      });
    } catch (error) {
      await this.restorePublishedBaseline(input.store, input.corpusId);
      throw error;
    }

    return version;
  }

  private async publishMutation(
    store: WorkspaceStore,
    commit: Parameters<WorkspaceStore['commitMutation']>[0],
  ): Promise<void> {
    try {
      store.commitMutation(commit);
    } catch (error) {
      await this.restorePublishedBaseline(store, commit.descriptor.corpus_id);
      throw error;
    }
  }

  /**
   * Restore an unpublished native tail to the catalog baseline after a failed
   * publication step. A store whose rollback fails is treated as unrecoverable:
   * a later mutation must not publish rows the catalog never acknowledged.
   */
  private async restorePublishedBaseline(store: WorkspaceStore, corpusId: string): Promise<void> {
    try {
      await store.recoverCorpusNow(corpusId);
    } catch {
      store.markUnrecoverable();
    }
  }

  private mutationBody(
    descriptor: CorpusDescriptor,
    row: StateRow,
    changedFiles: string[],
    unchangedFiles: string[],
  ): unknown {
    return {
      contract_version: CONTRACT_VERSION,
      corpus: wireCorpus(descriptor),
      state: stateFor(row),
      changed_files: changedFiles,
      unchanged_files: unchangedFiles,
    };
  }

  /**
   * Project the stored manifest into the evaluator's current-files shape.
   * Chunk text is not persisted, so a canonical digest decides whether the
   * request's chunks match; non-matching chunks get a sentinel that no valid
   * wire chunk array can equal.
   */
  private kitCurrentFiles(
    manifest: Record<string, ManifestEntry>,
    requestedFiles: readonly WireFile[],
  ): Record<string, any> {
    const requested = new Map(requestedFiles.map((file) => [file.path, file]));
    const files: Record<string, any> = {};
    for (const path of Object.keys(manifest)) {
      const entry = manifest[path];
      const file = requested.get(path);
      const chunks = file && chunksDigest(file.chunks) === entry.chunk_digest ? file.chunks : [{}];
      defineOwn(files, path, {
        pending_embedding: entry.pending_embedding,
        content_hash: entry.content_hash,
        mtime_ms: entry.mtime_ms,
        size_bytes: entry.size_bytes,
        chunk_count: entry.chunk_count,
        chunks,
        ...(entry.part_count === undefined ? {} : { part_count: entry.part_count }),
      });
    }
    return files;
  }

  private kitCheckpointFiles(manifest: Record<string, ManifestEntry>): Record<string, any> {
    const files: Record<string, any> = {};
    for (const path of Object.keys(manifest)) {
      defineOwn(files, path, { content_hash: manifest[path].content_hash });
    }
    return files;
  }

  private buildNextManifest(
    currentManifest: Record<string, ManifestEntry>,
    evaluation: any,
    requestedFiles: readonly WireFile[],
    action: 'upsert' | 'delete',
  ): { ok: true; files: Record<string, ManifestEntry> } | { ok: false } {
    const requested = action === 'upsert'
      ? new Map(requestedFiles.map((file) => [file.path, file]))
      : new Map<string, WireFile>();
    const next: Record<string, ManifestEntry> = {};
    for (const path of Object.keys(evaluation.files)) {
      const file = requested.get(path);
      // A requested part is present only when this request completed its file.
      const entry = file
        ? (file.part ? assembledEntry(evaluation.files[path]) : storedEntry(file))
        : currentManifest[path];
      if (!entry) return { ok: false };
      if (file && evaluation.files[path].pending_embedding) entry.pending_embedding = true;
      defineOwn(next, path, entry);
    }

    return { ok: true, files: next };
  }
}

export function createBaseHandlers(publisher: BasePublisher): HandlerRegistry {
  const handlers: Record<string, OperationHandler> = {
    get_corpus_manifest: (request) => publisher.manifest(request),
    get_corpus_status: (request) => publisher.status(request),
    post_corpus_chunks_upsert: (request) => publisher.upsert(request),
    post_corpus_chunks_delete: (request) => publisher.delete(request),
    post_corpus_checkpoint: (request) => publisher.checkpoint(request),
  };
  return handlers;
}
