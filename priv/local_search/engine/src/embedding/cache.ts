// Workspace-local document-vector cache.
//
// Keys are hashes over the pinned embedding tuple plus the formatted document
// text, so no document text is stored in SQLite. A cached row is reused only
// if it still belongs to the pinned tuple, has the pinned byte width, is
// finite and is unit-normalized; anything else is deleted and recomputed.

import { createHash } from 'node:crypto';
import type { WorkspaceStore } from '../storage/workspace';
import { LOCAL_EMBEDDING, type EmbeddingProfile } from './profile';

const NORM_TOLERANCE = 1e-3;

export class DocumentVectorCache {
  private readonly store: WorkspaceStore;
  private readonly nowIso: () => string;

  constructor(
    store: WorkspaceStore,
    nowIso: () => string,
    private readonly profile: EmbeddingProfile = LOCAL_EMBEDDING,
  ) {
    this.store = store;
    this.nowIso = nowIso;
  }

  keyFor(formattedText: string): string {
    return createHash('sha256')
      .update(this.profile.model, 'utf8')
      .update('\u0000')
      .update(String(this.profile.dimensions), 'utf8')
      .update('\u0000')
      .update(this.profile.instruction_version, 'utf8')
      .update('\u0000')
      .update(formattedText, 'utf8')
      .digest('hex');
  }

  get(key: string): Float32Array | null {
    const entry = this.store.getCacheEntry(key);
    if (!entry) return null;
    if (entry.model !== this.profile.model
      || entry.dimensions !== this.profile.dimensions
      || entry.instruction_version !== this.profile.instruction_version
      || entry.vector.byteLength !== this.profile.dimensions * 4) {
      this.store.deleteCacheEntry(key);
      return null;
    }

    const copy = new Uint8Array(entry.vector);
    const vector = new Float32Array(copy.buffer, 0, this.profile.dimensions);
    let norm = 0;
    for (const value of vector) {
      if (!Number.isFinite(value)) {
        this.store.deleteCacheEntry(key);
        return null;
      }
      norm += value * value;
    }
    const magnitude = Math.sqrt(norm);
    if (!Number.isFinite(magnitude) || Math.abs(magnitude - 1) > NORM_TOLERANCE) {
      this.store.deleteCacheEntry(key);
      return null;
    }
    return vector;
  }

  putCacheEntries(entries: readonly { key: string; vector: Float32Array }[]): void {
    if (entries.length === 0) return;
    const nowIso = this.nowIso();
    const prepared = entries.map(({ key, vector }) => {
      if (vector.length !== this.profile.dimensions) throw new Error('invalid cached vector length');
      const bytes = new Uint8Array(vector.byteLength);
      bytes.set(new Uint8Array(vector.buffer, vector.byteOffset, vector.byteLength));
      return {
        key,
        ...this.profile,
        vector: bytes,
      };
    });
    this.store.putCacheEntries(prepared, nowIso);
  }
}
