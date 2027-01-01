---
name: journey-document
description: Deep-trace a single registered JRNY-### user journey across every repository, surface, seam, and exit.
---

Trace the requested `JRNY-###` journey across every repository it touches and write/update `journeys/<JRNY-###>/journey.json` alongside any referenced `surfaces/<slug>/surface.json` records.

## Required Fields
- **Steps (`steps[]`):** ordered by integer `order` (`1, 2, 3...`), each referencing a canonical `screen_id` (`SCRN-###`) and `surface_id`, exact `trigger_cta`, `context_established`, `context_required`, `citations` (`repo:path:line`), and any `exits[]` (error, auth redirect, cancel, back).
- **Seams (`seams[]`):** every transition that crosses a repository boundary, auth/session boundary, or external channel (`email`, `stripe`, `oauth`, `webhook`), explicitly listing `context_established`, `context_required`, `context_lost`, `risk_severity` (`low` | `medium` | `high` | `critical`), and code citations for both sides of the handoff.
- **Promises:** concrete user-facing invariants verifiable on each surface.

## Rules
- Inspect repositories read-only; cite verified `repo:path:line` evidence for every route, CTA, and redirect.
- Never silently hide dropped context or dead-end branches; record them explicitly under `context_lost` and `exits`.
