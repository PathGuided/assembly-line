import { createHash } from 'node:crypto';
import type { DocumentVectorCache } from './cache';
import type { LocalHttpEmbeddingProvider } from './local-provider';

const MAX_QUERIES = 4096;

export class EmbeddingService {
  private readonly queries = new Map<string, Float32Array>();

  constructor(private readonly provider: LocalHttpEmbeddingProvider) {}

  get profile() {
    return this.provider.profile;
  }

  async documentVectors(cache: DocumentVectorCache, texts: readonly string[]): Promise<Float32Array[]> {
    const vectors = new Map<string, Float32Array>();
    const misses = new Map<string, string>();
    for (const text of texts) {
      if (vectors.has(text) || misses.has(text)) continue;
      const key = cache.keyFor(text);
      const vector = cache.get(key);
      if (vector) vectors.set(text, vector);
      else misses.set(text, key);
    }

    // Save each successful batch before starting the next so an interruption
    // only costs the current batch of work.
    const inputs = Array.from(misses.keys());
    if (inputs.length) {
      await this.provider.embedDocuments(inputs, (start, batch) => {
        cache.putCacheEntries(batch.map((vector, offset) => {
          const text = inputs[start + offset];
          vectors.set(text, vector);
          return { key: misses.get(text)!, vector };
        }));
      });
    }
    return texts.map((text) => vectors.get(text)!);
  }

  async queryVector(text: string, workspaceId: string): Promise<{ vector: Float32Array; cached: boolean }> {
    // Queries stay in memory only. The application supplies the model's prefix.
    const key = createHash('sha256').update(workspaceId).update('\0').update(text).digest('hex');
    const cached = this.queries.get(key);
    const vector = cached ?? await this.provider.embedQuery(text);
    this.queries.delete(key);
    this.queries.set(key, vector);
    if (this.queries.size > MAX_QUERIES) this.queries.delete(this.queries.keys().next().value!);
    return { vector, cached: Boolean(cached) };
  }
}
