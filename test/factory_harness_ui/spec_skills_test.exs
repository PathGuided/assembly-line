defmodule FactoryHarnessUi.SpecSkillsTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.{SpecFiles, SpecSkills}
  alias FactoryHarnessUi.Threads.Thread

  @expected_skill_files [
    "README.md",
    "outcome-contract.md",
    "step-1-scout-propose.md",
    "step-2-critic.md",
    "step-3-write-spec.md",
    "fast-spec.md",
    "revise-spec.md"
  ]

  @forbidden_references [
    "spec-location",
    "adjacent-storage",
    "ryan-llm-skills",
    "restory-backend",
    "warbler",
    "firstwho",
    "transitops",
    "kit.yaml",
    "epic-plan",
    "pi-sessions",
    "/Users/",
    "JuiceFS",
    "spec-end-to-end",
    "~/.agents",
    "spec-observe",
    "spec-facts",
    "spec-retrospective",
    "spec-work-tour",
    "design-to-epic",
    "ADJACENT_RUN_CACHE",
    "spec_plan_complete",
    "Run Governor",
    "brain/cli.mjs"
  ]

  test "all bundled skill files exist and contain zero internal or private references" do
    dir = SpecSkills.skills_dir()
    assert File.dir?(dir)

    actual_files =
      dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".md"))
      |> Enum.sort()

    assert actual_files == Enum.sort(@expected_skill_files)

    for filename <- actual_files do
      content = SpecSkills.read_skill!(filename)
      assert String.trim(content) != "", "#{filename} must not be empty"

      for forbidden <- @forbidden_references do
        refute String.contains?(String.downcase(content), String.downcase(forbidden)),
               "#{filename} contains forbidden internal/private reference: #{forbidden}"
      end
    end
  end

  test "steps/1 returns exact step metadata for :full, :fast, and :revise" do
    assert [
             %{
               id: "scout_propose",
               index: 1,
               label: "Scout & propose",
               description: "Inspect repo & write proposal.md",
               output_file: "proposal.md"
             },
             %{
               id: "critic",
               index: 2,
               label: "Independent critic",
               description: "Stress-test proposal & write critique.md",
               output_file: "critique.md"
             },
             %{
               id: "write_spec",
               index: 3,
               label: "Write spec",
               description: "Settle edge cases & write spec.md",
               output_file: "spec.md"
             }
           ] = SpecSkills.steps(:full)

    assert [
             %{
               id: "fast_spec",
               index: 1,
               label: "Fast spec",
               description: "Scout target files & write spec.md",
               output_file: "spec.md"
             }
           ] = SpecSkills.steps(:fast)

    assert [
             %{
               id: "revise_spec",
               index: 1,
               label: "Revise spec",
               description: "Update spec.md with requested changes",
               output_file: "spec.md"
             }
           ] = SpecSkills.steps(:revise)

    assert SpecSkills.steps("full") == SpecSkills.steps(:full)
    assert SpecSkills.steps("fast") == SpecSkills.steps(:fast)
    assert SpecSkills.steps("revise") == SpecSkills.steps(:revise)
  end

  @tag :tmp_dir
  test "pinned excerpts share one UTF-8 CLI byte budget", %{tmp_dir: dir} do
    thread = %Thread{spec_dir: dir, title: "Draft", repo_path: dir, slug: "draft"}

    for char <- ["x", "界"] do
      for name <- ~w(proposal.md critique.md spec.md a.md b.md c.md) do
        File.write!(Path.join(dir, name), String.duplicate(char, 25_000))
      end

      request = String.duplicate("complete request ", 600)
      prompt = SpecSkills.build_step_prompt(:full, "write_spec", thread, request)
      assert byte_size(prompt) <= 120_000
      assert String.valid?(prompt)
      assert prompt =~ String.trim(request)
      assert prompt =~ String.duplicate(char, 200)
      assert prompt =~ "c.md"
    end
  end

  test "build_step_prompt/4 embeds skill, outcome contract, repo/spec paths, and relevant pinned docs" do
    spec_dir =
      Path.join(System.tmp_dir!(), "fhui_skills_test_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf(spec_dir) end)

    thread = %Thread{
      id: 1,
      workspace_id: 1,
      slug: "invoice-exports",
      title: "Invoice Exports",
      repo_path: "/tmp/example-repo",
      spec_dir: spec_dir
    }

    # Step 1: scout_propose
    p1 = SpecSkills.build_step_prompt(:full, "scout_propose", thread, "Add CSV invoice export")
    assert p1 =~ "Scout the Repository & Write `proposal.md`"
    assert p1 =~ "Outcome Contract — What a Spec Must Settle"
    assert p1 =~ "/tmp/example-repo"
    assert p1 =~ Path.join(spec_dir, "proposal.md")
    assert p1 =~ "Add CSV invoice export"
    assert p1 =~ "READ-ONLY"

    # Step 2: critic embeds proposal.md
    {:ok, _} = SpecFiles.write_file(thread, "proposal.md", "# Proposal\nUse streaming CSV.")
    p2 = SpecSkills.build_step_prompt(:full, "critic", thread, "Add CSV invoice export")
    assert p2 =~ "Independent Critique (`critique.md`)"
    assert p2 =~ Path.join(spec_dir, "critique.md")
    assert p2 =~ "Use streaming CSV."

    # Step 3: write_spec embeds both proposal.md and critique.md
    {:ok, _} = SpecFiles.write_file(thread, "critique.md", "# Critique\n#### CR-M1: Cap rows")
    p3 = SpecSkills.build_step_prompt(:full, "write_spec", thread, "Add CSV invoice export")
    assert p3 =~ "Write Final `spec.md`"
    assert p3 =~ Path.join(spec_dir, "spec.md")
    assert p3 =~ "Use streaming CSV."
    assert p3 =~ "CR-M1: Cap rows"

    # Fast mode
    p_fast = SpecSkills.build_step_prompt(:fast, "fast_spec", thread, "Fix button tooltip")
    assert p_fast =~ "Fast Spec — Compact Single-Pass `spec.md`"
    assert p_fast =~ Path.join(spec_dir, "spec.md")
    assert p_fast =~ "Fix button tooltip"

    # Revise mode embeds existing spec.md
    {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Invoice Exports\n- REQ-1: Owner only")
    p_rev = SpecSkills.build_step_prompt(:revise, "revise_spec", thread, "Also audit refusals")
    assert p_rev =~ "Revise Existing `spec.md`"
    assert p_rev =~ "REQ-1: Owner only"
    assert p_rev =~ "Also audit refusals"
  end
end
