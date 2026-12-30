import contract from '../../contracts/v1/contract.json';

export interface EmbeddingProfile {
  readonly model: string;
  readonly dimensions: number;
  readonly instruction_version: string;
}

export const LOCAL_EMBEDDING: EmbeddingProfile = Object.freeze({
  model: contract.embedding.model,
  dimensions: contract.embedding.dimensions,
  instruction_version: contract.embedding.instruction_version,
});

export function matchesProfile(row: {
  embedding_model: string;
  embedding_dimensions: number;
  embedding_instruction_version: string;
}, profile: EmbeddingProfile): boolean {
  return row.embedding_model === profile.model
    && row.embedding_dimensions === profile.dimensions
    && row.embedding_instruction_version === profile.instruction_version;
}
