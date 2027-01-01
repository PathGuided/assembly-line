---
name: frozen-data-prepare
description: Prepare and verify an ephemeral seeded database instance from a frozen dataset reference
argument-hint: <frozen:dataset-id@revision>
---

# Prepare a Frozen Dataset for Testing or Verification

Use this skill to validate and boot a private, disposable database from an immutable `frozen:<dataset-id>@<revision>` fixture before running specs, verification gates, or browser QA.

## Rules
1. Never mutate files inside the frozen dataset directory; every run operates on an isolated copy or ephemeral container.
2. Verify manifest digest and payload SHA-256 checksums before booting any database.
3. Never log or expose ephemeral database credentials in plain text.
4. Always tear down and release the ephemeral run when testing completes.

## Steps
1. Resolve `frozen:<dataset-id>@<revision>` in the workspace Frozen Data store and confirm checksum verification is `:verified`.
2. Inspect `usage.md` and `parameters` (`service_date`, `timezone`, `replay_clock`) to configure the target application accurately.
3. Boot the private SQLite clone or loopback-only rootless Podman PostgreSQL container via PAL's Frozen Data runtime.
4. Hand the private `DATABASE_URL` and replay parameters to the verification or QA command.
5. Release the ephemeral run immediately after capturing results.
