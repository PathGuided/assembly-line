// Local search protocol validation for the indexer, server and CLI.
import { createHash, createHmac, timingSafeEqual } from 'node:crypto';
import { readFileSync } from 'node:fs';

const contract = JSON.parse(readFileSync(new URL('./contract.json', import.meta.url), 'utf8'));
const schema = JSON.parse(readFileSync(new URL('./schema.json', import.meta.url), 'utf8'));

const EMBEDDING = Object.freeze({
  model: contract.embedding.model,
  dimensions: contract.embedding.dimensions,
  instruction_version: contract.embedding.instruction_version,
});

const SUPPORTED_SCHEMA_KEYWORDS = new Set([
  '$schema', '$id', '$defs', '$ref', 'title', 'description',
  'type', 'required', 'properties', 'additionalProperties', 'propertyNames',
  'items', 'minItems', 'maxItems', 'uniqueItems',
  'enum', 'const', 'pattern', 'minLength', 'maxLength', 'minimum', 'maximum',
  'anyOf', 'oneOf', 'allOf', 'not', 'if', 'then', 'else',
]);

class UnsupportedSchemaKeyword extends Error {
  constructor(keyword, path) {
    super(`unsupported schema keyword ${keyword} at ${path}`);
    this.keyword = keyword;
    this.path = path;
  }
}

class JsonInputError extends Error {
  constructor(reason) {
    super(reason);
    this.reason = reason;
  }
}

function clone(value) {
  return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
}

function hasOwn(object, key) {
  return Object.prototype.hasOwnProperty.call(object, key);
}

