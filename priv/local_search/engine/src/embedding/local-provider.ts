import { LOCAL_EMBEDDING } from './profile';
export class EmbeddingError extends Error {
  constructor(readonly reason: 'embedding_unavailable' | 'embedding_provider_mismatch' | 'upstream_bad_response') {
    super(reason);
  }
}

const BATCH_SIZE = 32;
const MAX_RESPONSE_BYTES = 512 * 1024;

// Bun also consults HTTP_PROXY for numeric loopback targets, including through
// node:http. Fail closed if a proxy could receive documents or a bearer token.
function proxyEnabled(): boolean {
  return Object.entries(process.env)
    .some(([name, value]) => /^(https?|all)_proxy$/i.test(name) && Boolean(value));
}

function parseVectors(payload: {
  model?: unknown;
  dimensions?: unknown;
  embeddings?: unknown;
} | null, count: number): Float32Array[] {
  if (payload?.model !== LOCAL_EMBEDDING.model || payload.dimensions !== LOCAL_EMBEDDING.dimensions
      || !Array.isArray(payload.embeddings) || payload.embeddings.length !== count) {
    throw new EmbeddingError('embedding_provider_mismatch');
  }
  return payload.embeddings.map((row: unknown) => {
    if (!Array.isArray(row) || row.length !== LOCAL_EMBEDDING.dimensions
        || !row.every(Number.isFinite) || Math.abs(Math.hypot(...row) - 1) > 1e-3) {
      throw new EmbeddingError('embedding_provider_mismatch');
    }
    return Float32Array.from(row);
  });
}

export class LocalHttpEmbeddingProvider {
  readonly profile = LOCAL_EMBEDDING;

  constructor(private readonly options: { url: URL; token: string } | null) {}

  async embedQuery(text: string): Promise<Float32Array> {
    const [vector] = await this.batch('query', [text], AbortSignal.timeout(12_000));
    return vector;
  }

  async embedDocuments(
    texts: readonly string[],
    onBatch: (start: number, vectors: Float32Array[]) => void,
  ): Promise<Float32Array[]> {
    const signal = AbortSignal.timeout(35_000);
    const vectors: Float32Array[] = [];
    // Elixir schedules these as interruptible EXLA batches. Persist
    // each completed batch before a possible timeout.
    for (let start = 0; start < texts.length; start += BATCH_SIZE) {
      const inputs = texts.slice(start, start + BATCH_SIZE);
      const batch = await this.batch('document', inputs, signal);
      onBatch(start, batch);
      vectors.push(...batch);
    }
    return vectors;
  }

  private async batch(kind: 'query' | 'document', inputs: readonly string[], signal: AbortSignal) {
    if (!this.options || proxyEnabled()) throw new EmbeddingError('embedding_unavailable');

    const { url, token } = this.options;
    const endpoint = new URL('http://127.0.0.1');
    endpoint.port = url.port;
    endpoint.pathname = url.pathname;
    let response: Response;
    try {
      response = await fetch(endpoint, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ kind, inputs }),
        signal,
        redirect: 'error',
      });
    } catch {
      throw new EmbeddingError('embedding_unavailable');
    }
    if (!response.ok) {
      await response.body?.cancel();
      throw new EmbeddingError('embedding_unavailable');
    }
    try {
      const chunks: Uint8Array[] = [];
      let size = 0;
      if (!response.body) throw new EmbeddingError('upstream_bad_response');
      for await (const chunk of response.body) {
        size += chunk.byteLength;
        if (size > MAX_RESPONSE_BYTES) throw new EmbeddingError('upstream_bad_response');
        chunks.push(chunk);
      }
      return parseVectors(JSON.parse(Buffer.concat(chunks).toString('utf8')), inputs.length);
    } catch (error) {
      if (error instanceof EmbeddingError) throw error;
      throw new EmbeddingError('upstream_bad_response');
    }
  }
}
