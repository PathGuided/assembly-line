defmodule FactoryHarnessUi.Qa.Site do
  @moduledoc """
  Target web application environment registered for a workspace's QA suites.

  `base_url` is strictly validated to allow only local loopback HTTP
  (`http://localhost:*`, `http://127.0.0.1:*`, `http://[::1]:*`) or explicit
  `https://` origins, rejecting dangerous schemes (`file://`, `javascript:`,
  `data:`), embedded credentials, and cloud metadata / link-local hosts.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias FactoryHarnessUi.FrozenData
  alias FactoryHarnessUi.Workspaces.Workspace

  @slug_regex ~r/^[a-z0-9][a-z0-9_-]{0,63}$/
  @auth_statuses ~w(none valid expired unverified)
  @blocked_hosts MapSet.new([
                   "metadata.google.internal",
                   "metadata",
                   "169.254.169.254",
                   "100.100.100.200",
                   "0.0.0.0"
                 ])

  schema "qa_sites" do
    field :slug, :string
    field :name, :string
    field :base_url, :string
    field :start_command, :string
    field :health_path, :string, default: "/"
    field :repository, :string
    field :frozen_dataset_ref, :string
    field :auth_profile_status, :string, default: "none"
    field :auth_checked_at, :utc_datetime

    belongs_to :workspace, Workspace

    timestamps(type: :utc_datetime)
  end

  def auth_statuses, do: @auth_statuses

  @doc false
  def changeset(site, attrs) do
    site
    |> cast(attrs, [
      :workspace_id,
      :slug,
      :name,
      :base_url,
      :start_command,
      :health_path,
      :repository,
      :frozen_dataset_ref,
      :auth_profile_status,
      :auth_checked_at
    ])
    |> normalize_fields()
    |> validate_required([
      :workspace_id,
      :slug,
      :name,
      :base_url,
      :health_path,
      :auth_profile_status
    ])
    |> validate_format(:slug, @slug_regex,
      message: "must start with a lowercase letter or digit and use only a-z, 0-9, -, _"
    )
    |> validate_length(:name, min: 1, max: 120)
    |> validate_inclusion(:auth_profile_status, @auth_statuses)
    |> validate_base_url()
    |> validate_health_path()
    |> validate_frozen_ref()
    |> unique_constraint([:workspace_id, :slug])
    |> foreign_key_constraint(:workspace_id)
  end

  @doc "Validates a site `base_url`, returning `{:ok, normalized_origin}` or `{:error, reason}`."
  @spec validate_origin(term()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_origin(url) when is_binary(url) do
    trimmed = String.trim(url)

    case URI.parse(trimmed) do
      %URI{scheme: scheme, host: host, userinfo: userinfo, query: query, fragment: fragment} = uri
      when is_binary(scheme) and is_binary(host) and host != "" ->
        scheme = String.downcase(scheme)
        down_host = String.downcase(host)

        cond do
          is_binary(userinfo) and userinfo != "" ->
            {:error, "must not include embedded credentials"}

          is_binary(query) or is_binary(fragment) ->
            {:error, "must be a clean origin without query parameters or fragments"}

          blocked_host?(down_host) ->
            {:error, "refuses link-local, metadata, or wildcard hosts"}

          scheme == "https" ->
            {:ok, format_origin(uri, scheme, down_host)}

          scheme == "http" and loopback_host?(down_host) ->
            {:ok, format_origin(uri, scheme, down_host)}

          scheme == "http" ->
            {:error,
             "plain http:// is only allowed for localhost or 127.0.0.1; use https:// for remote sites"}

          true ->
            {:error, "must use https:// or loopback http://"}
        end

      _ ->
        {:error, "must be a valid http(s) origin URL"}
    end
  end

  def validate_origin(_), do: {:error, "must be a valid http(s) origin URL"}

  defp normalize_fields(changeset) do
    changeset
    |> update_change(:slug, &trim_downcase/1)
    |> update_change(:name, &trim_string/1)
    |> update_change(:base_url, &trim_trailing_slash/1)
    |> update_change(:health_path, fn
      nil -> "/"
      "" -> "/"
      val when is_binary(val) -> String.trim(val)
      val -> val
    end)
    |> update_change(:frozen_dataset_ref, &blank_to_nil/1)
    |> update_change(:start_command, &blank_to_nil/1)
    |> update_change(:repository, &blank_to_nil/1)
  end

  defp validate_base_url(changeset) do
    case get_field(changeset, :base_url) do
      nil ->
        changeset

      url ->
        case validate_origin(url) do
          {:ok, normalized} -> put_change(changeset, :base_url, normalized)
          {:error, msg} -> add_error(changeset, :base_url, msg)
        end
    end
  end

  defp validate_health_path(changeset) do
    case get_field(changeset, :health_path) do
      path when is_binary(path) ->
        cond do
          not String.starts_with?(path, "/") ->
            add_error(changeset, :health_path, "must start with /")

          String.contains?(path, ["..", "\n", "\r", "\\"]) ->
            add_error(changeset, :health_path, "contains invalid path characters")

          byte_size(path) > 256 ->
            add_error(changeset, :health_path, "is too long")

          true ->
            changeset
        end

      _ ->
        changeset
    end
  end

  defp validate_frozen_ref(changeset) do
    case get_field(changeset, :frozen_dataset_ref) do
      nil ->
        changeset

      ref when is_binary(ref) ->
        case FrozenData.parse_ref(ref) do
          {:ok, _} ->
            changeset

          {:error, _} ->
            add_error(changeset, :frozen_dataset_ref, "must be a valid frozen:<id>@<16-hex> ref")
        end
    end
  end

  defp loopback_host?(host) when host in ["localhost", "127.0.0.1", "::1"], do: true
  defp loopback_host?(_), do: false

  defp blocked_host?(host) do
    MapSet.member?(@blocked_hosts, host) or
      String.starts_with?(host, "169.254.") or
      String.starts_with?(host, "fe80:") or
      String.ends_with?(host, ".internal") or
      invalid_ip_host?(host)
  end

  defp invalid_ip_host?(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, {169, 254, _, _}} -> true
      {:ok, {0, _, _, _}} -> true
      {:ok, {0, 0, 0, 0, 0, 0, 0, 0}} -> true
      _ -> false
    end
  end

  defp format_origin(%URI{port: port, path: path}, scheme, host) do
    formatted_host = if String.contains?(host, ":"), do: "[#{host}]", else: host

    port_suffix =
      cond do
        is_nil(port) -> ""
        scheme == "http" and port == 80 -> ""
        scheme == "https" and port == 443 -> ""
        true -> ":#{port}"
      end

    clean_path =
      case path do
        nil -> ""
        "" -> ""
        "/" -> ""
        p -> String.trim_trailing(p, "/")
      end

    "#{scheme}://#{formatted_host}#{port_suffix}#{clean_path}"
  end

  defp trim_downcase(val) when is_binary(val), do: val |> String.trim() |> String.downcase()
  defp trim_downcase(val), do: val

  defp trim_string(val) when is_binary(val), do: String.trim(val)
  defp trim_string(val), do: val

  defp trim_trailing_slash(val) when is_binary(val),
    do: val |> String.trim() |> String.trim_trailing("/")

  defp trim_trailing_slash(val), do: val

  defp blank_to_nil(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(val), do: val
end
