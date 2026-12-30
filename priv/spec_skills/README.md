# Bundled Spec-Writing Skills

These standalone Markdown skills are bundled with Factory Harness UI to guide local planning CLIs (`claude`, `codex`, `agy`) through disciplined, repository-grounded specification authoring.

Adapted from the public [PathGuided/spec-writing](https://github.com/PathGuided/spec-writing) methodology (MIT-licensed) for standalone, local-first Git repositories with zero external tooling dependencies.

## Included Skills

- `outcome-contract.md` — Core specification contract (**Hard Shell, Soft Center**): what a spec must settle explicitly vs. what it must leave to the implementer.
- `step-1-scout-propose.md` — Full lifecycle Step 1: read-only repository scouting, compatibility check, and `proposal.md` authoring.
- `step-2-critic.md` — Full lifecycle Step 2: independent critique of `proposal.md` against the real repository, writing `critique.md`.
- `step-3-write-spec.md` — Full lifecycle Step 3: reconciling `proposal.md` and `critique.md` into an actionable `spec.md` ready for `factory-harness`.
- `fast-spec.md` — Compact single-pass workflow for small, low-to-medium risk, reversible changes: scouts target files and writes `spec.md` directly.
- `revise-spec.md` — Targeted follow-up revisions to an existing `spec.md` based on user feedback in chat.
