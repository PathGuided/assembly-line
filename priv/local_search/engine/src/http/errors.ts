// Canonical v1 error rendering and status mapping.
//
// Reasons and messages come from the read-only kit. Unknown reasons collapse to
// internal_error so an adapter bug cannot invent a public wire dialect.

import contract from '../../contracts/v1/contract.json';
import { renderError } from '../../contracts/v1/validate.mjs';

const STATUS_BY_REASON = (contract as any).errors.status_by_reason as Record<string, number>;

export function statusForReason(reason: string): number {
  return Object.prototype.hasOwnProperty.call(STATUS_BY_REASON, reason)
    ? STATUS_BY_REASON[reason]
    : 500;
}

export function canonicalError(reason: string): { status: number; body: unknown } {
  return { status: statusForReason(reason), body: renderError(reason) };
}
