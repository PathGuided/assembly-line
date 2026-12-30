// Native retrieval legs and service-side fusion.
//
// Each selected slice is queried at an explicitly pinned native version. Every
// predicate that can exclude a row (path prefix, document kind) is applied
// inside the native query before its limit, so an ineligible high-scoring row cannot consume the candidate window.
// Lexical and vector candidates are merged per leg across all selected slices,
// then hybrid mode performs one cross-slice RRF pass with k=60.

import { buildSnippet } from '../../contracts/v1/validate.mjs';
import { chunkTableName } from '../storage/chunks';
import type { CorpusRow, ManifestEntry } from '../storage/catalog';
import type { CorpusDescriptor } from '../storage/corpus';
import { NATIVE_LEXICAL_COLUMN, type WorkspaceStore } from '../storage/workspace';

export type SearchMode = 'hybrid' | 'vector' | 'bm25';

export const RRF_K = 60;
export const MAX_CANDIDATES_PER_LEG = 256;
const MIN_CANDIDATES_PER_SLICE = 32;
const CANDIDATE_MULTIPLIER = 4;

export interface SearchSelectionRequest {
  corpus_id: string;
  doc_kind?: string;
  path_prefix?: string;
  expected_source_revision?: unknown;
}

export interface ResolvedSelection {
  index: number;
  descriptor: CorpusDescriptor;
  base: CorpusRow;
  baseState: unknown;
  baseVersion: number | null;
  request: SearchSelectionRequest;
}

export interface Candidate {
  selectionIndex: number;
  corpusId: string;
  path: string;
  chunkIndex: number;
  content: string;
  contentHash: string;
  startLine: number;
  endLine: number;
  symbol: string;
  language: string;
  docKind: string | null;
  score: number;
}

export interface NativeLegs {
  lexical: Candidate[];
  vector: Candidate[];
}

function hasOwn(object: object, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(object, key);
}

function sqlLiteral(value: string): string {
  return `'${value.replaceAll("'", "''")}'`;
}

function normalizedPrefix(prefix: string): string {
  return prefix.endsWith('/') ? prefix.slice(0, -1) : prefix;
}

function pathPredicate(prefix: string | undefined): string | null {
  if (!prefix) return null;
  const value = normalizedPrefix(prefix);
  return `(path = ${sqlLiteral(value)} OR starts_with(path, ${sqlLiteral(`${value}/`)}))`;
}

function docKindPredicate(docKind: string | undefined): string | null {
  return docKind ? `doc_kind = ${sqlLiteral(docKind)}` : null;
}

function combine(predicates: Array<string | null>): string | null {
  const present = predicates.filter((predicate): predicate is string => predicate !== null);
  if (present.length === 0) return null;
  return present.map((predicate) => `(${predicate})`).join(' AND ');
}

function applyWhere(query: any, predicate: string | null): any {
  return predicate === null ? query : query.where(predicate);
}

function finiteNumber(value: unknown, fallback: number): number {
  const number = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(number) ? number : fallback;
}

function manifestAllows(
  manifest: Record<string, ManifestEntry>,
  path: string,
  contentHash: string,
): boolean {
  if (!hasOwn(manifest, path)) return false;
  return manifest[path].content_hash === contentHash;
}

function candidateFromRow(input: {
  row: any;
  selectionIndex: number;
  corpusId: string;
  score: number;
}): Candidate | null {
  const row = input.row;
  if (typeof row?.path !== 'string' || typeof row?.content !== 'string') return null;
  if (!Number.isInteger(row?.chunk_index) || !Number.isInteger(row?.start_line)
    || !Number.isInteger(row?.end_line)) {
    return null;
  }
  if (typeof row?.content_hash !== 'string') return null;
  return {
    selectionIndex: input.selectionIndex,
    corpusId: input.corpusId,
    path: row.path,
    chunkIndex: row.chunk_index,
    content: row.content,
    contentHash: row.content_hash,
    startLine: row.start_line,
    endLine: row.end_line,
    symbol: typeof row.symbol === 'string' ? row.symbol : '',
    language: typeof row.language === 'string' ? row.language : '',
    docKind: typeof row.doc_kind === 'string' ? row.doc_kind : null,
    score: input.score,
  };
}

