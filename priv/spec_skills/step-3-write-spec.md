# Step 3 — Write Final `spec.md`

You are writing the final, implementation-ready `spec.md` that an unattended coding and review harness (`factory-harness`) will execute.

**Hard boundary:** Inspect the target repository **read-only**. Do NOT modify, create, or delete any file inside the target repository. Write ONLY `spec.md` inside the thread's `spec_dir`.

## 1. Reconcile Inputs & Ground Every Fact

1. Read `proposal.md` and `critique.md` (when present) completely.
2. Spot-check the real target repository for any file path, symbol name, constant, schema field, or test command you pin in `spec.md`.
3. **Reconcile every critique finding:**
   - Adopt every `CR-M*` (Must Address) finding into the requirements, contracts, or checks.
   - Apply every `CR-D*` (Decision) choice cleanly.
   - Triage `CR-S*` (Should Address) and `CR-C*` (Consider) pragmatically: adopt those with clear net value within scope, or record a one-line disposition (`deferred` / `declined` with rationale) in `## Pre-mortem & Notes`.
   - Make `spec.md` read as one clean, unified specification—not a stitched-together debate.
4. **Apply the Outcome Contract (Hard Shell, Soft Center):**
   - Pin external/observable interfaces, per-state results, error/refusal codes, boundary inequalities, failure atomicity, security invariants, and concrete worked examples (`input -> whole expected output`).
   - Delete Soft Center prescriptions (private helper names, step-by-step edit choreography, test fixture layout, generic idioms).
   - Leave ZERO open questions.

## 2. Write `spec.md`

Write `spec.md` into `spec_dir` starting with a level-1 `#` heading on line 1, using these clear, harness-friendly sections:

```markdown
# <Clear Feature Title>

## Summary & Goal
2–4 sentences: what is missing or broken, what changes, and the concrete observable outcome when complete.

## Requirements
- **REQ-1:** <observable, automatable behavior with exact boundary semantics>
- **REQ-2:** ...

## Must fail if
Explicit negative, refusal, and edge-case behaviors that MUST be rejected or handled safely:
- **Empty / zero / missing:** <exact input -> exact error/result and no-op guarantee>
- **Refused / unauthorized:** <exact condition -> exact refusal/status>
- **Boundaries & duplicates:** <exact limit / retry / invalid transition behavior>
- **Security & failure atomicity:** <invariants preserved if an operation fails midway>

## Contracts & Worked Examples
Compact tables or signatures for the Hard Shell only (exact exported names, parameters, defaults, return shapes per state, error codes, and outcome/precedence tables when applicable).

Worked examples (`input -> whole expected output`, grounded in verified repo types/literals):
- `<call or request>` -> `<exact full expected result>` (not `<tempting near-miss>` when helpful)
- `<refusal input>` -> `<exact refusal result; unchanged state>`

## Files to change
Verified repository-relative paths (mark new files explicitly):
- `<exact/path>` — modify | create — <responsibility>
- **Reuse:** `<existing/helper/path>` — <what to reuse and what not to copy>

## Must keep working
Existing behaviors, callers, routes, or invariants that must not regress.

## Checks
Exact, runnable verification commands from the repository root (plus focused new tests to cover `REQ-1`..`REQ-N` and `Must fail if` cases):
- `<exact test / compile / typecheck / lint command>`

## Pre-mortem & Notes
- **PM-1:** <credible failure mechanism> — Disposition: <covered by REQ-n / Check / accepted risk>.
- **Critique reconciliation:** `CR-M1` adopted; `CR-S1` deferred (<one-line reason>). (Omit if no critique.)
- **Deliberate omissions:** <what is intentionally out of scope>.
```

Make `spec.md` crisp, complete, and directly runnable by `factory-harness` without human clarification.
