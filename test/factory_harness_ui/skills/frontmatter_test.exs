defmodule FactoryHarnessUi.Skills.FrontmatterTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.Skills.Frontmatter

  test "validates a complete canonical SKILL.md document" do
    content = """
    ---
    name: release-notes
    description: Draft customer-facing release notes from merged PRs
    argument-hint: <tag-or-range>
    secrets: [GITHUB_RELEASE_TOKEN, SLACK_WEBHOOK_URL]
    ---

    # Release Notes
    Summarize changes cleanly.
    """

    assert {:ok, doc} = Frontmatter.validate_document("release-notes", content)
    assert doc.name == "release-notes"
    assert doc.description == "Draft customer-facing release notes from merged PRs"
    assert doc.argument_hint == "<tag-or-range>"
    assert doc.declared_secrets == ["GITHUB_RELEASE_TOKEN", "SLACK_WEBHOOK_URL"]
    assert doc.body =~ "# Release Notes"
  end

  test "rejects BOM, CRLF, missing/unterminated fences, and unknown/duplicate keys" do
    assert {:error, {:validation, [%{code: "invalid-line", line: 1}]}} =
             Frontmatter.validate_document(
               "demo",
               <<0xEF, 0xBB, 0xBF>> <> "---\nname: demo\n---\n"
             )

    assert {:error, {:validation, [%{code: "invalid-line", line: 2}]}} =
             Frontmatter.validate_document("demo", "---\nname: demo\r\ndescription: hi\n---\n")

    assert {:error, {:validation, [%{code: "frontmatter-missing", line: 1}]}} =
             Frontmatter.validate_document("demo", "# No frontmatter\n")

    assert {:error, {:validation, [%{code: "frontmatter-unterminated"}]}} =
             Frontmatter.validate_document("demo", "---\nname: demo\ndescription: hi\n")

    bad_keys = """
    ---
    name: demo
    name: demo
    owner: alice
    description: "quoted"
    ---
    """

    assert {:error, {:validation, problems}} = Frontmatter.validate_document("demo", bad_keys)
    codes = Enum.map(problems, & &1.code)
    assert "duplicate-key" in codes
    assert "unknown-frontmatter-key" in codes
    assert "invalid-line" in codes
  end

  test "rejects slug mismatch, secret values, reserved secret names, and over-limit secrets" do
    mismatch = "---\nname: other\ndescription: Valid desc\n---\n"

    assert {:error, {:validation, [%{code: "name-mismatch", line: 2}]}} =
             Frontmatter.validate_document("demo", mismatch)

    secret_val = "---\nname: demo\ndescription: Valid desc\nsecrets: [API_KEY=123]\n---\n"

    assert {:error, {:validation, [%{code: "secret-value-forbidden", line: 4}]}} =
             Frontmatter.validate_document("demo", secret_val)

    reserved =
      "---\nname: demo\ndescription: Valid desc\nsecrets: [PATH, OPENROUTER_API_KEY]\n---\n"

    assert {:error, {:validation, problems}} = Frontmatter.validate_document("demo", reserved)
    assert Enum.all?(problems, &(&1.code == "secret-name-reserved"))
    assert length(problems) == 2

    too_many =
      1..33
      |> Enum.map_join(", ", &"CUSTOM_KEY_#{&1}")
      |> then(&"---\nname: demo\ndescription: Valid desc\nsecrets: [#{&1}]\n---\n")

    assert {:error, {:validation, [%{code: "secrets-invalid"}]}} =
             Frontmatter.validate_document("demo", too_many)
  end

  test "starter_template and upsert_declared_secrets produce valid documents" do
    doc = Frontmatter.starter_template("qa-audit", "Run an audit pass", argument_hint: "<url>")
    assert {:ok, parsed} = Frontmatter.validate_document("qa-audit", doc)
    assert parsed.declared_secrets == []

    assert {:ok, with_secrets} =
             Frontmatter.upsert_declared_secrets("qa-audit", doc, ["STRIPE_TEST_KEY"])

    assert {:ok, parsed2} = Frontmatter.validate_document("qa-audit", with_secrets)
    assert parsed2.declared_secrets == ["STRIPE_TEST_KEY"]

    assert {:ok, cleared} = Frontmatter.upsert_declared_secrets("qa-audit", with_secrets, [])
    assert {:ok, parsed3} = Frontmatter.validate_document("qa-audit", cleared)
    assert parsed3.declared_secrets == []

    assert {:error, {:validation, [%{code: "secret-name-reserved"}]}} =
             Frontmatter.upsert_declared_secrets("qa-audit", doc, ["LD_PRELOAD"])
  end

  # mix test test/factory_harness_ui/skills/frontmatter_test.exs --only secret_diagnostics
  @tag :secret_diagnostics
  test "secret edits reject assignments without repeating pasted values" do
    doc = Frontmatter.starter_template("audit", "Run an audit")

    for {raw, code} <- [
          {"TOKEN=private-value", "secret-value-forbidden"},
          {"private-value", "secret-name-invalid"}
        ] do
      assert {:error, {:validation, [%{code: ^code} = problem]}} =
               Frontmatter.upsert_declared_secrets("audit", doc, [raw])

      refute problem.message =~ "private-value"
    end
  end
end