function candidateKey(candidate: Candidate): string {
  return [
    String(candidate.selectionIndex),
    candidate.corpusId,
    candidate.path,
    String(candidate.chunkIndex),
  ].join('\u0000');
}

function compareUtf8(left: string, right: string): number {
  return Buffer.compare(Buffer.from(left, 'utf8'), Buffer.from(right, 'utf8'));
}

function compareCandidates(left: Candidate, right: Candidate): number {
  if (right.score !== left.score) return right.score - left.score;
  const byCorpus = compareUtf8(left.corpusId, right.corpusId);
  if (byCorpus !== 0) return byCorpus;
  const byPath = compareUtf8(left.path, right.path);
  if (byPath !== 0) return byPath;
  return left.chunkIndex - right.chunkIndex;
}

export function candidateLimit(limit: number): number {
  return Math.min(
    MAX_CANDIDATES_PER_LEG,
    Math.max(limit * CANDIDATE_MULTIPLIER, MIN_CANDIDATES_PER_SLICE),
  );
}

function basePredicate(selection: ResolvedSelection): string | null {
  return combine([
    pathPredicate(selection.request.path_prefix),
    docKindPredicate(selection.request.doc_kind),
  ]);
}

const RETRIEVAL_COLUMNS = [
  'path',
  'chunk_index',
  'content',
  'content_hash',
  'start_line',
  'end_line',
  'symbol',
  'language',
  'doc_kind',
] as const;
const LEXICAL_COLUMNS = [...RETRIEVAL_COLUMNS, '_score'];
const VECTOR_COLUMNS = [...RETRIEVAL_COLUMNS, '_distance'];

async function lexicalRows(
  table: any,
  query: string,
  predicate: string | null,
  limit: number,
): Promise<any[]> {
  const search = table.search(query, 'fts', NATIVE_LEXICAL_COLUMN).select(LEXICAL_COLUMNS);
  return await applyWhere(search, predicate).limit(limit).toArray();
}

const VECTOR_INDEX_NPROBES = 8;
const VECTOR_INDEX_REFINE_FACTOR = 5;

async function vectorRows(
  table: any,
  vector: Float32Array,
  predicate: string | null,
  limit: number,
): Promise<any[]> {
  const search = table
    .vectorSearch(vector)
    .distanceType('cosine')
    .nprobes(VECTOR_INDEX_NPROBES)
    .refineFactor(VECTOR_INDEX_REFINE_FACTOR)
    .select(VECTOR_COLUMNS);
  return await applyWhere(search, predicate).limit(limit).toArray();
}

async function baseTable(store: WorkspaceStore, selection: ResolvedSelection): Promise<any> {
  if (selection.baseVersion === null) throw new Error('base version missing');
  return await store.openPinnedTable(chunkTableName(selection.base.corpus_id), selection.baseVersion);
}

function baseCandidates(
  rows: any[],
  selection: ResolvedSelection,
  score: (row: any) => number,
): Candidate[] {
  const candidates: Candidate[] = [];
  for (const row of rows) {
    // While an update is pending, the catalog manifest already describes the
    // uncheckpointed view, while the pinned native version still serves the
    // prior checkpoint. That prior checkpoint is the partial view this request
    // asked for, so its rows are authoritative for membership.
    if (selection.base.status !== 'updating'
      && !manifestAllows(selection.base.manifest, row.path, row.content_hash)) {
      continue;
    }
    const candidate = candidateFromRow({
      row,
      selectionIndex: selection.index,
      corpusId: selection.base.corpus_id,
      score: score(row),
    });
    if (candidate) candidates.push(candidate);
  }
  return candidates;
}

