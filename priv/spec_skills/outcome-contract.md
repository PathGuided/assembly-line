# Outcome Contract — What a Spec Must Settle

Write specs that an unattended coding agent can implement and verify without guessing. Every rule below prevents two plausible implementations from silently disagreeing.

## Hard Shell, Soft Center (Pin the outside, leave the inside)

Pin every external, caller-observable, user-observable, or test-observable boundary (**Hard Shell**). Stay deliberately hands-off inside owned files (**Soft Center**).

| Must Settle (Hard Shell) | Leave to the Implementer (Soft Center) |
| --- | --- |
| Exported module/function names, routes, CLI flags, parameters, and defaults | Private helper names and internal decomposition |
| Exact result for every state: success, empty/zero, missing/absent, refused/unauthorized, and error | Internal loops, temporary variables, and local data structures |
| Error / refusal codes, HTTP or exit codes, and what remains unchanged after a failure (atomicity / no-op) | Step-by-step edit order inside a file |
| Exact boundary inequalities (`>` vs. `>=`, `<` vs. `<=`), sort order, and tie-breaking | How test helpers and fixtures are factored |
| Duplicate, retry, and idempotency behavior | Ordinary language idioms |
| Observable security and trust-boundary invariants (path containment, symlink refusal, file modes `0600`/`0700`, secret redaction, pre-I/O validation) | Unconstrained implementation choreography |
| Existing repository helpers, flags, or patterns to reuse (with exact file paths) | Inventing parallel helpers for solved problems |

## Mandatory Edge-Case Checklist

Before finalizing any spec, explicitly settle every applicable category:

1. **Empty / zero / missing:** What happens on empty string, whitespace-only input, empty list, `0`, `nil`/`null`, or a missing file/record? Distinguish a missing field from a field explicitly set to `null` or `0`.
2. **Refused / unauthorized:** Who or what is blocked, what exact status/error is returned, and what side effects MUST NOT occur?
3. **Boundaries & ordering:** State inclusive vs. exclusive limits (`<=` vs. `<`), max lengths, pagination/truncation rules, sort keys, and tie-breakers.
4. **Duplicate / retry / concurrency:** What happens if the same action is submitted twice, retried after partial failure, or triggered concurrently?
5. **Failure atomicity:** If an operation fails partway through, confirm committed state and unrelated files stay intact.
6. **Outcome tables for classifiers & multi-state views:** Whenever code classifies inputs/errors into actions (proceed, retry, fall back, block) or chooses among multiple UI states (loading, empty, error, partial, active), include a complete table with:
   - a row for **every other / unknown / corrupt / unexpected** signal (never leave "everything else" implicit), and
   - explicit precedence when multiple conditions hold at once.

## Give Concrete Worked Examples

Prose alone rarely settles edge behavior. For any detail a test or reviewer will check, include a concise worked example (`input -> whole expected output`) plus the refusal case:

- **Verify against the real repository first:** Check actual exported names, status literals, and data shapes in the repo—never invent literals from memory.
- **Give the whole result:** Include every relevant field for that state (`%{ok: false, code: :invalid_input}`, not just "returns an error").
- **Name credible near-misses when helpful:** e.g., *"returns the map directly, not `{:ok, map}`"*.
- **Cover re-entry for stateful behavior:** When something is persisted, cached, replaced, or deleted, include a second-call example (`write -> read -> delete -> read`) proving no stale state remains.
- **Never contradict another valid reading:** Only pin what the requirements actually require.

## Anti-Hallucination & Soft-Center Deletion

- **Ground every pinned path and symbol:** Only cite file paths, function names, constants, or test commands verified in the repository (or explicitly marked as *new*).
- **Delete Soft Center prescriptions:** Before saving, remove instructions dictating private helper names, line-by-line coding sequences, fixture factory names, or generic language idioms unless an actual constraint requires them.
- **Settle open questions now:** Never leave an "Open Questions" section for the implementer. Investigate the repository, pick the option that best fits existing precedent and is cheapest to reverse, and record the rationale.
