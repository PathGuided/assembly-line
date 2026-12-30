// Search route handlers.
//
// Snapshot resolution is complete before any native query or provider call.
// The kit evaluator is invoked once as a preflight (with no hits) so a stale,
// uncheckpointed, incompatible or unknown selection fails the whole request
// before retrieval. The same evaluator owns the final freshness and canonical
// wire shape after every selected slice has been queried and fused.

import contract from '../../contracts/v1/contract.json';
import { evaluateSearch } from '../../contracts/v1/validate.mjs';
import type { HandlerOutcome, HandlerRegistry, OperationHandler, VerifiedRequest } from '../http/server';
import type { CorpusRow } from '../storage/catalog';
import { CatalogCorruptError, StaleCatalogStateError } from '../storage/catalog';
import { corpusDescriptor, type CorpusDescriptor } from '../storage/corpus';
import { WorkspaceCorruptError, type WorkspaceStore, type WorkspaceStoreRegistry } from '../storage/workspace';
import { EmbeddingError } from '../embedding/local-provider';
import { matchesProfile, LOCAL_EMBEDDING } from '../embedding/profile';
import type { EmbeddingService } from '../embedding/service';
import {
  candidateHit,
  fuseHybrid,
  mergeLeg,
  retrieveLegs,
  type NativeLegs,
  type ResolvedSelection,
  type SearchMode,
  type SearchSelectionRequest,
} from './retrieval';

const LIMITS = (contract as any).limits as { default_hits: number; max_hits: number };
const CONTRACT_VERSION = (contract as any).contract_version as number;
const SEARCH_MODES: readonly SearchMode[] = ['hybrid', 'vector', 'bm25'];

// Bound the wait for a cold query while a repository is indexing.
export const QUERY_EMBEDDING_BUDGET_MS = 1_000;

type DegradedReason = 'embedding_timeout' | 'embedding_unavailable';

interface LoggerLike {
  error(entry: Record<string, unknown>): void;
  info?(entry: Record<string, unknown>): void;
}

export interface SearchServiceOptions {
  storage: WorkspaceStoreRegistry;
  embedding: EmbeddingService;
  logger?: LoggerLike;
  queryEmbeddingBudgetMs?: number;
}

interface SearchRequestBody {
  contract_version?: number;
  query?: unknown;
  mode?: unknown;
  limit?: unknown;
  embedding?: unknown;
  degraded_ok?: unknown;
  selections?: unknown;
  doc_kind?: unknown;
  path_prefix?: unknown;
  expected_source_revision?: unknown;
}

type ResolveResult =
  | { ok: true; store: WorkspaceStore; selections: ResolvedSelection[] }
  | { ok: false; reason: string };

// Native retrieval failed inside a budgeted search; reported as
// service_unavailable like an unbudgeted retrieval failure.
class RetrievalFailure extends Error {}

function ok(body: unknown): HandlerOutcome {
  return { ok: true, body };
}

function fail(reason: string): HandlerOutcome {
  return { ok: false, reason };
}

function decodeBody(body: Uint8Array): SearchRequestBody | null {
  const parsed = JSON.parse(Buffer.from(body).toString('utf8'));
  return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
    ? parsed as SearchRequestBody
    : null;
}