export async function retrieveLegs(input: {
  store: WorkspaceStore;
  selections: readonly ResolvedSelection[];
  mode: SearchMode;
  query: string;
  queryVector: Float32Array | null;
  limit: number;
}): Promise<NativeLegs> {
  if (input.mode !== 'bm25' && !input.queryVector) throw new Error('query vector missing');
  const perSlice = candidateLimit(input.limit);

  const perSelection = await Promise.all(input.selections.map(async (selection) => {
    const table = await baseTable(input.store, selection);
    const predicate = basePredicate(selection);
    const [lexicalPart, vectorPart] = await Promise.all([
      input.mode !== 'vector'
        ? lexicalRows(table, input.query, predicate, perSlice)
          .then((rows) => baseCandidates(rows, selection, (row) => finiteNumber(row._score, 0)))
        : Promise.resolve<Candidate[]>([]),
      input.mode !== 'bm25'
        ? vectorRows(table, input.queryVector!, predicate, perSlice)
          .then((rows) => baseCandidates(rows, selection, (row) => 1 - finiteNumber(row._distance, 1)))
        : Promise.resolve<Candidate[]>([]),
    ]);
    return { lexical: lexicalPart, vector: vectorPart };
  }));

  const lexical: Candidate[] = [];
  const vector: Candidate[] = [];
  for (const part of perSelection) {
    lexical.push(...part.lexical);
    vector.push(...part.vector);
  }

  return { lexical, vector };
}

export function mergeLeg(candidates: readonly Candidate[]): Candidate[] {
  const best = new Map<string, Candidate>();
  for (const candidate of candidates) {
    const key = candidateKey(candidate);
    const current = best.get(key);
    if (!current || candidate.score > current.score) best.set(key, candidate);
  }
  return [...best.values()]
    .sort(compareCandidates)
    .slice(0, MAX_CANDIDATES_PER_LEG);
}

export function fuseHybrid(
  lexical: readonly Candidate[],
  vector: readonly Candidate[],
): Candidate[] {
  const lexicalRanks = new Map<string, number>();
  lexical.forEach((candidate, index) => lexicalRanks.set(candidateKey(candidate), index + 1));
  const vectorRanks = new Map<string, number>();
  vector.forEach((candidate, index) => vectorRanks.set(candidateKey(candidate), index + 1));

  const fused = new Map<string, Candidate>();
  for (const candidate of [...lexical, ...vector]) {
    const key = candidateKey(candidate);
    const existing = fused.get(key);
    if (existing) continue;
    const lexicalRank = lexicalRanks.get(key);
    const vectorRank = vectorRanks.get(key);
    const score = (lexicalRank === undefined ? 0 : 1 / (RRF_K + lexicalRank))
      + (vectorRank === undefined ? 0 : 1 / (RRF_K + vectorRank));
    fused.set(key, { ...candidate, score });
  }

  return [...fused.values()].sort(compareCandidates);
}

export function candidateHit(candidate: Candidate): any {
  const snippet = buildSnippet({
    content: candidate.content,
    start_line: candidate.startLine,
    end_line: candidate.endLine,
  });
  if (!snippet.ok) throw new Error('candidate snippet is not representable');
  return {
    corpus_id: candidate.corpusId,
    doc_kind: candidate.docKind,
    path: candidate.path,
    start_line: candidate.startLine,
    end_line: candidate.endLine,
    snippet: snippet.snippet,
    snippet_start_line: snippet.snippet_start_line,
    snippet_end_line: snippet.snippet_end_line,
    snippet_truncated: snippet.snippet_truncated,
    content_hash: candidate.contentHash,
    symbol: candidate.symbol,
    language: candidate.language,
    chunk_index: candidate.chunkIndex,
    score: candidate.score,
  };
}
