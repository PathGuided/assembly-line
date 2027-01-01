defmodule FactoryHarnessUi.Design.Skills do
  @moduledoc "Built-in design directives and explicitly selected local skill files."
  alias FactoryHarnessUi.Design.LibraryFiles

  @builtins [
    %{
      id: "skill:typeset",
      slug: "typeset",
      invocation: "/typeset",
      title: "Typeset",
      scope: :builtin,
      badge: "Built-in",
      description: "Tighten font hierarchy, sizing, weight, line length, and readability",
      directive:
        "Refine typography hierarchy, type scale, line-length measure, weight contrast, and leading for intentional readability.",
      skill_path: nil
    },
    %{
      id: "skill:polish",
      slug: "polish",
      invocation: "/polish",
      title: "Polish",
      scope: :builtin,
      badge: "Built-in",
      description: "Final visual QA pass across alignment, spacing, contrast, and polish",
      directive:
        "Perform a final visual quality pass across alignment, spacing rhythm, borders, visual consistency, and interactive hover/focus states.",
      skill_path: nil
    },
    %{
      id: "skill:motion",
      slug: "motion",
      invocation: "/motion",
      title: "Motion",
      scope: :builtin,
      badge: "Built-in",
      description: "Refine transitions, hover feedback, and reduced-motion-safe states",
      directive:
        "Apply purposeful, restrained transitions, clear interactive feedback, and prefers-reduced-motion-safe micro-interactions.",
      skill_path: nil
    },
    %{
      id: "skill:a11y",
      slug: "a11y",
      invocation: "/a11y",
      title: "Accessibility",
      scope: :builtin,
      badge: "Built-in",
      description: "Audit WCAG contrast, focus rings, semantic landmarks, and labels",
      directive:
        "Audit and fix WCAG AA color contrast, semantic HTML landmarks, accessible labels, focus-visible rings, and keyboard navigation.",
      skill_path: nil
    },
    %{
      id: "skill:empty-states",
      slug: "empty-states",
      invocation: "/empty-states",
      title: "Empty states",
      scope: :builtin,
      badge: "Built-in",
      description: "Design calm zero-data, loading, and recovery states for this screen",
      directive:
        "Design clear, helpful zero-data, loading, and error-recovery states with honest copy and actionable next steps.",
      skill_path: nil
    }
  ]
  def builtins, do: @builtins

  def catalog(thread) do
    stores = [
      {FactoryHarnessUi.SpecFiles.state_dir(),
       ["workspaces", to_string(thread.workspace_id), "design-skills"]},
      {FactoryHarnessUi.SpecFiles.state_dir(),
       ["workspaces", to_string(thread.workspace_id), "skills"]},
      {thread.repo_path, [".agents", "skills"]},
      {System.user_home!(), [".agents", "skills"]}
    ]

    custom =
      for {root, dirs} = store <- stores,
          is_binary(root),
          slug <- LibraryFiles.entries(store),
          Regex.match?(~r/\A[a-z0-9][a-z0-9-]{0,62}\z/, slug),
          {:ok, path} <- [LibraryFiles.path({root, dirs ++ [slug]}, "SKILL.md", 131_072)] do
        %{
          slug: slug,
          invocation: "/" <> slug,
          description: "Local skill",
          directive: "Read and follow #{path} for this design request."
        }
      end

    (@builtins ++ custom) |> Enum.uniq_by(& &1.slug) |> Enum.take(64)
  end
end
