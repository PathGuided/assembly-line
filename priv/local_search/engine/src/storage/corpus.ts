// Portable corpus identity derived from the verified workspace and the
// canonical contract's corpus patterns. No caller-supplied path is used.

import contract from '../../contracts/v1/contract.json';

export type CorpusKind = 'code' | 'architecture' | 'workspace_docs';

export interface CorpusDescriptor {
  workspace_id: string;
  corpus_id: string;
  corpus_kind: CorpusKind;
  repo_id: string | null;
  checkout_id: string | null;
}

const CORPORA = (contract as any).corpora as Record<string, any>;

function descriptorFor(
  workspaceId: string,
  corpusId: string,
  kind: CorpusKind,
  repoId: string | null,
  checkoutId: string | null,
): CorpusDescriptor {
  return {
    workspace_id: workspaceId,
    corpus_id: corpusId,
    corpus_kind: kind,
    repo_id: repoId,
    checkout_id: checkoutId,
  };
}

export function corpusDescriptor(workspaceId: string, corpusId: string): CorpusDescriptor | null {
  if (typeof workspaceId !== 'string' || typeof corpusId !== 'string') return null;

  const docs = CORPORA.workspace_docs;
  if (docs && corpusId === docs.corpus_id) {
    return descriptorFor(workspaceId, corpusId, 'workspace_docs', null, null);
  }

  for (const kind of ['code', 'architecture'] as const) {
    const pattern = CORPORA[kind]?.corpus_id_pattern;
    if (typeof pattern !== 'string') continue;
    if (!new RegExp(pattern, 'u').test(corpusId)) continue;
    const prefix = `${kind}~`;
    const suffix = '~main';
    const repoId = corpusId.slice(prefix.length, corpusId.length - suffix.length);
    return descriptorFor(workspaceId, corpusId, kind, repoId, 'main');
  }

  return null;
}
