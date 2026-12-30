defmodule FactoryHarnessUi.SpecFilesTest do
  use ExUnit.Case, async: true

  alias FactoryHarnessUi.SpecFiles
  alias FactoryHarnessUi.Threads.Thread

  setup do
    dir = Path.join(System.tmp_dir!(), "fhui_spec_files_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, thread: %Thread{spec_dir: dir}, dir: dir}
  end

  test "writes, reads, and lists markdown files ordered spec.md, proposal.md, critique.md, then alphabetically",
       %{thread: thread, dir: dir} do
    assert SpecFiles.list_files(thread) == []

    assert {:ok, _} = SpecFiles.write_file(thread, "zebra.md", "# Zebra")
    assert {:ok, _} = SpecFiles.write_file(thread, "critique.md", "# Critique")
    assert {:ok, _} = SpecFiles.write_file(thread, "alpha.md", "# Alpha")
    assert {:ok, _} = SpecFiles.write_file(thread, "proposal.md", "# Proposal")
    assert {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Main Spec")
    File.write!(Path.join(dir, "ignored.txt"), "not markdown")
    File.write!(Path.join(dir, ".hidden.md"), "hidden")

    files = SpecFiles.list_files(thread)

    assert Enum.map(files, & &1.name) == [
             "spec.md",
             "proposal.md",
             "critique.md",
             "alpha.md",
             "zebra.md"
           ]

    assert {:ok, "# Main Spec"} = SpecFiles.read_file(thread, "spec.md")
    assert {:ok, "# Alpha"} = SpecFiles.read_file(thread, "alpha.md")
    assert SpecFiles.file_exists?(thread, "spec.md")
  end

  test "spec_ready?/1 requires existing spec.md with non-whitespace content", %{thread: thread} do
    # Missing spec_dir / spec.md
    refute SpecFiles.spec_ready?(thread)

    # Other files exist, but spec.md is missing
    assert {:ok, _} = SpecFiles.write_file(thread, "proposal.md", "# Proposal")
    refute SpecFiles.spec_ready?(thread)

    # Empty or whitespace-only spec.md is NOT ready
    assert {:ok, _} = SpecFiles.write_file(thread, "spec.md", "")
    refute SpecFiles.spec_ready?(thread)

    assert {:ok, _} = SpecFiles.write_file(thread, "spec.md", "   \n\t\n  ")
    refute SpecFiles.spec_ready?(thread)

    # Valid non-whitespace content makes spec_ready?/1 true
    assert {:ok, _} = SpecFiles.write_file(thread, "spec.md", "# Feature Spec\n- REQ-1: Works")
    assert SpecFiles.spec_ready?(thread)
  end

  test "a linked spec cannot expose or replace another file", %{thread: thread, dir: dir} do
    File.mkdir_p!(dir)
    target = Path.join(dir, "private.txt")
    File.write!(target, "preserve")
    File.ln_s!(target, SpecFiles.spec_path(thread))

    assert SpecFiles.list_files(thread) == []
    refute SpecFiles.file_exists?(thread, "spec.md")
    refute SpecFiles.spec_ready?(thread)
    assert {:error, :invalid_filename} = SpecFiles.read_file(thread, "spec.md")
    assert {:error, :invalid_filename} = SpecFiles.write_file(thread, "spec.md", "replacement")
    assert File.read!(target) == "preserve"
  end

  test "rejects path traversal and unsafe filenames", %{thread: thread} do
    for bad <- [
          "",
          "../outside.md",
          "../../etc/passwd",
          "/etc/passwd",
          "sub/spec.md",
          "sub\\spec.md",
          ".hidden.md",
          "spec.md\0.txt"
        ] do
      assert {:error, :invalid_filename} = SpecFiles.read_file(thread, bad)
      assert {:error, :invalid_filename} = SpecFiles.write_file(thread, bad, "nope")
      assert {:error, :invalid_filename} = SpecFiles.delete_file(thread, bad)
    end
  end
end
