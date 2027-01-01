defmodule FactoryHarnessUi.Skills.Search do
  @moduledoc """
  Workspace search over PAL skill bundles (`SKILL.md` slugs, descriptions,
  argument hints, declared secret names, and instruction bodies).

  Returns normalized result maps compatible with `FactoryHarnessUi.UnifiedSearch`
  and `SearchComponents`, linking directly into `SkillsLive`.
  """

  alias FactoryHarnessUi.Skills
  alias FactoryHarnessUi.Workspaces.Workspace

  @max_results 20

  @spec query(Workspace.t(), String.t()) :: [map()]
  def query(%Workspace{} = ws, text) when is_binary(text) do
    trimmed = String.trim(text)

    if trimmed == "" do
      []
    else
      terms =
        trimmed
        |> String.downcase()
        |> String.split(~r/\s+/, trim: true)
        |> Enum.uniq()

      ws
      |> Skills.list(include_builtin: true)
      |> Enum.flat_map(&match_skill(ws, &1, trimmed, terms))
      |> Enum.sort_by(fn r -> {-r.score, r.title} end)
      |> Enum.take(@max_results)
    end
  end

  def query(_, _), do: []

  defp match_skill(ws, item, raw_query, terms) do
    body =
      case Skills.read_file(ws, item.scope, item.slug, "SKILL.md") do
        {:ok, %{content: content}} -> content
        _ -> ""
      end

    haystack =
      [
        item.slug,
        item.description,
        item.argument_hint,
        item.scope_label,
        Enum.join(item.declared_secrets, " "),
        body
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    down_hay = String.downcase(haystack)
    down_q = String.downcase(raw_query)

    if Enum.all?(terms, &String.contains?(down_hay, &1)) do
      slug_bonus =
        if String.downcase(item.slug) == String.trim_leading(down_q, "/"), do: 50, else: 0

      desc_bonus =
        if String.contains?(String.downcase(item.description || ""), down_q), do: 20, else: 0

      scope_bonus = if item.scope == :builtin, do: 0, else: 10
      score = 10 + slug_bonus + desc_bonus + scope_bonus

      repo =
        case item.scope do
          {:repo, name} -> name
          _ -> nil
        end

      url =
        "/workspaces/#{ws.id}/skills/#{URI.encode_www_form(item.scope_key)}/#{URI.encode_www_form(item.slug)}"

      [
        %{
          source: :skill,
          score: score,
          badge: "/#{item.slug}",
          title: "/#{item.slug} · #{item.scope_label}",
          excerpt: build_excerpt(item, body, raw_query),
          repo: repo,
          url: url,
          updated_at: item.updated_at
        }
      ]
    else
      []
    end
  end

  defp build_excerpt(item, body, raw_query) do
    down_q = String.downcase(raw_query)

    matched_line =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.find(fn line ->
        line != "" and line != "---" and String.contains?(String.downcase(line), down_q)
      end)

    cond do
      is_binary(matched_line) and not String.starts_with?(matched_line, "name: ") ->
        String.slice(matched_line, 0, 220)

      is_binary(item.description) and item.description != "" ->
        item.description

      true ->
        "#{item.scope_label} skill (#{item.files_count} files)"
    end
  end
end
