// Native chunk row shape and derived searchable text.
//
// The vector width is fixed by the storage profile so empty tables still carry
// a usable schema. `lexical_text` keeps raw terms and normalized identifier
// subwords; snippets and embedding input continue to use the kit-owned chunk
// fields.

import { createHash } from 'node:crypto';
import { Field, FixedSizeList, Float32, Int32, Schema, Utf8 } from 'apache-arrow';
export function createChunkSchema(dimensions: number): Schema {
  return new Schema([
    new Field('chunk_id', new Utf8(), false),
    new Field('path', new Utf8(), false),
    new Field('chunk_index', new Int32(), false),
    new Field('content', new Utf8(), false),
    new Field('contextualized_text', new Utf8(), false),
    new Field('lexical_text', new Utf8(), false),
    new Field('start_line', new Int32(), false),
    new Field('end_line', new Int32(), false),
    new Field('symbol', new Utf8(), false),
    new Field('scope', new Utf8(), false),
    new Field('language', new Utf8(), false),
    new Field('doc_kind', new Utf8(), true),
    new Field('content_hash', new Utf8(), false),
    new Field('vector', new FixedSizeList(dimensions, new Field('item', new Float32())), false),
  ]);
}

export interface ChunkRow {
  chunk_id: string;
  path: string;
  chunk_index: number;
  content: string;
  contextualized_text: string;
  lexical_text: string;
  start_line: number;
  end_line: number;
  symbol: string;
  scope: string;
  language: string;
  doc_kind: string | null;
  content_hash: string;
  vector: Float32Array;
}

/** A stable, filesystem-safe native table name for one portable corpus id. */
export function chunkTableName(corpusId: string): string {
  return `base_${createHash('sha256').update(corpusId, 'utf8').digest('hex').slice(0, 32)}`;
}

/**
 * Derived lexical text: the original text plus identifier subwords, so native
 * BM25 can find `getWorkspaceId` for `workspace` without changing snippets or
 * embedding input.
 */
export function lexicalText(text: string): string {
  const subwords = text
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2')
    .replace(/[_\-./]+/g, ' ');
  return subwords === text ? text : `${text}\n${subwords}`;
}

export interface ChunkSource {
  chunk: {
    content: string;
    contextualizedText: string;
    path: string;
    startLine: number;
    endLine: number;
    symbol: string;
    scope: string;
    language: string;
    chunkIndex: number;
  };
  docKind: string | null;
  contentHash: string;
  vector: Float32Array;
}

function searchableText({ content, contextualizedText, path }: ChunkSource['chunk']): string {
  if (contextualizedText.includes(content)) return contextualizedText;

  // Restore the full line window without repeating its capped prefix. Parser
  // context can differ from the raw source, so retain both in that case.
  const passage = `// ${path}\n${content}`;
  return passage.startsWith(contextualizedText) ? passage : `${contextualizedText}\n${content}`;
}

export function chunkRow(source: ChunkSource): ChunkRow {
  const { chunk } = source;
  return {
    chunk_id: `${chunk.path}#${chunk.chunkIndex}`,
    path: chunk.path,
    chunk_index: chunk.chunkIndex,
    content: chunk.content,
    contextualized_text: chunk.contextualizedText,
    lexical_text: lexicalText(searchableText(chunk)),
    start_line: chunk.startLine,
    end_line: chunk.endLine,
    symbol: chunk.symbol,
    scope: chunk.scope,
    language: chunk.language,
    doc_kind: source.docKind,
    content_hash: source.contentHash,
    vector: source.vector,
  };
}
