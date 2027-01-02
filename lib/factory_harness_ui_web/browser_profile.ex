defmodule FactoryHarnessUiWeb.BrowserProfile do
  @moduledoc """
  Installation-scoped browser identity.

  Cookie names carry an opaque suffix derived at runtime from the configured
  database identity and the signing (secret_key_base) identity, so independent
  installations on the same host (and any reconfiguration of either identity)
  use distinct cookies, while port, process, tab and workspace never affect it.
  """

  alias FactoryHarnessUi.ProfileImages

  @profile_salt "factory_profile_id"

  def scope do
    material = database_identity() <> "|" <> signing_identity()

    :crypto.hash(:sha256, material)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  def profile_cookie_name, do: "_factory_profile_" <> scope()
  def session_cookie_name, do: "_factory_harness_ui_key_" <> scope()

  def session_options do
    [
      store: :cookie,
      key: session_cookie_name(),
      signing_salt: "GmzmOrqH",
      same_site: "Lax"
    ]
  end

  def valid_profile_id?(value), do: ProfileImages.valid_id?(value)

  defp database_identity do
    repo_config = Application.get_env(:factory_harness_ui, FactoryHarnessUi.Repo) || []

    case Keyword.get(repo_config, :database) do
      db when is_binary(db) -> db
      db when is_list(db) -> inspect(db)
      _ -> System.get_env("DATABASE_PATH") || "factory_harness_ui.db"
    end
  rescue
    _ -> "factory_harness_ui.db"
  end

  defp signing_identity do
    endpoint_config =
      Application.get_env(:factory_harness_ui, FactoryHarnessUiWeb.Endpoint) || []

    case Keyword.get(endpoint_config, :secret_key_base) do
      secret when is_binary(secret) -> secret
      _ -> System.get_env("SECRET_KEY_BASE") || ""
    end
  rescue
    _ -> ""
  end

  @doc """
  Establishes (or renews) the signed profile cookie and the scoped session
  `profile_id`. Runs after session fetch on browser page requests only;
  creates no database record. Returns the connection.
  """
  def establish(conn) do
    name = profile_cookie_name()

    conn = Plug.Conn.fetch_cookies(conn, signed: [name])

    profile_id =
      case conn.cookies[name] do
        value when is_binary(value) ->
          if ProfileImages.valid_id?(value), do: value, else: ProfileImages.generate_id()

        _ ->
          ProfileImages.generate_id()
      end

    conn
    |> Plug.Conn.put_resp_cookie(name, profile_id,
      sign: true,
      http_only: true,
      same_site: "Lax",
      path: "/",
      max_age: 31_536_000
    )
    |> Plug.Conn.put_session("profile_id", profile_id)
  rescue
    _error ->
      # A page must still load; a later request can mint a fresh identity.
      conn
  end

  @doc "Salt used by Plug signed cookies for this cookie (name-derived by Plug)."
  def profile_salt, do: @profile_salt
end
