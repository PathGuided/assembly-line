defmodule FactoryHarnessUi.Skills do
  @moduledoc """
  PAL-native Skill Builder domain facade.

  Manages canonical `SKILL.md` bundles across `:workspace`
  (`<state_dir>/workspaces/<id>/skills/<slug>/`), `{:repo, name}`
  (`<repo>/.agents/skills/<slug>/`), and read-only `:builtin` (`priv/skills/<slug>/`),
  with strict frontmatter validation, `WorkspaceSecrets` readiness checks,
  confined supporting-file bundles, and CAS atomic writes.
  """

  alias FactoryHarnessUi.Skills.{Authoring, DryRun, Frontmatter, Search, Store}

  defdelegate valid_slug?(slug), to: Frontmatter
  defdelegate max_secrets(), to: Frontmatter
  defdelegate validate_document(slug, content), to: Frontmatter
  defdelegate upsert_declared_secrets(slug, content, secrets), to: Frontmatter
  defdelegate starter_template(slug, description, opts \\ []), to: Frontmatter

  defdelegate limits(), to: Store
  defdelegate encode_scope(scope), to: Store
  defdelegate parse_scope(workspace, raw_scope), to: Store
  defdelegate secret_readiness(workspace, declared_secrets), to: Store
  defdelegate list(workspace, opts \\ []), to: Store
  defdelegate detail(workspace, scope, slug), to: Store
  defdelegate read_file(workspace, scope, slug, rel_path), to: Store
  defdelegate create(workspace, scope, slug, content), to: Store
  defdelegate save_skill(workspace, scope, slug, content, expected_sha256), to: Store
  defdelegate put_file(workspace, scope, slug, rel_path, bytes, opts \\ []), to: Store
  defdelegate delete_file(workspace, scope, slug, rel_path, expected_sha256), to: Store
  defdelegate delete_skill(workspace, scope, slug, expected_skill_sha256), to: Store
  defdelegate fork_builtin(workspace, builtin_slug, target_slug \\ nil), to: Store

  defdelegate fork_skill(workspace, source_scope, source_slug, target_slug \\ nil, opts \\ []),
    to: Store

  defdelegate remix_draft(workspace, source, target_slug, instruction), to: Authoring
  defdelegate suffixed_slug(slug, number), to: Frontmatter
  defdelegate promote_to_repo(workspace, slug, repo_name, opts \\ []), to: Store
  defdelegate diff_lines(saved, draft), to: Store

  defdelegate draft_from_brief(workspace, slug, brief, opts \\ []), to: Authoring

  defdelegate revise_draft(workspace, slug, current_content, instruction, opts \\ []),
    to: Authoring

  defdelegate fix_validation_errors(workspace, slug, invalid_content, opts \\ []), to: Authoring

  defdelegate dry_run(workspace, slug, draft_content, sample_prompt, opts \\ []),
    to: DryRun,
    as: :run

  defdelegate search(workspace, text), to: Search, as: :query
end
