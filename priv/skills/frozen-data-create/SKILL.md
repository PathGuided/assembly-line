---
name: frozen-data-create
description: Create or freeze an immutable, content-addressed dataset fixture for PAL verification and QA
argument-hint: <dataset-id> <feature-or-scenario>
---

# Create a Frozen Dataset Fixture

Use this skill to generate native test data or capture a validated database state into an immutable, content-addressed PAL Frozen Data bundle (`frozen:<dataset-id>@<16-hex>`).

## Rules
1. Never store raw dumps or working scratch files inside a bound repository checkout.
2. Always generate or capture data using the application's own migrations, seeders, or export commands.
3. Include a brief `usage.md` guide (`role: recipe`, `format: markdown`) explaining replay parameters (`service_date`, `timezone`, `replay_clock`), seeded accounts, and expected assertions.
4. For PostgreSQL datasets (`postgresql-dump` or `postgresql-sql`), declare `requirements.postgres.major` and the `requirements.postgres.extensions` array in `manifest.json`.
5. Compute canonical JSON (`revision_of/1` over the manifest without `revision`) so the directory name matches the manifest revision digest.

## Steps
1. Identify the target database engine (`sqlite`, `postgresql-dump`, or `postgresql-sql`) and compatibility-determining schema files.
2. Run application migrations and deterministic seed scripts in a clean scratch environment.
3. Export the validated snapshot (`pg_dump --format=custom`, `pg_dump`, or SQLite online backup) and write `usage.md`.
4. Publish the immutable revision into the workspace's Frozen Data root and run streaming SHA-256 checksum verification plus a dry-boot check.
5. Report the resulting `frozen:<dataset-id>@<revision>` reference and verification status.
