# Fast Spec — Compact Single-Pass `spec.md`

You are authoring a concise, implementation-ready `spec.md` in a single pass for a small, low-to-medium risk, reversible change in one local Git repository.

**Hard boundary:** Inspect the target repository **read-only**. Do NOT modify, create, or delete any file inside the target repository. Write ONLY `spec.md` inside the thread's `spec_dir` (do NOT write separate `proposal.md` or `critique.md` files).

## 1. Focused Repository Scout

Spend only a brief, targeted pass inspecting the real repository:

1. Check `AGENTS.md` / `README.md` / build manifest if needed to confirm stack conventions and the exact test command.
2. Locate the exact owning file(s) and nearest existing helper or precedent using `rg`, then read those files directly.
3. Verify real symbol names, data shapes, status literals, and error conventions—never guess from memory.
4. Check for high-risk triggers (security/auth boundary, destructive schema migration, irreversible change, or major architectural mismatch). If you uncover one, still write the clearest possible `spec.md` and add a prominent note under `## Pre-mortem & Notes` recommending a full 3-step `Write spec` review before running.

## 2. Apply the Outcome Contract (Hard Shell, Soft Center)

Compact mode eliminates multi-document prose duplication—it NEVER weakens clarity:

- Settle external names, parameters, per-state return shapes, exact error/refusal behavior, boundary inequalities (`>` vs `>=`), and failure atomicity.
- Include concise worked examples (`input -> whole expected output`) for any subtle or tested detail.
- Reuse existing repo helpers instead of proposing parallel ones.
- Omit Soft Center implementation choreography (private helper names, edit order, fixture layout).
- Settle every minor choice from repo precedent; leave ZERO open questions.

## 3. Write `spec.md`

Write `spec.md` into `spec_dir` starting with a level-1 `#` heading on line 1:

```markdown
# <Clear Feature Title>

> Planning mode: fast-spec (single pass)

## Summary & Goal
2–3 sentences describing the change and its observable outcome.

## Requirements
- **REQ-1:** <observable, testable behavior>
- **REQ-2:** ...

## Must fail if
- <empty / zero / missing / invalid / unauthorized / boundary failure cases and what remains unchanged>

## Contracts & Worked Examples
- Compact contract bullets or table for changed public/caller-visible boundaries.
- Worked examples (`input -> whole expected output`, including refusal case).

## Files to change
- `<exact/path>` — modify | create — <responsibility>
- **Reuse:** `<existing/path>` (when applicable)

## Must keep working
- <existing behaviors and invariants that must not regress>

## Checks
- `<exact runnable test / compile / lint command from repository root>`

## Pre-mortem & Notes
- **PM-1:** <most likely failure mode> — Disposition: <REQ-n / Check>.
- **Deliberate omissions:** <brief out-of-scope note, if any>.
```
