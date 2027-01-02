defmodule FactoryHarnessUi.UserTools.Templates do
  @moduledoc """
  Built-in secret-safe starter templates for User Tools (including EXA Search,
  GitHub Issue/PR Reader, Linear Issue Reader, Custom REST JSON, and a
  Sandboxed Local Script).
  """

  alias FactoryHarnessUi.UserTools.Manifest

  @templates [
    %{
      id: "exa-search",
      slug: "exa-search",
      name: "EXA Web Search",
      tagline: "Neural web & paper search with host-only EXA_API_KEY injection.",
      sample_args: %{"query" => "prompt caching economics LLM agents", "numResults" => 5},
      manifest: %{
        "slug" => "exa-search",
        "name" => "EXA Web Search",
        "description" =>
          "Search the web via EXA neural search and return titles, URLs, published dates, and text highlights.",
        "tier" => "http",
        "side_effects" => "read_only",
        "enabled" => true,
        "secrets" => ["EXA_API_KEY"],
        "allowed_domains" => ["api.exa.ai"],
        "method" => "POST",
        "url" => "https://api.exa.ai/search",
        "headers" => %{
          "x-api-key" => "{{secret:EXA_API_KEY}}",
          "content-type" => "application/json",
          "accept" => "application/json"
        },
        "body_template" => %{
          "query" => "{{arg.query}}",
          "numResults" => "{{arg.numResults}}",
          "type" => "auto",
          "contents" => %{"highlights" => %{"maxCharacters" => 1500}}
        },
        "response_extract" => "results",
        "limits" => %{
          "timeout_ms" => 15_000,
          "max_response_bytes" => 65_536,
          "max_calls_per_turn" => 6
        },
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "query" => %{"type" => "string", "description" => "Search query"},
            "numResults" => %{
              "type" => "integer",
              "description" => "Number of results (1-10)",
              "default" => 5
            }
          },
          "required" => ["query"]
        }
      }
    },
    %{
      id: "github-reader",
      slug: "github-reader",
      name: "GitHub Issue & PR Reader",
      tagline: "Read-only GitHub REST lookup with host-only GITHUB_TOKEN.",
      sample_args: %{"owner" => "PathGuided", "repo" => "assembly-line", "number" => 1},
      manifest: %{
        "slug" => "github-reader",
        "name" => "GitHub Issue & PR Reader",
        "description" =>
          "Fetch a GitHub issue or pull request by owner, repo, and number (read-only).",
        "tier" => "http",
        "side_effects" => "read_only",
        "enabled" => true,
        "secrets" => ["GITHUB_TOKEN"],
        "allowed_domains" => ["api.github.com"],
        "method" => "GET",
        "url" => "https://api.github.com/repos/{{arg.owner}}/{{arg.repo}}/issues/{{arg.number}}",
        "headers" => %{
          "authorization" => "Bearer {{secret:GITHUB_TOKEN}}",
          "accept" => "application/vnd.github+json",
          "user-agent" => "PathGuided-Assembly-Line-Tools"
        },
        "limits" => %{
          "timeout_ms" => 12_000,
          "max_response_bytes" => 65_536,
          "max_calls_per_turn" => 6
        },
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "owner" => %{"type" => "string", "description" => "Repository owner/org"},
            "repo" => %{"type" => "string", "description" => "Repository name"},
            "number" => %{"type" => "integer", "description" => "Issue or PR number"}
          },
          "required" => ["owner", "repo", "number"]
        }
      }
    },
    %{
      id: "linear-reader",
      slug: "linear-reader",
      name: "Linear Issue Reader",
      tagline: "Read-only Linear GraphQL search with host-only LINEAR_API_KEY.",
      sample_args: %{"query" => "billing"},
      manifest: %{
        "slug" => "linear-reader",
        "name" => "Linear Issue Reader",
        "description" => "Search Linear issues by text query (read-only).",
        "tier" => "http",
        "side_effects" => "read_only",
        "enabled" => true,
        "secrets" => ["LINEAR_API_KEY"],
        "allowed_domains" => ["api.linear.app"],
        "method" => "POST",
        "url" => "https://api.linear.app/graphql",
        "headers" => %{
          "authorization" => "{{secret:LINEAR_API_KEY}}",
          "content-type" => "application/json"
        },
        "body_template" => %{
          "query" =>
            "query($q: String!) { issueSearch(query: $q, first: 10) { nodes { identifier title state { name } url } } }",
          "variables" => %{"q" => "{{arg.query}}"}
        },
        "response_extract" => "data.issueSearch.nodes",
        "limits" => %{
          "timeout_ms" => 12_000,
          "max_response_bytes" => 65_536,
          "max_calls_per_turn" => 6
        },
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "query" => %{"type" => "string", "description" => "Search keywords"}
          },
          "required" => ["query"]
        }
      }
    },
    %{
      id: "custom-rest-json",
      slug: "custom-rest-json",
      name: "Custom REST JSON Reader",
      tagline: "Starter declarative HTTP GET tool pinned to one domain.",
      sample_args: %{"id" => "status"},
      manifest: %{
        "slug" => "custom-rest-json",
        "name" => "Custom REST JSON Reader",
        "description" => "Read-only JSON lookup against a pinned HTTPS API endpoint.",
        "tier" => "http",
        "side_effects" => "read_only",
        "enabled" => false,
        "secrets" => [],
        "allowed_domains" => ["api.example.org"],
        "method" => "GET",
        "url" => "https://api.example.org/v1/items/{{arg.id}}",
        "headers" => %{"accept" => "application/json"},
        "limits" => %{
          "timeout_ms" => 10_000,
          "max_response_bytes" => 32_768,
          "max_calls_per_turn" => 4
        },
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "id" => %{"type" => "string", "description" => "Item identifier"}
          },
          "required" => ["id"]
        }
      }
    },
    %{
      id: "custom-local-script",
      slug: "custom-local-script",
      name: "Sandboxed Local Script",
      tagline: "Tier 2 read-only local executable with scrubbed output and zero raw env secrets.",
      sample_args: %{"input" => "hello"},
      manifest: %{
        "slug" => "custom-local-script",
        "name" => "Sandboxed Local Script",
        "description" =>
          "Run a local read-only analyzer script inside a clean environment (receives JSON args on stdin).",
        "tier" => "exec",
        "side_effects" => "read_only",
        "enabled" => false,
        "secrets" => [],
        "allowed_domains" => [],
        "command" => ["echo", "replace-with-script"],
        "secret_mode" => "brokered_proxy",
        "limits" => %{
          "timeout_ms" => 10_000,
          "max_response_bytes" => 32_768,
          "max_calls_per_turn" => 4
        },
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "input" => %{"type" => "string", "description" => "Input payload"}
          },
          "required" => []
        }
      }
    }
  ]

  def list, do: @templates

  def get(id) when is_binary(id), do: Enum.find(@templates, &(&1.id == id))
  def get(_), do: nil

  def yaml_for(id) do
    case get(id) do
      nil -> nil
      tpl -> Manifest.to_yaml(tpl.manifest)
    end
  end
end