function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).sort().map(key => `${JSON.stringify(key)}:${canonical(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

function resolveRef(ref) {
  if (typeof ref !== 'string' || !ref.startsWith('#/')) return null;
  const parts = ref.slice(2).split('/').map(part => part.replace(/~1/g, '/').replace(/~0/g, '~'));
  let node = schema;
  for (const part of parts) {
    if (!node || typeof node !== 'object' || !hasOwn(node, part)) return null;
    node = node[part];
  }
  return node;
}

function assertSupportedSchema(node, path = '#', seen = new Set()) {
  if (!node || typeof node !== 'object' || Array.isArray(node)) return;
  if (seen.has(node)) return;
  seen.add(node);
  for (const key of Object.keys(node)) {
    if (!SUPPORTED_SCHEMA_KEYWORDS.has(key)) throw new UnsupportedSchemaKeyword(key, path);
  }
  for (const key of ['properties', '$defs']) {
    if (node[key] && typeof node[key] === 'object') {
      for (const [name, child] of Object.entries(node[key])) {
        assertSupportedSchema(child, `${path}/${key}/${name}`, seen);
      }
    }
  }
  for (const key of ['additionalProperties', 'propertyNames', 'items', 'not', 'if', 'then', 'else']) {
    if (node[key] && typeof node[key] === 'object') assertSupportedSchema(node[key], `${path}/${key}`, seen);
  }
  for (const key of ['anyOf', 'oneOf', 'allOf']) {
    if (Array.isArray(node[key])) {
      node[key].forEach((child, index) => assertSupportedSchema(child, `${path}/${key}/${index}`, seen));
    }
  }
}

export function schemaSelfCheck() {
  try {
    assertSupportedSchema(schema, '#', new Set());
    for (const [operation, definition] of Object.entries(contract.operations)) {
      for (const direction of ['request', 'response', 'error']) {
        const ref = definition[direction];
        if (ref !== null && resolveRef(ref) === null) {
          return { ok: false, reason: 'unresolved_schema_ref', operation, direction };
        }
      }
    }
    for (const definition of Object.values(schema.$defs ?? {})) {
      // The recursive walk above already visits $defs; this keeps the intent explicit.
      assertSupportedSchema(definition, '#/$defs', new Set());
    }
    return { ok: true };
  } catch (error) {
    if (error instanceof UnsupportedSchemaKeyword) {
      return { ok: false, reason: 'unsupported_schema_keyword', keyword: error.keyword, path: error.path };
    }
    return { ok: false, reason: 'schema_self_check_failed' };
  }
}

function typeMatches(type, value) {
  switch (type) {
    case 'object':
      return value !== null && typeof value === 'object' && !Array.isArray(value);
    case 'array':
      return Array.isArray(value);
    case 'string':
      return typeof value === 'string';
    case 'integer':
      return typeof value === 'number' && Number.isInteger(value);
    case 'number':
      return typeof value === 'number' && Number.isFinite(value);
    case 'boolean':
      return typeof value === 'boolean';
    case 'null':
      return value === null;
    default:
      return false;
  }
}

function validateSchema(node, value, options = {}, path = '#') {
  if (!node || typeof node !== 'object') return { ok: true };
  const tolerateUnknown = options.tolerateUnknown === true;

  if (typeof node.$ref === 'string') {
    const target = resolveRef(node.$ref);
    if (target === null) return { ok: false, reason: 'invalid_request' };
    const referenced = validateSchema(target, value, options, `${path}->${node.$ref}`);
    if (!referenced.ok) return referenced;
  }

  if (node.const !== undefined && canonical(value) !== canonical(node.const)) return { ok: false, reason: 'invalid_request' };
  if (Array.isArray(node.enum) && !node.enum.some(candidate => canonical(candidate) === canonical(value))) {
    return { ok: false, reason: 'invalid_request' };
  }

  if (node.type !== undefined) {
    const types = Array.isArray(node.type) ? node.type : [node.type];
    if (!types.some(type => typeMatches(type, value))) return { ok: false, reason: 'invalid_request' };
  }

  if (typeof value === 'string') {
    if (node.minLength !== undefined && value.length < node.minLength) return { ok: false, reason: 'invalid_request' };
    if (node.maxLength !== undefined && value.length > node.maxLength) return { ok: false, reason: 'invalid_request' };
    if (node.pattern !== undefined && !new RegExp(node.pattern, 'u').test(value)) return { ok: false, reason: 'invalid_request' };
  }

  if (typeof value === 'number' && Number.isFinite(value)) {
    if (node.minimum !== undefined && value < node.minimum) return { ok: false, reason: 'invalid_request' };
    if (node.maximum !== undefined && value > node.maximum) return { ok: false, reason: 'invalid_request' };
  }

  if (Array.isArray(value)) {
    if (node.minItems !== undefined && value.length < node.minItems) return { ok: false, reason: 'invalid_request' };
    if (node.maxItems !== undefined && value.length > node.maxItems) return { ok: false, reason: 'invalid_request' };
    if (node.uniqueItems === true) {
      const seen = new Set();
      for (const item of value) {
        const encoded = canonical(item);
        if (seen.has(encoded)) return { ok: false, reason: 'invalid_request' };
        seen.add(encoded);
      }
    }
    if (node.items) {
      for (const item of value) {
        const result = validateSchema(node.items, item, options, `${path}/items`);
        if (!result.ok) return result;
      }
    }
  }

  if (value !== null && typeof value === 'object' && !Array.isArray(value)) {
    if (Array.isArray(node.required)) {
      for (const key of node.required) {
        if (!hasOwn(value, key)) return { ok: false, reason: 'invalid_request' };
      }
    }
    if (node.propertyNames) {
      for (const key of Object.keys(value)) {
        const result = validateSchema(node.propertyNames, key, { ...options, tolerateUnknown: false }, `${path}/propertyNames`);
        if (!result.ok) return result;
      }
    }
    const properties = node.properties && typeof node.properties === 'object' ? node.properties : {};
    for (const [key, propertySchema] of Object.entries(properties)) {
      if (!hasOwn(value, key)) continue;
      const result = validateSchema(propertySchema, value[key], options, `${path}/properties/${key}`);
      if (!result.ok) return result;
    }
    for (const key of Object.keys(value)) {
      if (hasOwn(properties, key)) continue;
      if (node.additionalProperties === false) {
        if (tolerateUnknown) continue;
        return { ok: false, reason: 'invalid_request' };
      }
      if (node.additionalProperties && typeof node.additionalProperties === 'object') {
        const result = validateSchema(node.additionalProperties, value[key], options, `${path}/additionalProperties`);
        if (!result.ok) return result;
      }
    }
  }

  if (Array.isArray(node.allOf)) {
    for (const child of node.allOf) {
      const result = validateSchema(child, value, options, `${path}/allOf`);
      if (!result.ok) return result;
    }
  }
  if (Array.isArray(node.anyOf)) {
    const results = node.anyOf.map(child => validateSchema(child, value, options, `${path}/anyOf`));
    if (!results.some(result => result.ok)) return { ok: false, reason: 'invalid_request' };
  }
  if (Array.isArray(node.oneOf)) {
    const matches = node.oneOf.filter(child => validateSchema(child, value, options, `${path}/oneOf`).ok);
    if (matches.length !== 1) return { ok: false, reason: 'invalid_request' };
  }
  if (node.not) {
    if (validateSchema(node.not, value, options, `${path}/not`).ok) return { ok: false, reason: 'invalid_request' };
  }
  if (node.if) {
    const condition = validateSchema(node.if, value, options, `${path}/if`).ok;
    if (condition && node.then) {
      const result = validateSchema(node.then, value, options, `${path}/then`);
      if (!result.ok) return result;
    }
    if (!condition && node.else) {
      const result = validateSchema(node.else, value, options, `${path}/else`);
      if (!result.ok) return result;
    }
  }

  return { ok: true };
}

function defineJsonProperty(object, key, value) {
  Object.defineProperty(object, key, { value, enumerable: true, configurable: true, writable: true });
}

function parseJsonStrict(text) {
  let index = 0;
  const length = text.length;

  function fail(reason = 'invalid_json') {
    throw new JsonInputError(reason);
  }

  function skipWhitespace() {
    while (index < length) {
      const code = text.charCodeAt(index);
      if (code === 0x20 || code === 0x09 || code === 0x0a || code === 0x0d) index += 1;
      else break;
    }
  }

  function parseString() {
    if (text[index] !== '"') fail();
    index += 1;
    let result = '';
    while (index < length) {
      const character = text[index];
      index += 1;
      if (character === '"') {
        if (isLoneSurrogate(result)) fail();
        return result;
      }
      if (character === '\\') {
        if (index >= length) fail();
        const escape = text[index];
        index += 1;
        switch (escape) {
          case '"': result += '"'; break;
          case '\\': result += '\\'; break;
          case '/': result += '/'; break;
          case 'b': result += '\b'; break;
          case 'f': result += '\f'; break;
          case 'n': result += '\n'; break;
          case 'r': result += '\r'; break;
          case 't': result += '\t'; break;
          case 'u': {
            const hex = text.slice(index, index + 4);
            if (!/^[0-9a-fA-F]{4}$/.test(hex)) fail();
            result += String.fromCharCode(parseInt(hex, 16));
            index += 4;
            break;
          }
          default:
            fail();
        }
      } else {
        if (character.charCodeAt(0) < 0x20) fail();
        result += character;
      }
    }
    fail();
  }

  function parseNumber() {
    const start = index;
    if (text[index] === '-') index += 1;
    if (text[index] === '0') {
      index += 1;
    } else if (text[index] >= '1' && text[index] <= '9') {
      while (text[index] >= '0' && text[index] <= '9') index += 1;
    } else {
      fail();
    }
    if (text[index] === '.') {
      index += 1;
      if (!(text[index] >= '0' && text[index] <= '9')) fail();
      while (text[index] >= '0' && text[index] <= '9') index += 1;
    }
    if (text[index] === 'e' || text[index] === 'E') {
      index += 1;
      if (text[index] === '+' || text[index] === '-') index += 1;
      if (!(text[index] >= '0' && text[index] <= '9')) fail();
      while (text[index] >= '0' && text[index] <= '9') index += 1;
    }
    const number = Number(text.slice(start, index));
    if (!Number.isFinite(number)) fail();
    return number;
  }

  function parseObject() {
    index += 1;
    skipWhitespace();
    const object = Object.create(null);
    const keys = new Set();
    if (text[index] === '}') {
      index += 1;
      return object;
    }
    while (true) {
      skipWhitespace();
      if (text[index] !== '"') fail();
      const key = parseString();
      if (keys.has(key)) fail('duplicate_key');
      keys.add(key);
      skipWhitespace();
      if (text[index] !== ':') fail();
      index += 1;
      const value = parseValue();
      defineJsonProperty(object, key, value);
      skipWhitespace();
      if (text[index] === '}') {
        index += 1;
        return object;
      }
      if (text[index] !== ',') fail();
      index += 1;
    }
  }

  function parseArray() {
    index += 1;
    skipWhitespace();
    const array = [];
    if (text[index] === ']') {
      index += 1;
      return array;
    }
    while (true) {
      array.push(parseValue());
      skipWhitespace();
      if (text[index] === ']') {
        index += 1;
        return array;
      }
      if (text[index] !== ',') fail();
      index += 1;
    }
  }

  function parseValue() {
    skipWhitespace();
    if (index >= length) fail();
    const character = text[index];
    if (character === '{') return parseObject();
    if (character === '[') return parseArray();
    if (character === '"') return parseString();
    if (text.startsWith('true', index)) {
      index += 4;
      return true;
    }
    if (text.startsWith('false', index)) {
      index += 5;
      return false;
    }
    if (text.startsWith('null', index)) {
      index += 4;
      return null;
    }
    if (character === '-' || (character >= '0' && character <= '9')) return parseNumber();
    fail();
  }

  const value = parseValue();
  skipWhitespace();
  if (index !== length) fail();
  return value;
}

function decodeJsonBytes(bytes, enforceLimit) {
  if (!(bytes instanceof Uint8Array)) {
    if (bytes instanceof ArrayBuffer) bytes = new Uint8Array(bytes);
    else if (typeof bytes === 'string') bytes = new TextEncoder().encode(bytes);
    else return { ok: false, reason: 'invalid_request' };
  }
  if (enforceLimit && bytes.length > contract.limits.max_request_bytes) return { ok: false, reason: 'payload_too_large' };
  let text;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    return { ok: false, reason: 'invalid_json' };
  }
  try {
    return { ok: true, value: parseJsonStrict(text) };
  } catch (error) {
    if (error instanceof JsonInputError) return { ok: false, reason: 'invalid_json' };
    return { ok: false, reason: 'invalid_json' };
  }
}

function isLoneSurrogate(value) {
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    if (code >= 0xd800 && code <= 0xdbff) {
      const next = value.charCodeAt(index + 1);
      if (!(next >= 0xdc00 && next <= 0xdfff)) return true;
      index += 1;
    } else if (code >= 0xdc00 && code <= 0xdfff) {
      return true;
    }
  }
  return false;
}

export function isSafePortablePath(path, options = {}) {
  if (typeof path !== 'string' || path.length === 0) return false;
  if (isLoneSurrogate(path)) return false;
  let candidate = path;
  if (options.allowTrailingSlash === true && candidate.endsWith('/')) candidate = candidate.slice(0, -1);
  if (candidate.length === 0 || candidate.endsWith('/')) return false;
  if (candidate.startsWith('/') || candidate.startsWith('~')) return false;
  if (/^[A-Za-z]:/.test(candidate)) return false;
  if (candidate.includes('\\')) return false;
  for (const character of candidate) {
    const code = character.charCodeAt(0);
    if (code < 0x20 || code === 0x7f || (code >= 0x80 && code <= 0x9f)) return false;
  }
  const segments = candidate.split('/');
  return segments.every(segment => segment !== '' && segment !== '.' && segment !== '..');
}

export function pathMatchesPrefix(path, prefix) {
  if (!isSafePortablePath(path) || !isSafePortablePath(prefix, { allowTrailingSlash: true })) return false;
  const normalized = prefix.endsWith('/') ? prefix.slice(0, -1) : prefix;
  return path === normalized || path.startsWith(`${normalized}/`);
}

function basename(path) {
  const segments = path.split('/');
  return segments[segments.length - 1];
}

function isSecretName(path) {
  const name = basename(path).toLowerCase();
  if (name.startsWith('.env')) return true;
  if (['.npmrc', '.netrc', '.pypirc', 'credentials', 'id_rsa', 'id_ed25519'].includes(name)) return true;
  if (name.startsWith('credentials.')) return true;
  return contract.policy.secret_extensions.some(extension => name.endsWith(extension));
}

function docKindFor(path) {
  if (path === 'project-context.md') return 'project_context';
  const segments = path.split('/');
  if (segments.length < 2) return null;
  const root = segments[0];
  const kind = contract.policy.doc_kind_by_root[root];
  if (!kind || root === 'project-context.md') return null;
  if (!/\.md$/i.test(path)) return null;
  return kind;
}

function corpusDescriptorFailure(corpus) {
  if (!corpus || typeof corpus !== 'object' || Array.isArray(corpus)) return true;
  const kind = corpusKindForId(corpus.corpus_id);
  if (!kind || corpus.corpus_kind !== kind) return true;
  if (kind === 'workspace_docs') {
    return corpus.repo_id !== null || corpus.checkout_id !== null;
  }
  const match = /^(?:code|architecture)~([a-z0-9][a-z0-9-]{0,63})~main$/.exec(corpus.corpus_id);
  return !match || corpus.repo_id !== match[1] || corpus.checkout_id !== 'main';
}

function eligibilityFailure(boundary) {
  return { ok: false, reason: 'ineligible_path', boundary };
}

function isCorpusKind(corpusKind) {
  return ['code', 'architecture', 'workspace_docs'].includes(corpusKind);
}

function universalWirePathFailure(path) {
  if (!isSafePortablePath(path)) return eligibilityFailure('wire');

  const segments = path.split('/');
  if (segments.some(segment => contract.policy.excluded_segments.includes(segment))) return eligibilityFailure('wire');
  if (isSecretName(path)) return eligibilityFailure('wire');
  return null;
}

// Shared by the wire upsert gate and mutation decisions.
function wireEligibilityFailure(corpusKind, file) {
  if (!isCorpusKind(corpusKind)) return eligibilityFailure('wire');
  const path = file?.path;
  const failure = universalWirePathFailure(path);
  if (failure) return failure;

  if (corpusKind === 'workspace_docs') {
    const expectedDocKind = docKindFor(path);
    if (expectedDocKind === null) return eligibilityFailure('wire');
    if (file.doc_kind !== expectedDocKind) return eligibilityFailure('wire');
    if (typeof file.size_bytes !== 'number') return eligibilityFailure('wire');
    return null;
  }

  if (corpusKind === 'architecture') {
    if (!(path === 'index.md' || (path.startsWith('analysis/') && path.length > 'analysis/'.length))) {
      return eligibilityFailure('wire');
    }
    if (!/\.md$/i.test(path)) return eligibilityFailure('wire');
  }

  if (file.doc_kind !== null && file.doc_kind !== undefined) return eligibilityFailure('wire');
  return null;
}

function mutationFailure(reason, current, extras = {}) {
  return {
    ok: false,
    reason,
    applied: false,
    changed: false,
    index_revision: current.index_revision,
    files: clone(current.files),
    incomplete_files: clone(current.incomplete_files ?? {}),
    changed_files: [],
    unchanged_files: [],
    effects: [],
    ...extras,
  };
}

function setOwn(object, key, value) {
  Object.defineProperty(object, key, { value, enumerable: true, configurable: true, writable: true });
}

/** Digest of one part's chunk array; a retried part must repeat it exactly. */
export function partDigest(chunks) {
  return createHash('sha256').update(canonical(chunks ?? []), 'utf8').digest('hex');
}

function partFailure(file) {
  if (!hasOwn(file, 'part')) return null;
  const part = file.part;
  if (!part || typeof part !== 'object' || Array.isArray(part)) return 'invalid_request';
  if (!Number.isInteger(part.index) || !Number.isInteger(part.count)) return 'invalid_request';
  if (part.count < 2 || part.count > contract.limits.max_file_parts) return 'invalid_request';
  if (part.index < 0 || part.index >= part.count) return 'invalid_request';
  if (file.chunks.length === 0) return 'invalid_request';
  return null;
}

// Every part repeats the file's target identity; only `part.index` and the
// chunks differ between them.
function sameIncompleteTarget(pending, file, keywordOnly) {
  return pending.content_hash === file.content_hash
    && Boolean(pending.pending_embedding) === keywordOnly
    && pending.mtime_ms === file.mtime_ms
    && pending.size_bytes === file.size_bytes
    && (pending.doc_kind ?? null) === (file.doc_kind ?? null)
    && pending.part_count === file.part.count;
}

function isAssembled(entry) {
  return Boolean(entry) && Number.isInteger(entry.part_count);
}

function chunksEqual(left, right) {
  return canonical(left) === canonical(right);
}

function prevalidateFiles(files, action) {
  if (!Array.isArray(files) || files.length === 0) return 'invalid_request';
  if (files.length > contract.limits.max_mutation_files) return 'payload_too_large';
  const paths = new Set();
  let totalChunks = 0;
  for (const file of files) {
    if (!file || typeof file.path !== 'string' || !isSafePortablePath(file.path)) return 'invalid_request';
    if (paths.has(file.path)) return 'invalid_request';
    paths.add(file.path);
    if (action === 'upsert') {
      if (!Array.isArray(file.chunks)) return 'invalid_request';
      const partReason = partFailure(file);
      if (partReason) return partReason;
      // A part's chunk indexes continue the file's dense sequence; part 0 starts at zero.
      const offset = hasOwn(file, 'part') ? file.chunks[0]?.chunkIndex : 0;
      if (!Number.isInteger(offset) || offset < 0 || (hasOwn(file, 'part') && file.part.index === 0 && offset !== 0)) {
        return 'invalid_request';
      }
      for (let index = 0; index < file.chunks.length; index += 1) {
        const chunk = file.chunks[index];
        if (!chunk || chunk.path !== file.path) return 'invalid_request';
        if (chunk.chunkIndex !== offset + index) return 'invalid_request';
        if (!Number.isInteger(chunk.startLine) || !Number.isInteger(chunk.endLine)) return 'invalid_request';
        if (chunk.startLine < 1 || chunk.endLine < chunk.startLine) return 'invalid_request';
        totalChunks += 1;
      }
    }
  }
  if (totalChunks > contract.limits.max_mutation_chunks) return 'payload_too_large';
  return null;
}

function currentHash(files, path) {
  return hasOwn(files, path) ? files[path].content_hash : null;
}

export function evaluateBaseMutation(input) {
  const current = input?.current;
  const action = input?.action;
  const keywordOnly = input?.keyword_only === true;
  if (!current || typeof current !== 'object' || !current.files || !['upsert', 'delete'].includes(action)) {
    return { ok: false, reason: 'invalid_request', applied: false, changed: false };
  }
  const incomplete = current.incomplete_files ?? {};
  if (!incomplete || typeof incomplete !== 'object' || Array.isArray(incomplete)) {
    return { ok: false, reason: 'invalid_request', applied: false, changed: false };
  }
  const prevalidation = prevalidateFiles(input.files, action);
  if (prevalidation !== null) return mutationFailure(prevalidation, current);

  if (action === 'upsert') {
    if (!isCorpusKind(input.corpus_kind)) return mutationFailure('invalid_request', current);
    for (const file of input.files) {
      const failure = wireEligibilityFailure(input.corpus_kind, file);
      if (failure) return mutationFailure(failure.reason, current, { boundary: failure.boundary });
    }
  }

  for (const file of input.files) {
    if (currentHash(current.files, file.path) !== file.if_content_hash) return mutationFailure('write_conflict', current);
    const existing = current.files[file.path];
    const parted = action === 'upsert' && hasOwn(file, 'part');
    if (action === 'upsert' && !parted && existing && !isAssembled(existing)
      && existing.content_hash === file.content_hash && !chunksEqual(existing.chunks ?? [], file.chunks)) {
      return mutationFailure('invalid_request', current);
    }
    if (parted && file.part.index > 0) {
      // A later part continues an incomplete file in order. A missing earlier
      // part, a different target or a changed retry is a conflict.
      const pending = hasOwn(incomplete, file.path) ? incomplete[file.path] : null;
      if (!pending || !sameIncompleteTarget(pending, file, keywordOnly)) return mutationFailure('write_conflict', current);
      const received = pending.part_digests.length;
      if (file.part.index > received) return mutationFailure('write_conflict', current);
      if (file.part.index < received) {
        if (pending.part_digests[file.part.index] !== partDigest(file.chunks)) return mutationFailure('write_conflict', current);
      } else if (file.chunks[0].chunkIndex !== pending.chunk_count) {
        return mutationFailure('write_conflict', current);
      }
    }
  }

  const files = clone(current.files);
  const incompleteNext = clone(incomplete);
  const changedFiles = [];
  const unchangedFiles = [];
  // One native effect per requested file, in request order: `replace` clears
  // the path's chunks and writes the supplied ones, `append` only writes them,
  // `remove` only clears, and `metadata` / `none` leave chunks untouched.
  const effects = [];

  for (const file of input.files) {
    const wasIncomplete = hasOwn(incompleteNext, file.path);
    if (action === 'delete') {
      if (wasIncomplete) delete incompleteNext[file.path];
      if (!hasOwn(files, file.path)) {
        if (wasIncomplete) {
          changedFiles.push(file.path);
          effects.push('remove');
        } else {
          unchangedFiles.push(file.path);
          effects.push('none');
        }
        continue;
      }
      delete files[file.path];
      changedFiles.push(file.path);
      effects.push('remove');
      continue;
    }

    if (hasOwn(file, 'part')) {
      const pending = wasIncomplete ? incompleteNext[file.path] : null;
      const digest = partDigest(file.chunks);
      if (file.part.index === 0) {
        if (pending && sameIncompleteTarget(pending, file, keywordOnly) && pending.part_digests[0] === digest) {
          unchangedFiles.push(file.path);
          effects.push('none');
          continue;
        }
        if (hasOwn(files, file.path)) delete files[file.path];
        setOwn(incompleteNext, file.path, {
          ...(keywordOnly ? { pending_embedding: true } : {}),
          content_hash: file.content_hash,
          mtime_ms: file.mtime_ms,
          size_bytes: file.size_bytes,
          doc_kind: file.doc_kind ?? null,
          part_count: file.part.count,
          chunk_count: file.chunks.length,
          part_digests: [digest],
        });
        changedFiles.push(file.path);
        effects.push('replace');
        continue;
      }
      if (file.part.index < pending.part_digests.length) {
        unchangedFiles.push(file.path);
        effects.push('none');
        continue;
      }
      pending.part_digests.push(digest);
      pending.chunk_count += file.chunks.length;
      if (pending.part_digests.length === pending.part_count) {
        delete incompleteNext[file.path];
        setOwn(files, file.path, {
          ...(keywordOnly ? { pending_embedding: true } : {}),
          content_hash: pending.content_hash,
          mtime_ms: pending.mtime_ms,
          size_bytes: pending.size_bytes,
          chunk_count: pending.chunk_count,
          part_count: pending.part_count,
          part_digests: pending.part_digests,
        });
      }
      changedFiles.push(file.path);
      effects.push('append');
      continue;
    }

    // A complete replacement supersedes an incomplete upload of the same path.
    if (wasIncomplete) delete incompleteNext[file.path];
    const existing = hasOwn(files, file.path) ? files[file.path] : null;
    // Assembled chunks cannot be compared to a complete array. Otherwise
    // rewrite unchanged chunks only when adding their missing embeddings.
    if (!existing || existing.content_hash !== file.content_hash || isAssembled(existing)
      || (existing.pending_embedding && !keywordOnly)) {
      setOwn(files, file.path, {
        ...(keywordOnly ? { pending_embedding: true } : {}),
        content_hash: file.content_hash,
        mtime_ms: file.mtime_ms,
        size_bytes: file.size_bytes,
        chunk_count: file.chunks.length,
        chunks: clone(file.chunks),
      });
      changedFiles.push(file.path);
      effects.push('replace');
      continue;
    }

    const metadataChanged = existing.mtime_ms !== file.mtime_ms
      || existing.size_bytes !== file.size_bytes
      || existing.chunk_count !== file.chunks.length;
    if (metadataChanged) {
      files[file.path] = {
        ...existing,
        mtime_ms: file.mtime_ms,
        size_bytes: file.size_bytes,
        chunk_count: file.chunks.length,
        chunks: clone(file.chunks),
      };
      changedFiles.push(file.path);
      effects.push('metadata');
    } else {
      unchangedFiles.push(file.path);
      effects.push('none');
    }
  }

  const changed = changedFiles.length > 0;
  return {
    ok: true,
    applied: true,
    changed,
    index_revision: changed ? (input.next_index_revision ?? 'rev_next') : current.index_revision,
    files,
    incomplete_files: incompleteNext,
    changed_files: changedFiles,
    unchanged_files: unchangedFiles,
    effects,
  };
}

export function computeViewDigest(files) {
  const entries = files && typeof files === 'object'
    ? Object.entries(files).map(([path, entry]) => [path, entry.content_hash])
    : [];
  entries.sort((left, right) => Buffer.compare(Buffer.from(left[0], 'utf8'), Buffer.from(right[0], 'utf8')));
  const rows = entries.map(([path, hash]) => `${path}\t${hash}\n`).join('');
  return createHash('sha256').update(Buffer.from(rows, 'utf8')).digest('hex');
}

export function evaluateCheckpoint(input) {
  const current = input?.current ?? null;
  const request = input?.request;
  if (!request || !request.view_digest || !request.source_revision) return { ok: false, reason: 'invalid_request' };
  if (request.view_digest.algorithm !== 'view_digest_v1'
    || typeof request.view_digest.value !== 'string'
    || !/^[a-f0-9]{64}$/.test(request.view_digest.value)) {
    return { ok: false, reason: 'invalid_request' };
  }
  if (typeof request.source_revision !== 'object'
    || !['digest', 'git'].includes(request.source_revision.kind)
    || typeof request.source_revision.value !== 'string') {
    return { ok: false, reason: 'invalid_request' };
  }
  if (current && (!current.files || typeof current.files !== 'object' || Array.isArray(current.files))) {
    return { ok: false, reason: 'invalid_request' };
  }

  if (current) {
    if (request.if_index_revision !== current.index_revision) return { ok: false, reason: 'write_conflict' };
  } else if (request.if_index_revision !== null) {
    return { ok: false, reason: 'write_conflict' };
  }
  // A file whose last part has not landed would publish partial chunks.
  const incomplete = current?.incomplete_files;
  if (incomplete && typeof incomplete === 'object' && Object.keys(incomplete).length > 0) {
    return { ok: false, reason: 'write_conflict' };
  }

  const digest = computeViewDigest(current?.files ?? {});
  if (request.view_digest.value !== digest) return { ok: false, reason: 'write_conflict' };
  if (current
    && current.view_digest
    && current.source_revision
    && canonical(current.source_revision) === canonical(request.source_revision)
    && request.view_digest.value !== current.view_digest.value) {
    return { ok: false, reason: 'write_conflict' };
  }

  let gitVerification;
  if (request.source_revision.kind === 'digest') {
    if (request.source_revision.value !== digest) return { ok: false, reason: 'write_conflict' };
    gitVerification = 'service_digest';
  } else if (request.source_revision.kind === 'git') {
    if (!/^[a-f0-9]{40}$/.test(request.source_revision.value) || input.publisher_verified !== true) {
      return { ok: false, reason: 'write_conflict' };
    }
    gitVerification = 'publisher_assertion';
  } else {
    return { ok: false, reason: 'invalid_request' };
  }

  const indexRevision = current ? current.index_revision : (input.next_index_revision ?? 'rev_initial');
  const changed = current ? canonical(current.source_revision) !== canonical(request.source_revision) : true;
  return {
    ok: true,
    index_revision: indexRevision,
    source_revision: clone(request.source_revision),
    view_digest: clone(request.view_digest),
    status: 'ready',
    git_verification: gitVerification,
    changed,
  };
}

function isPinnedEmbedding(value) {
  return Boolean(value)
    && value.model === EMBEDDING.model
    && value.dimensions === EMBEDDING.dimensions
    && value.instruction_version === EMBEDDING.instruction_version;
}

function errorResult(reason) {
  const status = contract.errors.status_by_reason[reason] ?? 500;
  const message = contract.errors.message_by_reason[reason] ?? contract.errors.message_by_reason.internal_error;
  return { ok: false, reason, http_status: status, error: { reason, message }, hits: [] };
}

function freshnessFor(selection) {
  if (selection.base.status === 'updating') return 'partial';
  const expected = selection.expected_source_revision ?? null;
  if (!selection.base.source_revision || !expected) return 'unknown';
  return canonical(selection.base.source_revision) === canonical(expected) ? 'fresh' : 'stale';
}

export function corpusKindForId(corpusId) {
  if (corpusId === 'workspace_docs') return 'workspace_docs';
  const match = /^(code|architecture)~[a-z0-9][a-z0-9-]{0,63}~main$/.exec(corpusId);
  return match ? match[1] : null;
}

export function evaluateSearch(input) {
  const workspaceId = input?.workspace_id;
  const selections = input?.selections;
  const mode = input?.mode ?? 'hybrid';
  const limit = input?.limit ?? contract.limits.default_hits;

  if (!workspaceId || !Array.isArray(selections) || selections.length === 0) return errorResult('invalid_request');
  if (input.query !== undefined
    && (typeof input.query !== 'string' || input.query.trim().length === 0
      || Buffer.byteLength(input.query, 'utf8') > contract.limits.max_query_utf8_bytes)) {
    return errorResult('invalid_request');
  }
  if (!['hybrid', 'vector', 'bm25'].includes(mode)) return errorResult('invalid_request');
  if (!Number.isInteger(limit) || limit < 1 || limit > contract.limits.max_hits) return errorResult('invalid_request');
  if (selections.length > contract.limits.max_search_selectors) return errorResult('invalid_request');
  if (input.embedding && !isPinnedEmbedding(input.embedding)) return errorResult('embedding_incompatible');

  const corpusIds = new Set();
  for (const selection of selections) {
    const corpusId = selection?.corpus?.corpus_id;
    if (typeof corpusId !== 'string') return errorResult('invalid_request');
    if (corpusIds.has(corpusId)) return errorResult('invalid_request');
    corpusIds.add(corpusId);
    if (selection.path_prefix && !isSafePortablePath(selection.path_prefix, { allowTrailingSlash: true })) {
      return errorResult('invalid_request');
    }
    const kind = corpusKindForId(corpusId);
    if (!kind || !selection.base || typeof selection.base !== 'object') return errorResult('invalid_request');
    if (!['ready', 'updating', 'not_indexed', 'incompatible'].includes(selection.base.status)) {
      return errorResult('invalid_request');
    }
    if (corpusDescriptorFailure(selection.corpus)) return errorResult('invalid_request');
    if (kind !== 'workspace_docs' && hasOwn(selection, 'doc_kind')) return errorResult('invalid_request');
  }

  if (input.degraded_ok !== undefined && typeof input.degraded_ok !== 'boolean') return errorResult('invalid_request');

  if (input.service?.rate_limited === true) return errorResult('rate_limited');
  if (input.service?.failed === true) return errorResult('service_unavailable');
  // Only an opted-in hybrid search may be served from BM25 alone. Without the
  // opt-in, or in vector mode, the service waits for the query vector and a
  // provider failure is still the whole request's failure.
  const degradable = mode === 'hybrid' && input.degraded_ok === true;
  let degraded = null;
  const pending = selections.some(selection => selection.base.keyword_only === true);
  if ((pending || input.service?.provider_available === false) && mode !== 'bm25') {
    if (!degradable) return errorResult('embedding_unavailable');
    degraded = 'embedding_unavailable';
  } else if (input.service?.embedding_late === true && degradable) {
    degraded = 'embedding_timeout';
  }

  for (const selection of selections) {
    if (selection.known === false) return errorResult('not_found');
    if (selection.binding?.authorized !== true) return errorResult('not_found');
    if (selection.corpus.workspace_id !== workspaceId) return errorResult('not_found');
    if (selection.binding?.workspace_id !== undefined && selection.binding.workspace_id !== workspaceId) {
      return errorResult('not_found');
    }
    if (selection.base?.status === 'not_indexed') return errorResult('corpus_not_ready');
    if (selection.base?.status === 'updating'
      && (selection.base.source_revision === null || selection.base.indexed_at === null)) {
      return errorResult('corpus_not_ready');
    }
    if (selection.base?.status === 'incompatible') return errorResult('embedding_incompatible');
    if (!isPinnedEmbedding(selection.base?.embedding)) return errorResult('embedding_incompatible');
    if (selection.embedding_compatible === false) return errorResult('embedding_incompatible');
  }

  const views = [];
  const hits = [];

  for (const selection of selections) {
    for (const hit of selection.hits ?? []) {
      if (!hit || typeof hit !== 'object' || typeof hit.snippet !== 'string'
        || !Number.isFinite(hit.score) || !Number.isInteger(hit.chunk_index)
        || !isSafePortablePath(hit.path)) {
        return errorResult('invalid_request');
      }
      if (hit.corpus_id !== selection.corpus.corpus_id) return errorResult('invalid_request');
      if (corpusKindForId(hit.corpus_id) !== 'workspace_docs' && hit.doc_kind !== null) {
        return errorResult('invalid_request');
      }
      if (selection.doc_kind && hit.doc_kind !== selection.doc_kind) continue;
      if (selection.path_prefix && !pathMatchesPrefix(hit.path, selection.path_prefix)) continue;
      hits.push({ ...hit, origin: 'base', checkout_id: selection.corpus.checkout_id ?? null });
    }

    views.push({
      corpus: selection.corpus,
      state: selection.base,
      freshness: freshnessFor(selection),
      worktree_overlay: 'not_requested',
      worktree_id: null,
      overlay_state: null,
    });
  }

  views.sort((left, right) => Buffer.compare(Buffer.from(left.corpus.corpus_id, 'utf8'), Buffer.from(right.corpus.corpus_id, 'utf8')));
  hits.sort((left, right) => {
    if (right.score !== left.score) return right.score - left.score;
    const byCorpus = Buffer.compare(Buffer.from(left.corpus_id, 'utf8'), Buffer.from(right.corpus_id, 'utf8'));
    if (byCorpus !== 0) return byCorpus;
    const byPath = Buffer.compare(Buffer.from(left.path, 'utf8'), Buffer.from(right.path, 'utf8'));
    if (byPath !== 0) return byPath;
    return left.chunk_index - right.chunk_index;
  });

  return {
    ok: true,
    status: 'ok',
    workspace_id: workspaceId,
    mode,
    ...(degraded === null ? {} : { degraded: { reason: degraded, served_mode: 'bm25' } }),
    limit,
    embedding: clone(EMBEDDING),
    corpus_freshness: views,
    hits: hits.slice(0, limit),
  };
}

function lineCount(content) {
  if (content === '') return 0;
  const parts = content.split('\n');
  return content.endsWith('\n') ? parts.length - 1 : parts.length;
}

export function buildSnippet(input) {
  const content = input?.content;
  const startLine = input?.start_line;
  const endLine = input?.end_line;
  if (typeof content !== 'string' || !Number.isInteger(startLine) || !Number.isInteger(endLine)
    || startLine < 1 || endLine < startLine) {
    return { ok: false, reason: 'invalid_request' };
  }

  let snippet;
  if (lineCount(content) <= contract.snippet.max_lines) {
    snippet = content;
  } else {
    snippet = content.split('\n').slice(0, contract.snippet.max_lines).join('\n');
  }

  if (snippet.length > contract.snippet.max_utf16_units) {
    let cutoff = contract.snippet.max_utf16_units;
    const last = snippet.charCodeAt(cutoff - 1);
    if (last >= 0xd800 && last <= 0xdbff) cutoff -= 1;
    snippet = snippet.slice(0, cutoff);
  }

  const newlines = (snippet.match(/\n/g) ?? []).length;
  return {
    ok: true,
    snippet,
    snippet_start_line: startLine,
    snippet_end_line: Math.min(endLine, startLine + newlines),
    snippet_truncated: snippet.length < content.length,
  };
}

export function renderError(reason) {
  const stableReason = hasOwn(contract.errors.message_by_reason, reason) ? reason : 'internal_error';
  return { error: { reason: stableReason, message: contract.errors.message_by_reason[stableReason] } };
}

function operationRequestValidation(operation, value) {
  const definition = contract.operations[operation];
  if (!definition) return { ok: false, reason: 'invalid_request' };
  if (definition.request === null) {
    return value === null || value === undefined ? { ok: true } : { ok: false, reason: 'invalid_request' };
  }
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return { ok: false, reason: 'invalid_request' };
  if (hasOwn(value, 'contract_version') && value.contract_version !== contract.contract_version) {
    return { ok: false, reason: 'unsupported_contract_version' };
  }

  if (Array.isArray(value.files) && value.files.length > contract.limits.max_mutation_files) {
    return { ok: false, reason: 'payload_too_large' };
  }
  if (Array.isArray(value.files)) {
    let totalChunks = 0;
    for (const file of value.files) {
      if (file && Array.isArray(file.chunks)) totalChunks += file.chunks.length;
    }
    if (totalChunks > contract.limits.max_mutation_chunks) return { ok: false, reason: 'payload_too_large' };
  }

  const target = resolveRef(definition.request);
  const validated = validateSchema(target, value, { tolerateUnknown: false });
  if (!validated.ok) return validated;

  if (typeof value.query === 'string') {
    if (value.query.trim().length === 0) return { ok: false, reason: 'invalid_request' };
    const maxQueryBytes = contract.limits.max_query_utf8_bytes;
    if (Buffer.byteLength(value.query, 'utf8') > maxQueryBytes) return { ok: false, reason: 'invalid_request' };
  }

  if (Array.isArray(value.files)) {
    const prevalidation = prevalidateFiles(value.files, operation.includes('upsert') ? 'upsert' : (operation.includes('delete') ? 'delete' : 'upsert'));
    if (prevalidation !== null) return { ok: false, reason: prevalidation };
    for (const file of value.files) {
      if (!file || !hasOwn(file, 'doc_kind')) continue;
      if (file.doc_kind !== null && file.doc_kind !== docKindFor(file.path)) {
        return { ok: false, reason: 'invalid_request' };
      }
    }
    if (operation.endsWith('upsert')) {
      for (const file of value.files) {
        const universalFailure = universalWirePathFailure(file?.path);
        if (universalFailure) return universalFailure;
        if (file.doc_kind !== null && file.doc_kind !== undefined
          && typeof file.size_bytes !== 'number') {
          return eligibilityFailure('wire');
        }
      }
    }
  }

  if (Array.isArray(value.selections)) {
    const ids = new Set();
    for (const selection of value.selections) {
      if (ids.has(selection.corpus_id)) return { ok: false, reason: 'invalid_request' };
      ids.add(selection.corpus_id);
      if (selection.path_prefix && !isSafePortablePath(selection.path_prefix, { allowTrailingSlash: true })) {
        return { ok: false, reason: 'invalid_request' };
      }
      const kind = corpusKindForId(selection.corpus_id);
      if (!kind || (kind !== 'workspace_docs' && hasOwn(selection, 'doc_kind'))) {
        return { ok: false, reason: 'invalid_request' };
      }
    }
  }

  if (Array.isArray(value.selectors)) {
    for (const selector of value.selectors) {
      if (selector.path_prefix && !isSafePortablePath(selector.path_prefix, { allowTrailingSlash: true })) {
        return { ok: false, reason: 'invalid_request' };
      }
    }
  }

  if (value.path_prefix && !isSafePortablePath(value.path_prefix, { allowTrailingSlash: true })) {
    return { ok: false, reason: 'invalid_request' };
  }

  return { ok: true };
}

function compareUtf8(left, right) {
  return Buffer.compare(Buffer.from(left, 'utf8'), Buffer.from(right, 'utf8'));
}

function responseCorpusFailure(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  if (hasOwn(value, 'corpus') && corpusDescriptorFailure(value.corpus)) return true;
  if (Array.isArray(value.corpus_freshness)) {
    return value.corpus_freshness.some(view => corpusDescriptorFailure(view?.corpus));
  }
  return false;
}

function responseSemantics(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  if (!Array.isArray(value.corpus_freshness) || !Array.isArray(value.hits)) return null;
  if (hasOwn(value, 'degraded') && value.mode !== 'hybrid') return { ok: false, reason: 'invalid_request' };

  const corpusIds = value.corpus_freshness.map(view => view?.corpus?.corpus_id);
  if (!corpusIds.every(id => typeof id === 'string')) return { ok: false, reason: 'invalid_request' };
  for (const view of value.corpus_freshness) {
    if (view.worktree_overlay === 'applied') {
      if (view.state?.status !== 'ready' || view.overlay_state?.status !== 'ready' || !view.worktree_id) {
        return { ok: false, reason: 'invalid_request' };
      }
    }
    if (view.freshness === 'partial' && view.state?.status !== 'updating') {
      return { ok: false, reason: 'invalid_request' };
    }
  }
  for (let index = 1; index < corpusIds.length; index += 1) {
    if (compareUtf8(corpusIds[index - 1], corpusIds[index]) >= 0) return { ok: false, reason: 'invalid_request' };
  }
  if (Number.isInteger(value.limit) && value.hits.length > value.limit) return { ok: false, reason: 'invalid_request' };

  for (let index = 0; index < value.hits.length; index += 1) {
    const hit = value.hits[index];
    if (!hit || typeof hit.snippet !== 'string') return { ok: false, reason: 'invalid_request' };
    if (!Number.isFinite(hit.score) || !corpusIds.includes(hit.corpus_id)) {
      return { ok: false, reason: 'invalid_request' };
    }
    if (corpusKindForId(hit.corpus_id) !== 'workspace_docs' && hit.doc_kind !== null) {
      return { ok: false, reason: 'invalid_request' };
    }
    const view = value.corpus_freshness[corpusIds.indexOf(hit.corpus_id)];
    if (hit.origin === 'worktree' && (view.worktree_overlay !== 'applied' || hit.checkout_id !== view.worktree_id)) {
      return { ok: false, reason: 'invalid_request' };
    }
    if (hit.snippet.length > contract.snippet.max_utf16_units) {
      return { ok: false, reason: 'invalid_request' };
    }
    if (!Number.isInteger(hit.start_line) || !Number.isInteger(hit.end_line)
      || hit.end_line < hit.start_line || hit.snippet_start_line !== hit.start_line
      || !Number.isInteger(hit.snippet_end_line)) {
      return { ok: false, reason: 'invalid_request' };
    }
    const newlines = (hit.snippet.match(/\n/g) ?? []).length;
    const sourceLines = newlines + (hit.snippet.length > 0 && !hit.snippet.endsWith('\n') ? 1 : 0);
    if (sourceLines > contract.snippet.max_lines) return { ok: false, reason: 'invalid_request' };
    if (hit.snippet_end_line !== Math.min(hit.end_line, hit.start_line + newlines)) {
      return { ok: false, reason: 'invalid_request' };
    }
    if (hit.snippet_truncated === false && hit.snippet_end_line !== hit.end_line) {
      return { ok: false, reason: 'invalid_request' };
    }
    if (index > 0) {
      const previous = value.hits[index - 1];
      if (previous.score < hit.score) return { ok: false, reason: 'invalid_request' };
      if (previous.score === hit.score) {
        const previousKey = [previous.corpus_id, previous.path];
        const currentKey = [hit.corpus_id, hit.path];
        for (let part = 0; part < 2; part += 1) {
          const order = compareUtf8(previousKey[part], currentKey[part]);
          if (order > 0) return { ok: false, reason: 'invalid_request' };
          if (order < 0) break;
          if (part === 1 && previous.chunk_index > hit.chunk_index) {
            return { ok: false, reason: 'invalid_request' };
          }
        }
      }
    }
  }
  return null;
}

export function validateUpsert(operation, value, corpusKind) {
  if (!hasOwn(contract.operations, operation) || !operation.endsWith('upsert')) {
    return { ok: false, reason: 'invalid_request' };
  }
  if (!isCorpusKind(corpusKind)) return { ok: false, reason: 'invalid_request' };

  const wireValidation = validate(operation, 'request', value);
  if (!wireValidation.ok) return wireValidation;
  for (const file of value.files) {
    const failure = wireEligibilityFailure(corpusKind, file);
    if (failure) return failure;
  }
  return { ok: true };
}

export function validate(operation, direction, value) {
  if (!hasOwn(contract.operations, operation)) return { ok: false, reason: 'invalid_request' };
  if (!['request', 'response', 'error'].includes(direction)) return { ok: false, reason: 'invalid_request' };
  try {
    assertSupportedSchema(schema, '#', new Set());
  } catch {
    return { ok: false, reason: 'internal_error' };
  }

  if (direction === 'request') return operationRequestValidation(operation, value);

  const definition = contract.operations[operation];
  const ref = definition[direction];
  const target = resolveRef(ref);
  if (!target) return { ok: false, reason: 'invalid_request' };
  const validated = validateSchema(target, value, { tolerateUnknown: true });
  if (!validated.ok) return { ok: false, reason: 'invalid_request' };
  if (direction === 'response') {
    if (responseCorpusFailure(value)) {
      return { ok: false, reason: 'invalid_request' };
    }
    const semantic = responseSemantics(value);
    if (semantic) return semantic;
  }
  return { ok: true };
}

export function validateRaw(operation, direction, bytes) {
  if (!hasOwn(contract.operations, operation)) return { ok: false, reason: 'invalid_request' };
  if (!['request', 'response', 'error'].includes(direction)) return { ok: false, reason: 'invalid_request' };

  if (direction === 'request' && contract.operations[operation].request === null) {
    const length = bytes instanceof Uint8Array || typeof bytes === 'string'
      ? (typeof bytes === 'string' ? Buffer.byteLength(bytes) : bytes.length)
      : (bytes instanceof ArrayBuffer ? bytes.byteLength : 0);
    return length === 0 ? { ok: true } : { ok: false, reason: 'invalid_request' };
  }

  const decoded = decodeJsonBytes(bytes, direction === 'request');
  if (!decoded.ok) return decoded;
  return validate(operation, direction, decoded.value);
}

function pathWorkspace(path) {
  const match = /^\/internal\/search\/v1\/workspaces\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\//.exec(path);
  return match ? match[1] : null;
}

function canonicalInternalPath(path) {
  if (typeof path !== 'string' || !path.startsWith('/internal/search/v1/workspaces/')) return false;
  if (path.includes('?') || path.includes('#') || path.includes('%')) return false;
  if (path.endsWith('/') || path.includes('//')) return false;
  const segments = path.split('/').slice(1);
  if (segments.some(segment => segment === '' || segment === '.' || segment === '..')) return false;
  return true;
}

function routeForPrivatePath(path, method) {
  if (!canonicalInternalPath(path)) return null;
  const privatePrefix = '/internal/search/v1/workspaces/';
  const afterWorkspace = path.slice(privatePrefix.length);
  const slash = afterWorkspace.indexOf('/');
  if (slash < 0) return null;
  const suffix = afterWorkspace.slice(slash);

  for (const [operation, definition] of Object.entries(contract.operations)) {
    if (definition.visibility !== 'both' && definition.visibility !== 'private') continue;
    const pattern = new RegExp(`^${definition.suffix.replace('/:corpus_id', '/[^/]+')}$`);
    if (!pattern.test(suffix)) continue;
    if (definition.method !== method) return null;
    return { operation, definition };
  }
  return null;
}

function decodeBase64Url(value) {
  if (typeof value !== 'string' || value.length === 0 || !/^[A-Za-z0-9_-]+$/.test(value)) return null;
  try {
    const bytes = Buffer.from(value, 'base64url');
    if (bytes.toString('base64url') !== value) return null;
    return bytes;
  } catch {
    return null;
  }
}

export function verifyAssertion(input) {
  const { key, header, method, path, body, now } = input ?? {};
  if (!(key instanceof Uint8Array) || !(body instanceof Uint8Array) || typeof header !== 'string' || typeof method !== 'string'
    || typeof path !== 'string' || typeof now !== 'number' || !Number.isInteger(now)) {
    return { ok: false, reason: 'internal_auth_invalid' };
  }
  if (header.includes(',') || header.trim() !== header) return { ok: false, reason: 'internal_auth_invalid' };
  const parts = header.split('.');
  if (parts.length !== 3 || parts[0] !== contract.assertion.version) {
    return { ok: false, reason: 'internal_auth_invalid' };
  }
  const [, encodedClaims, encodedMac] = parts;
  const claimsBytes = decodeBase64Url(encodedClaims);
  const macBytes = decodeBase64Url(encodedMac);
  if (!claimsBytes || !macBytes || macBytes.length !== 32) return { ok: false, reason: 'internal_auth_invalid' };

  let claims;
  try {
    claims = parseJsonStrict(new TextDecoder('utf-8', { fatal: true }).decode(claimsBytes));
  } catch {
    return { ok: false, reason: 'internal_auth_invalid' };
  }
  if (!claims || typeof claims !== 'object' || Array.isArray(claims)) return { ok: false, reason: 'internal_auth_invalid' };
  const claimKeys = Object.keys(claims).sort();
  if (canonical(claimKeys) !== canonical(['exp', 'scope', 'workspace_id'])) {
    return { ok: false, reason: 'internal_auth_invalid' };
  }
  if (typeof claims.workspace_id !== 'string'
    || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(claims.workspace_id)
    || typeof claims.scope !== 'string'
    || !contract.auth.capabilities.includes(claims.scope)
    || !Number.isInteger(claims.exp)) {
    return { ok: false, reason: 'internal_auth_invalid' };
  }

  if (method !== method.toUpperCase()) return { ok: false, reason: 'internal_auth_invalid' };
  const route = routeForPrivatePath(path, method);
  if (!route) return { ok: false, reason: 'internal_auth_invalid' };

  const workspaceFromPath = pathWorkspace(path);
  if (!workspaceFromPath) return { ok: false, reason: 'internal_auth_invalid' };

  const bodyBytes = body instanceof Uint8Array ? body : (typeof body === 'string' ? Buffer.from(body, 'utf8') : Buffer.alloc(0));
  if (method === 'GET' && bodyBytes.length !== 0) return { ok: false, reason: 'internal_auth_invalid' };
  const bodyHash = createHash('sha256').update(bodyBytes).digest('hex');
  const macInput = Buffer.from(`${contract.assertion.version}\n${encodedClaims}\n${method}\n${path}\n${bodyHash}`, 'utf8');
  const expectedMac = createHmac('sha256', Buffer.from(key)).update(macInput).digest();

  if (macBytes.length !== expectedMac.length || !timingSafeEqual(macBytes, expectedMac)) {
    return { ok: false, reason: 'internal_auth_invalid' };
  }

  if (claims.workspace_id !== workspaceFromPath) return { ok: false, reason: 'internal_scope_forbidden' };
  if (claims.scope !== route.definition.capability) return { ok: false, reason: 'internal_scope_forbidden' };
  if (!(now < claims.exp && claims.exp <= now + contract.limits.assertion_ttl_seconds)) {
    return { ok: false, reason: 'internal_auth_invalid' };
  }

  return { ok: true };
}
