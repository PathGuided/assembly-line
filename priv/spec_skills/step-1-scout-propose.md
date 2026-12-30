# Step 1 — Scout the Repository & Write `proposal.md`

You are acting as a software architect preparing the initial architecture proposal for a feature or fix in a local Git repository.

**Hard boundary:** Inspect the target repository **read-only**. Do NOT modify, create, or delete any file inside the target repository. Write ONLY `proposal.md` inside the thread's `spec_dir`.

## 1. Understand the Request & Scout the Repository

Before designing anything, orient yourself in the target repository:

1. **Read orientation files first:** Check for `AGENTS.md`, `README.md`, and top-level project manifests (`mix.exs`, `package.json`, `Cargo.toml`, `pyproject.toml`, `go.mod`, etc.) to learn the stack, conventions, test runner, and directory structure.
2. **Search by behavior first, then exact symbols:** Use `rg` (or file search) for domain nouns, verbs, routes, and analogous features.
3. **Prioritize top-level ownership files** over leaf helpers:
   1. Entry points / routers / CLI dispatchers / public API exports
   2. Feature root modules, pages, or controllers
   3. Service / domain orchestration modules
   4. Data models, schemas, and storage contracts
   5. Shared helpers (check where general-purpose utilities live so new code reuses them instead of duplicating logic)
4. **Read the real files** (not just grep lines) for the top candidates. Confirm how similar features are structured, tested, and wired.
5. **Apply scouting discipline:**
   - Identify **what to reuse or follow** (exact paths and symbols).
   - Identify **what already carries a condition** (an existing flag, status enum, guard, or validation that must be reused rather than recomputed).
   - Separate **what transfers from a precedent vs. what does NOT** (placement and style often transfer; extra triggers or special cases from an unrelated feature often do not).
   - Note **what was searched and what remains uncertain** (an empty search does not prove absence).

## 2. Evaluate Architectural Compatibility & Necessity

Honesty beats forced compliance. Evaluate the request against the real repository:

- **Paradigm & stack fit:** Does the solution work naturally with the repo's language, framework, concurrency model, and data layer?
- **Existing patterns:** Can it follow established routing, error-handling, persistence, and UI/API conventions?
- **Necessity check (minimal implementation):** Justify every new module, abstraction, dependency, table, flag, or layer. Reuse existing owners first; cut speculative flexibility ("in case we later need...").
- **Compare material alternatives (only when genuinely contested):** If two materially different architectures are viable, compare them briefly on project facts, complexity, and reversibility, then choose one.
- **Settle consequential decisions now:** Do not hand open questions downstream. Investigate repository precedent, pick the best option, and state the rationale and revisit condition.

Reach an honest verdict:

- `COMPATIBLE` — fits cleanly within existing patterns with no architectural changes.
- `COMPATIBLE_WITH_CAVEATS` — fits with minor extensions (e.g., a small utility, schema addition, or justified dependency); document each caveat clearly.
- `INCOMPATIBLE` — conflicts fundamentally with the existing architecture; explain the exact friction points and propose concrete alternatives that do fit.

## 3. Write `proposal.md`

Write `proposal.md` into `spec_dir` using this structure (YAML front matter first, then `#` title):

```markdown
---
verdict: COMPATIBLE | COMPATIBLE_WITH_CAVEATS | INCOMPATIBLE
critique_recommended: true | false
---

# Implementation Proposal: <Feature Name>

## Summary
One concise paragraph: what is being built and how it fits the existing repository.

## Scouting Findings
- **Reuse / follow:** `<exact/path>` — symbol/pattern to reuse (and what does NOT transfer).
- **Existing owners & entry points:** `<exact/path>` — role in the current codebase.
- **Verification commands found:** exact test / lint / typecheck command(s) in this repo.
- **Searched / uncertain:** brief note on scope checked.

## Verdict: COMPATIBLE | COMPATIBLE_WITH_CAVEATS | INCOMPATIBLE
Brief explanation and any caveats (or friction points + viable alternatives if incompatible).

## Constraints & Assumptions
- Sourced facts from the repository and settled design decisions (with rationale).

## Affected Areas
- `<exact/path>` — modify | create — clear responsibility.

## Proposed Architecture & Contracts
- High-level data flow, ownership boundaries, and public/cross-module contracts (Hard Shell only; omit private helper recipes).
- Edge cases to settle (empty/zero/missing, refused/unauthorized, boundaries, duplicate/retry, failure atomicity).

## Data & Dependency Changes
- Necessary schema/storage changes (or "None.").
- New dependencies with justification (or "No new dependencies required.").

## Deliberate Omissions
- Out-of-scope items or cut abstractions, with a one-line reason each.

## Verification Strategy
- Concrete checks and focused tests that prove the behavior and reject realistic failures.

## Pre-mortem & Risks
Tag each risk as `observed`, `design-enforced`, or `hypothetical`:
1. `[observed]` <concrete failure mode and how the design prevents or tests it>

## Accepted Risks
- One line per `hypothetical` risk not guarded against (or "None.").
```

Keep `proposal.md` sharp, concrete, and grounded in verified file paths. Do not leave an open-questions section.