function stateFor(row: {
  checkpoint_keyword_only: boolean;
  status: string;
  index_revision: string | null;
  source_revision_kind: string | null;
  source_revision_value: string | null;
  indexed_at: string | null;
}): unknown {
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

function wireCorpus(descriptor: CorpusDescriptor): unknown {
  return {
    workspace_id: descriptor.workspace_id,
    corpus_id: descriptor.corpus_id,
    corpus_kind: descriptor.corpus_kind,
    repo_id: descriptor.repo_id,
    checkout_id: descriptor.checkout_id,
  };
}

function baseVersion(row: CorpusRow): number | null {
  if (row.status === 'ready') {
    if (row.checkpoint_version === null) throw new WorkspaceCorruptError();
    return row.checkpoint_version;
  }
  if (row.status === 'updating') return row.checkpoint_version;
  return null;
}

export class SearchService {
  private readonly storage: WorkspaceStoreRegistry;
  private readonly embedding: EmbeddingService;
  private readonly logger?: LoggerLike;
  private readonly queryEmbeddingBudgetMs: number;
  constructor(options: SearchServiceOptions) {
    this.storage = options.storage;
    this.embedding = options.embedding;
    this.logger = options.logger;
    this.queryEmbeddingBudgetMs = options.queryEmbeddingBudgetMs ?? QUERY_EMBEDDING_BUDGET_MS;
  }

  handlers(): HandlerRegistry {
    const handlers: Record<string, OperationHandler> = {
      post_corpus_search: (request) => this.corpusSearch(request),
      post_private_search: (request) => this.privateSearch(request),
    };
    return handlers;
  }

  private logFailure(operation: string, reason: string): void {
    try {
      this.logger?.error({ event: 'search_failed', operation, reason });
    } catch {
      // Logging never changes the canonical failure surface.
    }
  }

  // One line per search that reached retrieval, without query text, so
  // embedding and retrieval latency can be monitored separately.
  // `embed_ms` is the wait for the query vector; for a degraded search it is
  // the wait that ended without one. A budgeted search starts BM25 with the
  // embedding, so its `retrieve_ms` overlaps `embed_ms`.
  private logTiming(entry: {
    mode: SearchMode;
    embed_ms: number | null;
    retrieve_ms: number;
    cached: boolean | null;
    degraded?: DegradedReason;
    embed_error?: string;
  }): void {
    try {
      this.logger?.info?.({ event: 'search_timing', ...entry });
    } catch {
      // Logging never changes the search result.
    }
  }

  // A query vector that missed the budget still finishes (and is cached by the
  // embedding service); this records how long it took, so the true embedding
  // latency stays measurable after searches stop waiting for it.
  private logLateEmbedding(entry: { embed_ms: number; ok: boolean; reason?: string }): void {
    try {
      this.logger?.info?.({ event: 'search_embedding_late', ...entry });
    } catch {
      // Logging never changes the search result.
    }
  }

  private async guard(operation: string, work: () => Promise<HandlerOutcome>): Promise<HandlerOutcome> {
    try {
      return await work();
    } catch (error) {
      const reason = error instanceof EmbeddingError
        ? error.reason
        : (error instanceof WorkspaceCorruptError
          || error instanceof CatalogCorruptError
          || error instanceof StaleCatalogStateError)
          ? 'service_unavailable'
          : 'internal_error';
      this.logFailure(operation, reason);
      return fail(reason);
    }
  }

  private async resolve(
    workspaceId: string,
    requests: readonly SearchSelectionRequest[],
  ): Promise<ResolveResult> {
    const store = await this.storage.openExisting(workspaceId);
    if (!store) return { ok: false, reason: 'not_found' };

    const selections: ResolvedSelection[] = [];
    for (let index = 0; index < requests.length; index += 1) {
      const request = requests[index];
      const descriptor = corpusDescriptor(workspaceId, request.corpus_id);
      if (!descriptor || descriptor.workspace_id !== workspaceId) {
        return { ok: false, reason: 'not_found' };
      }
      const base = store.corpus(request.corpus_id);
      if (!base) return { ok: false, reason: 'not_found' };
      if (base.corpus_kind !== descriptor.corpus_kind
        || base.repo_id !== descriptor.repo_id
        || base.checkout_id !== descriptor.checkout_id) {
        throw new WorkspaceCorruptError();
      }
      if (!matchesProfile(base, this.embedding.profile)) return { ok: false, reason: 'embedding_incompatible' };
      if (base.status === 'updating' && base.checkpoint_version === null) {
        return { ok: false, reason: 'corpus_not_ready' };
      }
      if (!['ready', 'updating', 'not_indexed', 'incompatible'].includes(base.status)) {
        throw new WorkspaceCorruptError();
      }

      selections.push({
        index,
        descriptor,
        base,
        baseState: stateFor(base),
        baseVersion: baseVersion(base),
        request,
      });
    }

    return { ok: true, store, selections };
  }

  private selectionInput(selection: ResolvedSelection, hits: unknown[]): any {
    const request = selection.request;

    return {
      corpus: wireCorpus(selection.descriptor),
      known: true,
      binding: {
        authorized: true,
        workspace_id: selection.descriptor.workspace_id,
      },
      base: selection.baseState,
      ...(request.doc_kind === undefined ? {} : { doc_kind: request.doc_kind }),
      ...(request.path_prefix === undefined ? {} : { path_prefix: request.path_prefix }),
      ...(request.expected_source_revision === undefined
        ? {}
        : { expected_source_revision: request.expected_source_revision }),
      hits,
    };
  }

  private evaluationInput(input: {
    workspaceId: string;
    query: string;
    mode: SearchMode;
    limit: number;
    embedding: unknown;
    degradedOk: unknown;
    degraded?: DegradedReason | null;
    selections: any[];
  }): any {
    return {
      workspace_id: input.workspaceId,
      query: input.query,
      mode: input.mode,
      limit: input.limit,
      ...(input.embedding === undefined ? {} : { embedding: input.embedding }),
      ...(input.degradedOk === undefined ? {} : { degraded_ok: input.degradedOk }),
      ...(input.degraded === 'embedding_timeout' ? { service: { embedding_late: true } } : {}),
      ...(input.degraded === 'embedding_unavailable' ? { service: { provider_available: false } } : {}),
      selections: input.selections,
    };
  }

  // An opted-in hybrid search: BM25 runs while the query vector is in flight,
  // and the vector is used only if it arrives before both the budget has
  // passed and BM25 has finished. Otherwise the result is BM25 alone.
  private async budgetedHybrid(input: {
    store: WorkspaceStore;
    selections: readonly ResolvedSelection[];
    workspaceId: string;
    query: string;
    limit: number;
  }): Promise<{ legs: NativeLegs; degraded: DegradedReason | null }> {
    const start = performance.now();
    const embedding = this.embedding.queryVector(input.query, input.workspaceId).then(
      (value) => ({ ok: true as const, value }),
      (error: unknown) => ({ ok: false as const, error }),
    );
    const lexical = retrieveLegs({
      store: input.store,
      selections: input.selections,
      mode: 'bm25',
      query: input.query,
      queryVector: null,
      limit: input.limit,
    });
    // Settle both promises so neither rejects unobserved when the other wins.
    const lexicalSettled = lexical.then(() => undefined, () => undefined);
    let timer: ReturnType<typeof setTimeout> | undefined;
    const budget = new Promise<void>((resolve) => {
      timer = setTimeout(resolve, this.queryEmbeddingBudgetMs);
    });
    const late = Promise.all([budget, lexicalSettled]).then(() => 'late' as const);
    const first = await Promise.race([embedding, late]);
    clearTimeout(timer);
    const embedMs = Math.round(performance.now() - start);

    let degraded: DegradedReason | null = null;
    let embedError: string | undefined;
    let vector: Float32Array | null = null;
    let cached: boolean | null = null;
    if (first === 'late') {
      degraded = 'embedding_timeout';
      void embedding.then((settled) => this.logLateEmbedding({
        embed_ms: Math.round(performance.now() - start),
        ok: settled.ok,
        ...(settled.ok ? {} : { reason: settled.error instanceof EmbeddingError ? settled.error.reason : 'internal_error' }),
      }));
    } else if (!first.ok) {
      if (!(first.error instanceof EmbeddingError)) throw first.error;
      degraded = 'embedding_unavailable';
      embedError = first.error.reason;
    } else {
      vector = first.value.vector;
      cached = first.value.cached;
    }

    let legs: NativeLegs;
    try {
      const lexicalLegs = await lexical;
      const vectorLegs = vector === null
        ? { lexical: [], vector: [] }
        : await retrieveLegs({
          store: input.store,
          selections: input.selections,
          mode: 'vector',
          query: input.query,
          queryVector: vector,
          limit: input.limit,
        });
      legs = { lexical: lexicalLegs.lexical, vector: vectorLegs.vector };
    } catch {
      throw new RetrievalFailure();
    }
    this.logTiming({
      mode: 'hybrid',
      embed_ms: embedMs,
      retrieve_ms: Math.round(performance.now() - start),
      cached,
      ...(degraded === null ? {} : { degraded }),
      ...(embedError === undefined ? {} : { embed_error: embedError }),
    });
    return { legs, degraded };
  }

  private async execute(input: {
    operation: string;
    request: VerifiedRequest;
    body: SearchRequestBody;
    requests: SearchSelectionRequest[];
  }): Promise<HandlerOutcome> {
    const mode = (input.body.mode ?? 'hybrid') as SearchMode;
    if (!SEARCH_MODES.includes(mode)) return fail('invalid_request');
    const limit = input.body.limit === undefined ? LIMITS.default_hits : input.body.limit;
    if (!Number.isInteger(limit) || (limit as number) < 1 || (limit as number) > LIMITS.max_hits) {
      return fail('invalid_request');
    }
    const query = input.body.query;
    if (typeof query !== 'string') return fail('invalid_request');
    if (input.requests.length === 0) return fail('invalid_request');

    const resolved = await this.resolve(
      input.request.workspaceId,
      input.requests,
    );
    if (!resolved.ok) return fail(resolved.reason);

    const preflightSelections = resolved.selections.map((selection) => this.selectionInput(selection, []));
    const preflight = evaluateSearch(this.evaluationInput({
      workspaceId: input.request.workspaceId,
      query,
      mode,
      limit: limit as number,
      embedding: input.body.embedding,
      degradedOk: input.body.degraded_ok,
      selections: preflightSelections,
    }));
    if (!preflight.ok) return fail(preflight.reason);

    // A keyword-only checkpoint is authoritative until the last vector is
    // committed. A hybrid request can return BM25 without queuing a query
    // behind the document batches, even after a process restart.
    const retrievalMode = preflight.degraded?.served_mode ?? mode;
    let legs: NativeLegs;
    let degraded: DegradedReason | null = null;
    if (retrievalMode === 'hybrid' && input.body.degraded_ok === true) {
      try {
        ({ legs, degraded } = await this.budgetedHybrid({
          store: resolved.store,
          selections: resolved.selections,
          workspaceId: input.request.workspaceId,
          query,
          limit: limit as number,
        }));
      } catch (error) {
        if (!(error instanceof RetrievalFailure)) throw error;
        this.logFailure(input.operation, 'service_unavailable');
        return fail('service_unavailable');
      }
    } else {
      let queryVector: Float32Array | null = null;
      let embedMs: number | null = null;
      let cached: boolean | null = null;
      if (retrievalMode !== 'bm25') {
        const embedStart = performance.now();
        const embedded = await this.embedding.queryVector(query, input.request.workspaceId);
        embedMs = Math.round(performance.now() - embedStart);
        queryVector = embedded.vector;
        cached = embedded.cached;
      }

      const retrieveStart = performance.now();
      try {
        legs = await retrieveLegs({
          store: resolved.store,
          selections: resolved.selections,
          mode: retrievalMode,
          query,
          queryVector,
          limit: limit as number,
        });
      } catch (error) {
        if (error instanceof EmbeddingError) return fail(error.reason);
        this.logFailure(input.operation, 'service_unavailable');
        return fail('service_unavailable');
      }
      this.logTiming({
        mode: retrievalMode,
        embed_ms: embedMs,
        retrieve_ms: Math.round(performance.now() - retrieveStart),
        cached,
      });
    }

    const lexical = retrievalMode === 'vector' ? [] : mergeLeg(legs.lexical);
    const vector = retrievalMode === 'bm25' ? [] : mergeLeg(legs.vector);
    const merged = retrievalMode === 'hybrid'
      ? fuseHybrid(lexical, vector)
      : retrievalMode === 'vector'
        ? vector
        : lexical;

    const hitsBySelection: unknown[][] = resolved.selections.map(() => []);
    for (const candidate of merged) {
      hitsBySelection[candidate.selectionIndex].push(candidateHit(candidate));
    }

    const finalSelections = resolved.selections.map((selection, index) =>
      this.selectionInput(selection, hitsBySelection[index]));
    const evaluated = evaluateSearch(this.evaluationInput({
      workspaceId: input.request.workspaceId,
      query,
      mode,
      limit: limit as number,
      embedding: input.body.embedding,
      degradedOk: input.body.degraded_ok,
      degraded,
      selections: finalSelections,
    }));
    if (!evaluated.ok) {
      this.logFailure(input.operation, evaluated.reason);
      return fail(evaluated.reason);
    }
    const { ok: _discarded, ...result } = evaluated;
    return ok({ ...result, contract_version: CONTRACT_VERSION });
  }

  private corpusSearch(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('post_corpus_search', async () => {
      const corpusId = request.params.corpus_id;
      if (typeof corpusId !== 'string') return fail('not_found');

      let body: SearchRequestBody | null;
      try {
        body = decodeBody(request.body);
      } catch {
        return fail('invalid_request');
      }
      if (!body) return fail('invalid_request');

      const selection: SearchSelectionRequest = { corpus_id: corpusId };
      if (body.doc_kind !== undefined) selection.doc_kind = body.doc_kind as string;
      if (body.path_prefix !== undefined) selection.path_prefix = body.path_prefix as string;
      if (body.expected_source_revision !== undefined) {
        selection.expected_source_revision = body.expected_source_revision;
      }

      return await this.execute({
        operation: 'post_corpus_search',
        request,
        body,
        requests: [selection],
      });
    });
  }

  private privateSearch(request: VerifiedRequest): Promise<HandlerOutcome> {
    return this.guard('post_private_search', async () => {
      let body: SearchRequestBody | null;
      try {
        body = decodeBody(request.body);
      } catch {
        return fail('invalid_request');
      }
      if (!body || !Array.isArray(body.selections)) return fail('invalid_request');
      const requests = body.selections as SearchSelectionRequest[];
      for (const selection of requests) {
        if (!selection || typeof selection !== 'object' || typeof selection.corpus_id !== 'string') {
          return fail('invalid_request');
        }
      }
      return await this.execute({
        operation: 'post_private_search',
        request,
        body,
        requests,
      });
    });
  }
}

export function createSearchHandlers(search: SearchService): HandlerRegistry {
  return search.handlers();
}
