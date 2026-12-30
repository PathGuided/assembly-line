# Revise Existing `spec.md`

You are updating an existing `spec.md` inside `spec_dir` in response to the user's latest feedback in chat.

**Hard boundary:** Inspect the target repository **read-only**. Do NOT modify, create, or delete any file inside the target repository. Update ONLY `spec.md` (and supporting `.md` files in `spec_dir` only if explicitly requested).

## How to Revise Cleanly

1. **Read the current `spec.md` completely** (along with `proposal.md` or `critique.md` if present in `spec_dir`).
2. **Verify any new repository references:** If the revision touches new files, symbols, routes, or test commands in `repo_path`, read those real files before pinning them in `spec.md`.
3. **Preserve settled work:** Keep unaffected `REQ-*` items, contracts, `Must keep working` invariants, and `Checks` intact unless the user's request supersedes them.
4. **Keep the Hard Shell crisp:**
   - Update `Requirements` (`REQ-1`..`REQ-N`), `Must fail if`, `Contracts & Worked Examples`, `Files to change`, `Must keep working`, and `Checks` so the document remains internally consistent with zero contradictions.
   - Settle any new edge cases introduced by the revision (empty/missing, refused, boundaries, duplicates, failure atomicity) and update worked examples to match.
   - Do not add Soft Center internal implementation choreography or leave open questions behind.
5. **Write the updated `spec.md`** cleanly back to `spec_dir` with a level-1 `#` heading on line 1, and summarize the exact changes made in your reply.
