defmodule FactoryHarnessUi.UtilityModel do
  @moduledoc """
  Direct single-shot chat completions over Erlang `:httpc` using the workspace's
  configured **General / Utility** model for fast, low-cost background tasks:

  - Synthesizing Research / Design → Spec (or Research → Design) handoff briefs
  - Drafting pull request titles and descriptions from `spec.md` and diffs

  Zero external HTTP client dependencies. API keys are resolved on demand via
  `FactoryHarnessUi.Credentials.get_key/2`, never logged or persisted, and
  redacted from every error string.
  """

  alias FactoryHarnessUi.{
    Credentials,
    DesignArtifacts,
    Models,
    Reasoning,
    SpecFiles,
    Threads,
    Workspaces
  }

  alias FactoryHarnessUi.Runtime.{GitPr, VerificationServer}
  alias FactoryHarnessUi.Sync.Policy
  alias FactoryHarnessUi.Threads.{Run, Thread}
  alias FactoryHarnessUi.Workspaces.Workspace

  @openrouter_endpoint "https://openrouter.ai/api/v1/chat/completions"
  @openrouter_decisions_endpoint "https://openrouter.ai/api/v1/decisions"
  @opencode_go_endpoint "https://opencode.ai/inference/go/openai/v1/chat/completions"
  @deepseek_endpoint "https://api.deepseek.com/chat/completions"
  @subq_endpoint "https://api.subq.ai/v1/chat/completions"

  @default_timeout_ms 20_000
  @default_max_tokens 1_400
  @max_chat_context_bytes 12_000
  @max_note_bytes 4_000
  @max_total_notes_bytes 12_000
  @max_brief_bytes 5_000
  @max_spec_bytes 6_000
  @max_listing_bytes 6_000
  @max_handoff_bytes 38_000
  @max_pr_bytes 16_000

  @credential_opt_keys [
    :credential_store,
    :credentials_file,
    :pi_auth_path,
    :pi_models_path,
    :get_env,
    :home,
    :cmd_runner,
    :security_bin,
    :secret_tool_bin,
    :os_type,
    :find_executable,
    :file_exists?
  ]

  @doc """
  Executes a single-shot chat completion against the resolved General / Utility
  model endpoint (`:openrouter`, `:deepseek`, or `:subq`).

  `workspace_or_model` may be a `%Workspace{}`, a model ID string, or `nil`
  (falls back to `Models.default_utility_model/0`).

  Returns `{:ok, %{content: String.t(), model: String.t()}}` or `{:error, reason}`.
  """
  @spec complete(Workspace.t() | String.t() | nil, String.t(), String.t(), keyword()) ::
          {:ok, %{content: String.t(), model: String.t()}} | {:error, term()}
  def complete(workspace_or_model, system_prompt, user_prompt, opts \\ [])
      when is_binary(system_prompt) and is_binary(user_prompt) do
    {model, reasoning} = resolve_model_and_reasoning(workspace_or_model, opts)

    with :ok <- Policy.permit_model_use(workspace_or_model),
         {:ok, route} <- resolve_route(model, opts) do
      request_completion(route, reasoning, system_prompt, user_prompt, opts)
    end
  end

  @doc """
  Executes a chat completion and returns the full choice message map
  (`content`, `tool_calls`, `model`) for tool-calling conversation loops.
  """
  def complete_message(workspace_or_model, system_prompt, user_prompt, opts \\ [])
      when is_binary(system_prompt) and is_binary(user_prompt) do
    {model, reasoning} = resolve_model_and_reasoning(workspace_or_model, opts)

    with :ok <- Policy.permit_model_use(workspace_or_model),
         {:ok, route} <- resolve_route(model, opts) do
      request_completion(route, reasoning, system_prompt, user_prompt, Keyword.put(opts, :raw_message, true))
    end
  end

  @doc """
  Executes a single-shot typed judgment request against OpenRouter's Decisions
  API (`POST /api/v1/decisions`) using a System One decision model (such as
  `liquid/d1.3`, `subquadratic/subq-snap-1.3`, or `typesafe/jev-1.16`).

  Returns `{:ok, %{answers: map(), model: String.t()}}` or `{:error, reason}`.
  """
  @spec decide(Workspace.t() | String.t() | nil, String.t() | map() | list(), map(), keyword()) ::
          {:ok, %{answers: map(), model: String.t()}} | {:error, term()}
  def decide(workspace_or_model, state_payload, questions, opts \\ [])
      when is_map(questions) and map_size(questions) > 0 do
    model =
      non_blank_or_nil(Keyword.get(opts, :model)) ||
        case workspace_or_model do
          %Workspace{} = ws -> Workspaces.effective_decision_model(ws)
          m when is_binary(m) -> non_blank_or_nil(m) || Models.default_decision_model()
          _ -> Models.default_decision_model()
        end

    with :ok <- Policy.permit_model_use(workspace_or_model),
         {:ok, route} <- resolve_route(model, opts),
         :openrouter <- route.provider do
      request_decisions(route, state_payload, questions, opts)
    else
      {:error, _} = err -> err
      _ -> {:error, :unsupported_model}
    end
  end

  defp request_decisions(route, state_payload, questions, opts) do
    case lookup_key(:openrouter, opts) do
      :error ->
        {:error, {:missing_api_key, :openrouter}}

      {:ok, api_key, _source} ->
        pattern = :binary.compile_pattern(api_key)

        payload = %{
          "model" => route.api_model,
          "state" => state_payload,
          "questions" => questions
        }

        headers = build_headers(route, api_key, opts)
        timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
        req_opts = [timeout_ms: timeout_ms, provider: :openrouter, endpoint: :decisions]

        case perform_http(@openrouter_decisions_endpoint, headers, payload, req_opts, opts) do
          {:ok, status, resp_body} when status in 200..299 ->
            case extract_decision_answers(resp_body) do
              {:ok, answers} -> {:ok, %{answers: answers, model: route.api_model}}
              {:error, reason} -> {:error, reason}
            end

          {:ok, status, resp_body} ->
            detail =
              extract_error_detail(resp_body) |> redact_secret(pattern) |> truncate_bytes(300)

            {:error, {:http_error, status, detail}}

          {:error, reason} ->
            {:error, {:request_failed, redact_secret(format_reason(reason), pattern)}}
        end
    end
  end

  defp extract_decision_answers(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> extract_decision_answers(decoded)
      _ -> {:error, :invalid_response}
    end
  end

  defp extract_decision_answers(%{"answers" => %{} = answers}) when map_size(answers) > 0,
    do: {:ok, answers}

  defp extract_decision_answers(_), do: {:error, :invalid_response}

  @doc "The provider that would receive an explicit utility request."
  def provider_for(model) do
    case resolve_route(model, []) do
      {:ok, route} -> route.provider
      _ -> nil
    end
  end

  @doc "Whether a model has an approved utility route, without consulting credentials."
  @spec supported_model?(term(), keyword()) :: boolean()
  def supported_model?(model, opts \\ [])

  def supported_model?(model, opts) when is_binary(model),
    do: match?({:ok, _}, resolve_route(model, opts))

  def supported_model?(_, _), do: false

  def configured?(model, opts) do
    with {:ok, route} <- resolve_route(model, opts) do
      match?({:ok, _, _}, lookup_key(route.provider, opts))
    else
      _ -> false
    end
  end

  defp lookup_key(provider, opts) do
    cred_opts = Keyword.take(opts, @credential_opt_keys)

    cred_opts =
      if offline?() do
        Keyword.merge(
          [pi_auth_path: nil, pi_models_path: nil, get_env: fn _ -> nil end],
          cred_opts
        )
      else
        cred_opts
      end

    Credentials.get_key(provider, cred_opts)
  end

  defp request_completion(route, reasoning, system_prompt, user_prompt, opts) do
    case lookup_key(route.provider, opts) do
      :error ->
        {:error, {:missing_api_key, route.provider}}

      {:ok, api_key, _source} ->
        pattern = :binary.compile_pattern(api_key)
        payload = build_request_payload(route, reasoning, system_prompt, user_prompt, opts)
        headers = build_headers(route, api_key, opts)
        timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
        req_opts = [timeout_ms: timeout_ms, provider: route.provider]

        case perform_http(route.url, headers, payload, req_opts, opts) do
          {:ok, status, resp_body} when status in 200..299 ->
            if Keyword.get(opts, :raw_message, false) do
              case extract_completion_message(resp_body) do
                {:ok, msg} -> {:ok, Map.put(msg, :model, route.api_model)}
                {:error, reason} -> {:error, reason}
              end
            else
              case extract_completion_text(resp_body) do
                {:ok, content} ->
                  {:ok, %{content: content, model: route.api_model}}

                {:error, reason} ->
                  {:error, reason}
              end
            end

          {:ok, status, resp_body} ->
            detail =
              extract_error_detail(resp_body) |> redact_secret(pattern) |> truncate_bytes(300)

            {:error, {:http_error, status, detail}}

          {:error, reason} ->
            {:error, {:request_failed, redact_secret(format_reason(reason), pattern)}}
        end
    end
  end

  @doc """
  Synthesizes an actionable Markdown Spec (or Design) handoff brief from
  `source_thread` using the workspace's General / Utility model.

  Always falls back cleanly to `{:fallback, %{summary: ..., reason: ..., source: :deterministic}}`
  when credentials are missing, offline, timed out, or on any error.
  """
  @spec synthesize_handoff(Thread.t(), keyword()) ::
          {:ok, %{summary: String.t(), model: String.t(), source: :llm}}
          | {:fallback, %{summary: String.t(), reason: String.t(), source: :deterministic}}
  def synthesize_handoff(%Thread{} = source_thread, opts \\ []) do
    target_type = normalize_target_type(Keyword.get(opts, :target_type, "spec"))

    selected_artifacts = Keyword.get(opts, :selected_artifacts)

    try do
      workspace =
        Keyword.get(opts, :workspace) || Workspaces.get_workspace(source_thread.workspace_id)

      system_prompt = handoff_system_prompt(target_type)
      user_prompt = build_handoff_user_prompt(source_thread, target_type, selected_artifacts)

      case complete(workspace, system_prompt, user_prompt, opts) do
        {:ok, %{content: content, model: model}} ->
          {:ok, %{summary: content, model: model, source: :llm}}

        {:error, reason} ->
          deterministic_handoff_fallback(source_thread, selected_artifacts, reason)
      end
    rescue
      _ -> deterministic_handoff_fallback(source_thread, selected_artifacts, :unavailable)
    catch
      _, _ -> deterministic_handoff_fallback(source_thread, selected_artifacts, :unavailable)
    end
  end

  @doc """
  Drafts a concise pull request title and Markdown body from `thread` (`spec.md`)
  and `run` (`GitPr.draft_summary/1` + `run.result_json`).

  Returns `{:ok, %{title: String.t(), body: String.t(), model: String.t()}}` or `{:error, reason}`.
  """
  @spec draft_pr_copy(Thread.t(), Run.t(), keyword()) ::
          {:ok, %{title: String.t(), body: String.t(), model: String.t()}} | {:error, term()}
  def draft_pr_copy(%Thread{} = thread, %Run{} = run, opts \\ []) do
    workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace(thread.workspace_id)
    system_prompt = pr_copy_system_prompt()
    user_prompt = build_pr_copy_user_prompt(thread, run, opts)

    with {:ok, %{content: content, model: model}} <-
           complete(
             workspace,
             system_prompt,
             user_prompt,
             Keyword.put_new(opts, :max_tokens, 900)
           ),
         {:ok, %{title: title, body: body}} <- parse_pr_copy_response(content) do
      body =
        case GitPr.blocked_note(run) do
          nil -> body
          note -> if String.starts_with?(body, note), do: body, else: note <> "\n\n" <> body
        end

      verification_section =
        run.id
        |> Threads.latest_verification_for_run()
        |> VerificationServer.format_verification_markdown()

      body = append_verification_evidence(body, verification_section)

      {:ok, %{title: title, body: body, model: model}}
    end
  end

  defp append_verification_evidence(body, nil), do: body

  defp append_verification_evidence(body, section) when is_binary(section) do
    if String.contains?(body, "## Verification Evidence") do
      body
    else
      String.trim(body) <> "\n\n" <> section
    end
  end

  # --- Route & payload builders ---

  defp resolve_model_and_reasoning(%Workspace{} = workspace, opts) do
    model =
      non_blank_or_nil(Keyword.get(opts, :model)) || Workspaces.effective_utility_model(workspace)

    reasoning =
      if Keyword.has_key?(opts, :reasoning) do
        non_blank_or_nil(Keyword.get(opts, :reasoning))
      else
        Workspaces.effective_utility_reasoning(workspace)
      end

    {model, reasoning}
  end

  defp resolve_model_and_reasoning(model, opts) when is_binary(model) do
    resolved = non_blank_or_nil(model) || Models.default_utility_model()
    {resolved, non_blank_or_nil(Keyword.get(opts, :reasoning))}
  end

  defp resolve_model_and_reasoning(_, opts) do
    model = non_blank_or_nil(Keyword.get(opts, :model)) || Models.default_utility_model()
    {model, non_blank_or_nil(Keyword.get(opts, :reasoning))}
  end

  defp resolve_route(model, opts) do
    trimmed = String.trim(model)
    provider = Keyword.get(opts, :provider)

    route =
      cond do
        trimmed == "" ->
          nil

        String.starts_with?(trimmed, ["claude:", "codex:", "agy:"]) ->
          nil

        String.starts_with?(trimmed, "opencode-go/") ->
          api_model = String.replace_prefix(trimmed, "opencode-go/", "")

          if valid_gateway_model_id?(api_model) do
            %{provider: :opencode_go, url: @opencode_go_endpoint, api_model: api_model, provider_pin: nil}
          else
            nil
          end

        String.starts_with?(trimmed, "openrouter/") ->
          inner = String.replace_prefix(trimmed, "openrouter/", "")

          cond do
            String.starts_with?(inner, ["subq/", "opencode-go/"]) ->
              nil

            entry = Models.find(inner) ->
              if entry.route == :openrouter, do: catalog_route(entry), else: nil

            valid_openrouter_slug?(inner) ->
              %{provider: :openrouter, url: @openrouter_endpoint, api_model: inner, provider_pin: nil}

            true ->
              nil
          end

        entry = Models.find(trimmed) ->
          catalog_route(entry)

        String.starts_with?(trimmed, "subq/") and trimmed != "subq/" ->
          %{provider: :subq, url: @subq_endpoint, api_model: trimmed, provider_pin: nil}

        (String.starts_with?(trimmed, "deepseek:") and trimmed != "deepseek:") or
            trimmed in ["deepseek-chat", "deepseek-reasoner"] ->
          %{
            provider: :deepseek,
            url: @deepseek_endpoint,
            api_model: String.replace_prefix(trimmed, "deepseek:", ""),
            provider_pin: nil,
            extra_headers: []
          }

        Models.direct_provider_key?(trimmed) ->
          resolve_registered_provider_route(trimmed, opts)

        valid_openrouter_slug?(trimmed) ->
          %{provider: :openrouter, url: @openrouter_endpoint, api_model: trimmed, provider_pin: nil}

        true ->
          nil
      end

    if route && (is_nil(provider) or to_string(provider) == to_string(route.provider)) do
      {:ok, route}
    else
      {:error, :unsupported_model}
    end
  end

  defp resolve_registered_provider_route(key, opts) do
    case String.split(key, ":", parts: 2) do
      [provider_id, model_id] when model_id != "" ->
        if valid_gateway_model_id?(model_id) do
          case lookup_registered_provider_config(provider_id, opts) do
            {:ok, %{base_url: base_url, api: api} = cfg}
            when is_binary(base_url) and api in ["openai-completions", nil] ->
              if allowed_provider_url?(base_url) do
                url =
                  if String.ends_with?(base_url, "/chat/completions"),
                    do: base_url,
                    else: String.trim_trailing(base_url, "/") <> "/chat/completions"

                %{
                  provider: provider_id,
                  url: url,
                  api_model: model_id,
                  provider_pin: nil,
                  extra_headers: Map.get(cfg, :headers, [])
                }
              else
                nil
              end

            _ ->
              nil
          end
        else
          nil
        end

      _ ->
        nil
    end
  end

  # Never hit disk synchronously on LiveView render paths: consult the ETS
  # ModelCatalog snapshot and in-memory known provider table first, and only
  # read Pi models.json directly when an explicit :pi_models_path is passed.
  defp lookup_registered_provider_config(provider_id, opts) do
    explicit_opts = Keyword.take(opts, @credential_opt_keys)

    cond do
      Keyword.has_key?(explicit_opts, :pi_models_path) ->
        Credentials.provider_route_config(provider_id, explicit_opts)

      entry = Map.get(FactoryHarnessUi.ModelCatalog.registered_providers(), provider_id) ->
        {:ok,
         %{
           id: provider_id,
           name: Map.get(entry, :name, provider_id),
           base_url: Map.get(entry, :base_url),
           api: Map.get(entry, :api),
           headers: Map.get(entry, :headers, [])
         }}

      known = Map.get(Credentials.known_external_providers(), provider_id) ->
        {:ok,
         %{
           id: provider_id,
           name: known.name,
           base_url: known.base_url,
           api: known.api,
           headers: []
         }}

      true ->
        :error
    end
  end

  defp allowed_provider_url?(url) when is_binary(url) do
    String.starts_with?(url, "https://") or
      String.starts_with?(url, "http://127.0.0.1") or
      String.starts_with?(url, "http://localhost")
  end

  defp allowed_provider_url?(_), do: false

  defp valid_openrouter_slug?(slug) when is_binary(slug) do
    case FactoryHarnessUi.PlannerSelection.workhorse_value(slug) do
      {:ok, _} -> true
      _ -> false
    end
  end

  defp valid_gateway_model_id?(id) when is_binary(id) do
    id != "" and FactoryHarnessUi.PlannerSelection.validate("x:" <> id) == :ok
  end

  defp catalog_route(%{route: :openrouter, provider_pin: pin} = entry)
       when is_binary(pin) and pin != "" do
    %{provider: :openrouter, url: @openrouter_endpoint, api_model: entry.id, provider_pin: pin}
  end

  defp catalog_route(%{route: :subq} = entry) do
    %{provider: :subq, url: @subq_endpoint, api_model: entry.id, provider_pin: nil}
  end

  defp catalog_route(_), do: nil

  defp build_request_payload(route, reasoning, system_prompt, user_prompt, opts) do
    messages =
      case Keyword.get(opts, :messages) do
        list when is_list(list) and list != [] ->
          list

        _ ->
          user_content = build_user_content(user_prompt, Keyword.get(opts, :images, []))

          [
            %{"role" => "system", "content" => system_prompt},
            %{"role" => "user", "content" => user_content}
          ]
      end

    %{
      "model" => route.api_model,
      "messages" => messages,
      "max_tokens" => Keyword.get(opts, :max_tokens, @default_max_tokens)
    }
    |> maybe_put_temperature(Keyword.get(opts, :temperature))
    |> maybe_put_response_format(Keyword.get(opts, :response_format))
    |> maybe_put_tools(Keyword.get(opts, :tools))
    |> maybe_put_provider_pin(route.provider, route.provider_pin)
    |> maybe_put_reasoning(route.api_model, reasoning)
  end

  defp build_user_content(text, []), do: text

  defp build_user_content(text, images) when is_list(images) do
    image_parts =
      Enum.map(images, fn
        %{data_url: url} when is_binary(url) ->
          %{"type" => "image_url", "image_url" => %{"url" => url}}

        %{content_type: ct, bytes: bytes} when is_binary(ct) and is_binary(bytes) ->
          %{"type" => "image_url", "image_url" => %{"url" => "data:#{ct};base64,#{Base.encode64(bytes)}"}}

        url when is_binary(url) ->
          %{"type" => "image_url", "image_url" => %{"url" => url}}
      end)

    [%{"type" => "text", "text" => text} | image_parts]
  end

  defp maybe_put_response_format(payload, %{} = fmt), do: Map.put(payload, "response_format", fmt)
  defp maybe_put_response_format(payload, _), do: payload

  defp maybe_put_tools(payload, tools) when is_list(tools) and tools != [],
    do: Map.put(payload, "tools", tools)

  defp maybe_put_tools(payload, _), do: payload

  defp maybe_put_temperature(payload, temp) when is_number(temp),
    do: Map.put(payload, "temperature", temp)

  defp maybe_put_temperature(payload, _), do: payload

  defp maybe_put_provider_pin(payload, :openrouter, pin) when is_binary(pin) and pin != "" do
    Map.put(payload, "provider", %{"only" => [pin]})
  end

  defp maybe_put_provider_pin(payload, _provider, _pin), do: payload

  defp maybe_put_reasoning(payload, _model, nil), do: payload

  defp maybe_put_reasoning(payload, model, level) when is_binary(level) do
    case Reasoning.support(:utility, model) do
      {:selectable, _levels} = support ->
        case Reasoning.clamp(level, support) do
          clamped when is_binary(clamped) and clamped != "" ->
            Map.put(payload, "reasoning", %{"effort" => clamped})

          _ ->
            payload
        end

      _ ->
        payload
    end
  end

  defp build_headers(%{provider: provider} = route, api_key, opts) do
    base = [
      {"authorization", "Bearer #{api_key}"},
      {"content-type", "application/json"},
      {"accept", "application/json"}
    ]

    extra = Map.get(route, :extra_headers, [])

    provider_headers =
      case provider do
        :openrouter ->
          [
            {"http-referer", "https://pathguided.com"},
            {"x-title", "PathGuided Assembly Line"}
          ]

        :opencode_go ->
          session_id = Keyword.get(opts, :session_id) || "ses_pal_default"
          [{"x-opencode-session", session_id}]

        _ ->
          []
      end

    base ++ provider_headers ++ extra
  end

  # --- HTTP transport ---

  defp offline?, do: Application.get_env(:factory_harness_ui, :utility_offline, false)

  defp perform_http(url, headers, payload, req_opts, opts) do
    http_fun =
      Keyword.get(opts, :http_fun) ||
        Application.get_env(:factory_harness_ui, :utility_http_fun)

    cond do
      is_function(http_fun, 4) ->
        http_fun.(url, headers, payload, req_opts)

      is_function(http_fun, 3) ->
        http_fun.(url, headers, payload)

      offline?() ->
        {:error, :offline}

      true ->
        default_http_post(url, headers, payload, req_opts)
    end
  end

  defp default_http_post(url, headers, payload, req_opts) do
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)

    timeout_ms = Keyword.get(req_opts, :timeout_ms, @default_timeout_ms)
    connect_timeout_ms = min(timeout_ms, 10_000)

    charlist_headers =
      Enum.map(headers, fn {k, v} ->
        {String.to_charlist(k), String.to_charlist(v)}
      end)

    json_body = Jason.encode!(payload)

    http_opts = [
      autoredirect: false,
      timeout: timeout_ms,
      connect_timeout: connect_timeout_ms,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]

    request =
      {String.to_charlist(url), charlist_headers, ~c"application/json", json_body}

    case :httpc.request(:post, request, http_opts, body_format: :binary) do
      {:ok, {{_http_ver, status, _reason}, _resp_headers, body}} ->
        {:ok, status, body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp extract_completion_message(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> extract_completion_message(decoded)
      _ -> {:error, :invalid_response}
    end
  end

  defp extract_completion_message(%{"choices" => [%{"message" => %{} = msg} | _]}) do
    text = extract_message_content(msg["content"]) |> String.trim()
    tool_calls = if is_list(msg["tool_calls"]), do: msg["tool_calls"], else: []

    if text == "" and tool_calls == [] do
      {:error, :empty_response}
    else
      {:ok, %{content: text, tool_calls: tool_calls}}
    end
  end

  defp extract_completion_message(_), do: {:error, :invalid_response}

  defp extract_completion_text(body) when is_map(body), do: extract_from_decoded(body)

  defp extract_completion_text(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> extract_from_decoded(decoded)
      _ -> {:error, :invalid_response}
    end
  end

  defp extract_completion_text(_), do: {:error, :invalid_response}

  defp extract_from_decoded(%{"choices" => [%{"finish_reason" => reason} | _]})
       when reason != "stop",
       do: {:error, :invalid_response}

  defp extract_from_decoded(%{"choices" => [%{"message" => %{"content" => content}} | _]}) do
    text = extract_message_content(content) |> String.trim()
    if text == "", do: {:error, :empty_response}, else: {:ok, text}
  end

  defp extract_from_decoded(_), do: {:error, :invalid_response}

  defp extract_message_content(content) when is_binary(content), do: content

  defp extract_message_content(content) when is_list(content) do
    content
    |> Enum.flat_map(fn
      %{"type" => "text", "text" => text} when is_binary(text) -> [text]
      %{"text" => text} when is_binary(text) -> [text]
      _ -> []
    end)
    |> Enum.join("\n")
  end

  defp extract_message_content(_), do: ""

  defp extract_error_detail(body) when is_map(body) do
    case body do
      %{"error" => %{"message" => msg}} when is_binary(msg) -> msg
      %{"error" => msg} when is_binary(msg) -> msg
      %{"message" => msg} when is_binary(msg) -> msg
      other -> inspect(other)
    end
  end

  defp extract_error_detail(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> extract_error_detail(decoded)
      _ -> String.trim(body)
    end
  end

  defp extract_error_detail(other), do: inspect(other)

  # --- Handoff synthesis prompts & context ---

  defp normalize_target_type("design"), do: "design"
  defp normalize_target_type(:design), do: "design"
  defp normalize_target_type(_), do: "spec"

  defp handoff_system_prompt("design") do
    """
    You synthesize a crisp, actionable Design brief from a technical research thread.
    Return ONLY clean Markdown (no surrounding code fences) with these exact sections:
    ## Design Goal
    ## Key Insights & User Needs
    ## Relevant Code & Notes
    ## Constraints & Open Questions

    Rules:
    - Distill settled conclusions, user needs, and concrete constraints rather than quoting raw chat turns.
    - Preserve exact file paths, `file:line` references, and pinned note filenames verbatim.
    - Be concise, specific, and immediately actionable for UX exploration.
    """
    |> String.trim()
  end

  defp handoff_system_prompt("spec") do
    """
    You synthesize a crisp, actionable engineering Spec brief from a Research or Design thread.
    Return ONLY clean Markdown (no surrounding code fences) with these exact sections:
    ## Goal
    ## Key Findings & Decisions
    ## Relevant Code & Artifacts
    ## Scope & Constraints

    Rules:
    - Distill settled decisions, conclusions, and requirements rather than quoting raw chat transcripts.
    - Preserve exact repository file paths, `file:line` references, pinned note filenames, and any design package, HTML screen, `.md` guide, or capture paths verbatim.
    - Keep each section concise, scannable, and directly ready to seed `Write spec` or `Fast spec`.
    """
    |> String.trim()
  end

  defp build_handoff_user_prompt(%Thread{} = source_thread, target_type, selected_artifacts) do
    artifacts = Threads.list_handoff_artifacts(source_thread)
    selected_ids = resolve_selected_ids(selected_artifacts, artifacts)

    header =
      """
      Target handoff type: #{target_type}
      Source thread: #{source_thread.title} (##{source_thread.slug}, type: #{source_thread.thread_type})
      Repository path: #{source_thread.repo_path || "(not set)"}
      """
      |> String.trim()

    chat_section = gather_bounded_chat(source_thread)
    notes_section = gather_selected_notes(source_thread, artifacts, selected_ids)
    design_section = gather_selected_design_context(source_thread, artifacts, selected_ids)

    [header, chat_section, notes_section, design_section]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n---\n\n")
    |> truncate_bytes(@max_handoff_bytes)
  end

  defp resolve_selected_ids(nil, artifacts) do
    artifacts
    |> Enum.filter(& &1.default_selected)
    |> Enum.map(& &1.id)
    |> MapSet.new()
  end

  defp resolve_selected_ids(list, _artifacts) when is_list(list) do
    MapSet.new(list, &to_string/1)
  end

  defp resolve_selected_ids(_, _), do: MapSet.new()

  defp gather_bounded_chat(%Thread{id: thread_id}) do
    messages =
      thread_id
      |> Threads.chat_context()

    case messages do
      [] ->
        ""

      list ->
        # Keep the earliest framing message plus the newest messages within byte budget.
        selected = select_bounded_messages(list, @max_chat_context_bytes)

        body =
          Enum.map_join(selected, "\n\n", fn msg ->
            "### #{msg.author} (#{msg.role})\n#{String.trim(msg.body)}"
          end)

        "## Source Conversation\n\n" <> body
    end
  end

  defp select_bounded_messages([single], max_bytes) do
    [%{single | body: truncate_bytes(String.trim(single.body), max_bytes)}]
  end

  defp select_bounded_messages([first | rest], max_bytes) do
    first_capped = %{first | body: truncate_bytes(String.trim(first.body), min(2_000, max_bytes))}
    remaining = max(max_bytes - byte_size(first_capped.body) - 64, 0)

    {tail_rev, _used} =
      rest
      |> Enum.reverse()
      |> Enum.reduce_while({[], 0}, fn msg, {acc, used} ->
        capped_body = truncate_bytes(String.trim(msg.body), 3_000)
        entry_bytes = byte_size(capped_body) + 64

        if used + entry_bytes <= remaining do
          {:cont, {[%{msg | body: capped_body} | acc], used + entry_bytes}}
        else
          {:halt, {acc, used}}
        end
      end)

    [first_capped | tail_rev]
  end

  defp gather_selected_notes(source_thread, artifacts, selected_ids) do
    notes =
      Enum.filter(artifacts, fn a ->
        a.kind == "note" and
          (MapSet.member?(selected_ids, a.id) or MapSet.member?(selected_ids, a.name))
      end)

    {sections_rev, _used} =
      Enum.reduce_while(notes, {[], 0}, fn note, {acc, used} ->
        remaining = @max_total_notes_bytes - used

        if remaining <= 100 do
          {:halt, {acc, used}}
        else
          case SpecFiles.read_file(source_thread, note.name) do
            {:ok, content} ->
              trimmed = String.trim(content)

              if trimmed != "" and String.valid?(trimmed) do
                excerpt = truncate_bytes(trimmed, min(@max_note_bytes, remaining))
                section = "### Note: `#{note.name}`\n\n#{excerpt}"
                {:cont, {[section | acc], used + byte_size(section)}}
              else
                {:cont, {acc, used}}
              end

            _ ->
              {:cont, {acc, used}}
          end
        end
      end)

    case Enum.reverse(sections_rev) do
      [] -> ""
      list -> "## Selected Pinned Notes\n\n" <> Enum.join(list, "\n\n")
    end
  end

  defp gather_selected_design_context(%Thread{design_package_path: path}, artifacts, selected_ids)
       when is_binary(path) and path != "" do
    case DesignArtifacts.inspect_package(path) do
      %{valid?: true} = pkg ->
        include_brief? =
          Enum.any?(artifacts, fn a ->
            a.kind == "design_brief" and
              (MapSet.member?(selected_ids, a.id) or MapSet.member?(selected_ids, a.name))
          end)

        brief_part =
          if include_brief? and is_binary(pkg.brief_content) and
               String.trim(pkg.brief_content) != "" do
            "### Design Brief (`#{pkg.brief_path}`)\n\n" <>
              truncate_bytes(String.trim(pkg.brief_content), @max_brief_bytes)
          else
            nil
          end

        selected_screens =
          Enum.filter(artifacts, fn a ->
            a.kind == "design_screen" and
              (MapSet.member?(selected_ids, a.id) or MapSet.member?(selected_ids, a.name))
          end)

        screens_part =
          case selected_screens do
            [] ->
              nil

            list ->
              lines =
                bounded_listing(list, fn s ->
                  parts =
                    [
                      "- **#{s.label}** (`#{s.name}`): `#{Path.join(pkg.path, s.rel_path)}`",
                      if(s.md_rel, do: "  - Guide: `#{Path.join(pkg.path, s.md_rel)}`"),
                      if(s.capture_1280_rel,
                        do: "  - Capture 1280: `#{Path.join(pkg.path, s.capture_1280_rel)}`"
                      ),
                      if(s.capture_1440_rel,
                        do: "  - Capture 1440: `#{Path.join(pkg.path, s.capture_1440_rel)}`"
                      )
                    ]
                    |> Enum.reject(&is_nil/1)

                  Enum.join(parts, "\n")
                end)

              "### Selected Design Screens\n\n#{lines}"
          end

        case Enum.reject([brief_part, screens_part], &is_nil/1) do
          [] ->
            ""

          parts ->
            "## Linked Design Package (`#{pkg.path}`)\n\n" <> Enum.join(parts, "\n\n")
        end

      _ ->
        ""
    end
  end

  defp gather_selected_design_context(_, _, _), do: ""

  defp deterministic_handoff_fallback(source_thread, selected_artifacts, reason) do
    # Explicit selections are copied independently. The full local summary includes
    # every note, even those the user excluded.
    summary =
      if is_nil(selected_artifacts),
        do: Threads.distill_handoff_summary(source_thread),
        else: Threads.handoff_conversation(source_thread)

    {:fallback,
     %{
       summary: summary,
       reason: format_fallback_reason(reason),
       source: :deterministic
     }}
  end

  defp format_fallback_reason({:missing_api_key, provider}) do
    name = Credentials.provider_info(provider).name
    "No #{name} API key configured (connect #{name} in Accounts & Credentials for AI synthesis)."
  end

  defp format_fallback_reason({:http_error, status, detail}) when is_binary(detail) do
    "Synthesis request returned HTTP #{status}: #{detail}"
  end

  defp format_fallback_reason({:request_failed, detail}) when is_binary(detail) do
    "Synthesis request failed: #{detail}"
  end

  defp format_fallback_reason(:workspace_model_policy),
    do: "This workspace requires a model route the desktop cannot verify."

  defp format_fallback_reason(:unavailable), do: "Could not generate a handoff summary."

  defp format_fallback_reason(:unsupported_model),
    do: "Choose a supported utility model in Models."

  defp format_fallback_reason(:empty_response), do: "Model returned an empty synthesis response."
  defp format_fallback_reason(:invalid_response), do: "Model returned an unreadable response."
  defp format_fallback_reason(reason) when is_binary(reason), do: reason
  defp format_fallback_reason(reason), do: inspect(reason)

  # --- PR copy drafting prompts & parsing ---

  defp pr_copy_system_prompt do
    """
    You write clear, concise GitHub pull request titles and Markdown descriptions from a spec, diff summary, and run report.
    Return ONLY a JSON object with exact keys "title" and "body":
    {"title": "Concise imperative PR title (<= 72 chars)", "body": "## Summary\\n...\\n\\n## Changes\\n...\\n\\n## Verification\\n..."}

    Rules:
    - Keep the title under 72 characters, imperative mood, no trailing period.
    - Summarize actual behavior and file changes accurately; never fabricate tests or checks not supported by the context.
    """
    |> String.trim()
  end

  defp build_pr_copy_user_prompt(%Thread{} = thread, %Run{} = run, opts) do
    spec_excerpt =
      case SpecFiles.read_file(thread, "spec.md") do
        {:ok, content} ->
          trimmed = String.trim(content)
          if trimmed == "", do: "(no spec.md)", else: truncate_bytes(trimmed, @max_spec_bytes)

        _ ->
          "(no spec.md)"
      end

    diff_summary_result =
      case Keyword.get(opts, :diff_summary) do
        %{} = provided -> {:ok, provided}
        _ -> GitPr.draft_summary(run)
      end

    # A raw patch can contain source text from untracked files. Send only
    # filenames and line counts, including when a cached diff is supplied.
    files_section =
      case diff_summary_result do
        {:ok, %{files: []}} ->
          "(no changed files detected)"

        {:ok, %{files: files}} when is_list(files) ->
          bounded_listing(files, fn
            %{untracked: true, path: path} -> "- `#{path}` (untracked)"
            file -> "- `#{file.path}` (+#{file.additions} / -#{file.deletions})"
          end)

        _ ->
          "(diff summary unavailable)"
      end

    verification_section =
      run.id
      |> Threads.latest_verification_for_run()
      |> VerificationServer.format_verification_markdown()

    [
      "Thread: #{thread.title} (##{thread.slug})",
      "Run status: #{run.status}",
      "## Spec (`spec.md`)\n\n#{spec_excerpt}",
      "## Changed Files\n\n#{files_section}",
      format_run_result_for_pr(run),
      verification_section || ""
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n---\n\n")
    |> truncate_bytes(@max_pr_bytes)
  end

  defp format_run_result_for_pr(%Run{result_json: %{} = result}) do
    lines =
      [
        if(result["outcome"], do: "- Outcome: #{result["outcome"]}"),
        if(result["verdict"], do: "- Review verdict: #{result["verdict"]}"),
        if(is_binary(result["report"]) and String.trim(result["report"]) != "",
          do: "\n#{truncate_bytes(String.trim(result["report"]), 2_000)}"
        )
      ]
      |> Enum.reject(&is_nil/1)

    case lines do
      [] -> ""
      list -> "## Run Report\n\n" <> Enum.join(list, "\n")
    end
  end

  defp format_run_result_for_pr(_), do: ""

  defp parse_pr_copy_response(content) do
    with {:ok, %{"title" => title, "body" => body}} <- Jason.decode(strip_code_fences(content)),
         title when is_binary(title) <- non_blank_or_nil(title),
         body when is_binary(body) <- non_blank_or_nil(body),
         false <- String.contains?(title, ["\r", "\n"]) do
      {:ok, %{title: String.slice(title, 0, 72), body: body}}
    else
      _ -> {:error, :invalid_response}
    end
  end

  defp strip_code_fences(text) do
    trimmed = String.trim(text)

    case Regex.run(~r/^```(?:json|markdown|md)?\r?\n([\s\S]*?)\r?\n```$/i, trimmed) do
      [_, inner] -> String.trim(inner)
      _ -> trimmed
    end
  end

  # --- Helpers ---

  defp redact_secret(text, pattern) when is_binary(text) do
    text
    |> then(fn s ->
      if pattern, do: :binary.replace(s, pattern, "[REDACTED]", [:global]), else: s
    end)
    |> String.replace(~r/Bearer\s+[A-Za-z0-9._-]+/i, "Bearer [REDACTED]")
    |> String.replace(~r/sk-or-[A-Za-z0-9_-]{8,}/, "[REDACTED]")
    |> String.replace(~r/sk-[A-Za-z0-9_-]{16,}/, "[REDACTED]")
  end

  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason), do: inspect(reason)

  defp non_blank_or_nil(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank_or_nil(_), do: nil

  defp bounded_listing(entries, render) do
    {lines, _remaining} =
      Enum.reduce_while(entries, {[], @max_listing_bytes}, fn entry, {lines, remaining} ->
        line = render.(entry)
        size = byte_size(line) + 1

        if size <= remaining do
          {:cont, {[line | lines], remaining - size}}
        else
          omitted = length(entries) - length(lines)
          {:halt, {["… [#{omitted} omitted]" | lines], 0}}
        end
      end)

    lines |> Enum.reverse() |> Enum.join("\n")
  end

  defp truncate_bytes(text, max_bytes) when byte_size(text) <= max_bytes, do: text

  defp truncate_bytes(text, max_bytes) do
    suffix = "\n… [truncated]"
    String.byte_slice(text, 0, max_bytes - byte_size(suffix)) <> suffix
  end
end
