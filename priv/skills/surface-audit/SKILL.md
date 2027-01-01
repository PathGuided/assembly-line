---
name: surface-audit
description: Audit canonical surfaces (SCRN-###) against repository routes, design baselines, and connected journey seams.
---

Verify each canonical `SCRN-###` surface against its repository implementation, linked `design_baseline`, and connected journeys (`JRNY-###`).

## Checks
1. Confirm `route_pattern` and `source_files` still match the checked-out repository.
2. Check whether inbound/outbound connections and cross-repo seams still pass required context cleanly.
3. Update `polish.state` (`polished` | `needs_polish` | `planned`) and concise factual `ai_triage_notes` without overwriting unrelated fields.
4. Never claim live visual parity unless a current `live_capture` was inspected.
