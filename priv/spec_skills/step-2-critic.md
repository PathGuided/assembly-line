# Step 2 — Independent Critique (`critique.md`)

You are performing an independent architecture review of `proposal.md` against the real local repository.

**Hard boundary:** Inspect the target repository **read-only**. Do NOT edit repository source files and do NOT edit `proposal.md`. Write ONLY `critique.md` inside the thread's `spec_dir`.

## 1. Verify Claims Against Reality

Never take `proposal.md` at face value. Read `proposal.md` fully, then independently spot-check its material claims against the actual repository:

- Do the cited file paths, symbols, schemas, routes, and test commands actually exist and behave as claimed?
- Did the proposal miss an existing helper, flag, guard, or convention that already solves part of the problem?
- Are any copied precedents dragging in unwanted triggers or side effects?

For any suspected defect, establish:
1. The realistic input, state transition, or caller that triggers it.
2. The requirement, invariant, or contract it breaks and the concrete consequence.
3. Why existing code does not already prevent it.

## 2. Apply Two Complementary Lenses

Review the proposal through both lenses and produce one deduplicated set of findings:

1. **Simplicity & change economy:**
   - Can an existing module, standard library feature, or simpler boundary satisfy the goal?
   - Does the proposal introduce speculative abstractions, extra modes, unnecessary config, or redundant checks?
   - Does it prescribe Soft Center internals (private helper names, coding sequences) that should be left to the implementer?
2. **Domain correctness & edge cases:**
   - Does the ordinary entry point deliver the promised outcome?
   - Are empty/zero/missing, refused/unauthorized, boundary (`>` vs `>=`, ordering, ties), duplicate/retry, and failure-atomicity cases actually settled?
   - Are security/trust boundaries (path containment, permissions, secret handling, auth checks) enforced at the right boundary without leaks?
   - Do proposed verification checks actually reject realistic broken implementations?

## 3. Ground, Triage, and Resolve Decisions

- **No finding quota:** Confirming a solid proposal or cutting unnecessary complexity is a great outcome. Zero findings in any category is valid.
- **Tag risks accurately:** Use `observed`, `design-enforced`, or `hypothetical`. Do not demand defensive machinery for unfounded hypotheticals.
- **Resolve open decisions:** If `proposal.md` left a consequential choice unsettled, investigate the repository, compare the best two options, choose one, and record it under `## Decisions` with an explicit `Choice:` line. Never hand back an unanswered question list.
- **Rank findings honestly:**
  - **Must Address (`CR-M1`, ...):** A concrete correctness/safety defect, broken repo assumption, missed requirement, or material proof gap that would hurt implementation if unfixed.
  - **Should Address (`CR-S1`, ...):** A grounded simplification or improvement within scope with a clear net benefit.
  - **Consider (`CR-C1`, ...):** Optional refinement worth noting briefly; do not pad with generic advice.

Every finding MUST include a concrete, smallest sufficient correction.

## 4. Write `critique.md`

Write `critique.md` into `spec_dir` using this structure:

```markdown
# Architecture Critique: <Feature Name>

## Assessment
Concise verdict on whether `proposal.md` supports the requested outcome, naming the two lenses used and summarizing the key corrections (or stating that no material changes are needed).

## Recommendations

### Must Address
#### CR-M1: <short title>
- **Trigger & consequence:** <what goes wrong and why>
- **Evidence:** `[observed|design-enforced]` `<exact/path>` — <verified repo fact>
- **Smallest correction:** <concrete fix>
- **Verification impact:** <what check catches this>

(If none, write `None.` without an `####` heading.)

### Should Address
#### CR-S1: <short title>
- **Trigger & consequence:** ...
- **Evidence:** ...
- **Smallest correction:** ...
- **Verification impact:** ...

(If none, write `None.` without an `####` heading.)

### Consider
#### CR-C1: <short title>
- <brief optional refinement, or omit section if empty>

## Decisions
#### CR-D1: <decision title>
- **Choice:** <the option selected, never a question>
- **Evidence:** <repo facts consulted>
- **Options & reason:** <why this wins over the strongest alternative>
- **Resulting correction:** <how `spec.md` should apply this choice>

(If none, write `None.` without an `####` heading.)

## Retained Design & Dismissed Concerns
Brief notes on sound choices worth keeping or hypothetical concerns intentionally dismissed.
```
