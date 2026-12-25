import Config

if database_url = System.get_env("DATABASE_URL") do
  config :alexandria, Alexandria.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")
end

if renderer_cli = System.get_env("ALEXANDRIA_RENDERER_CLI") do
  config :alexandria, :renderer_cli, renderer_cli
end

if node_bin = System.get_env("ALEXANDRIA_NODE_BIN") do
  config :alexandria, :node_bin, node_bin
end

if storage_dir = System.get_env("ALEXANDRIA_STORAGE_DIR") do
  config :alexandria, :storage_dir, storage_dir
end

if sandbox_origin = System.get_env("ALEXANDRIA_SANDBOX_URL") do
  config :alexandria, :sandbox_origin, sandbox_origin
end

if sandbox_port = System.get_env("SANDBOX_PORT") do
  config :alexandria, :sandbox_server,
    ip: {0, 0, 0, 0},
    port: String.to_integer(sandbox_port)
end

if raw_ancestors = System.get_env("SANDBOX_FRAME_ANCESTORS") do
  ancestors =
    raw_ancestors
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))

  config :alexandria, :sandbox_frame_ancestors, ancestors
end

if raw_signups = System.get_env("ALLOW_SIGNUPS") do
  enabled = String.downcase(String.trim(raw_signups)) not in ["false", "0", "no", "off"]
  config :alexandria, :allow_signups, enabled
end

if client_ip_header = System.get_env("CLIENT_IP_HEADER") do
  config :alexandria, :client_ip_header, client_ip_header |> String.trim() |> String.downcase()
end

if raw_oauth = System.get_env("MCP_OAUTH_ENABLED") do
  enabled = String.downcase(String.trim(raw_oauth)) not in ["false", "0", "no", "off"]
  config :alexandria, :mcp_oauth_enabled, enabled
end

# Optional OAuth 2.0 / OIDC SSO (Okta, Entra ID, Google Workspace, Keycloak)
if oidc_issuer = System.get_env("OIDC_ISSUER") do
  config :alexandria, :oidc,
    issuer: oidc_issuer,
    client_id: System.get_env("OIDC_CLIENT_ID"),
    client_secret: System.get_env("OIDC_CLIENT_SECRET"),
    redirect_uri: System.get_env("OIDC_REDIRECT_URI"),
    scopes: System.get_env("OIDC_SCOPES") || "openid profile email",
    provider_name: System.get_env("OIDC_PROVIDER_NAME") || "SSO"
end

# More OIDC providers beside the one above. OIDC_PROVIDERS=google,okta reads
# OIDC_GOOGLE_CLIENT_ID, OIDC_OKTA_ISSUER and so on, and each provider signs in
# at /auth/oidc/<id>/login.
if raw_providers = System.get_env("OIDC_PROVIDERS") do
  known = %{"google" => {"https://accounts.google.com", "Google"}}

  providers =
    for id <- String.split(raw_providers, [",", " "], trim: true) do
      if id == "default" or not Regex.match?(~r/\A[a-z0-9][a-z0-9_-]*\z/, id) do
        raise "OIDC_PROVIDERS: #{inspect(id)} is not a valid provider id (use a-z, 0-9, - and _; \"default\" is reserved)"
      end

      {issuer, name} = Map.get(known, id, {nil, String.capitalize(id)})
      prefix = "OIDC_" <> (id |> String.upcase() |> String.replace("-", "_")) <> "_"
      env = fn key -> System.get_env(prefix <> key) end

      [
        id: id,
        issuer: env.("ISSUER") || issuer,
        client_id: env.("CLIENT_ID"),
        client_secret: env.("CLIENT_SECRET"),
        redirect_uri: env.("REDIRECT_URI"),
        scopes: env.("SCOPES") || "openid profile email",
        provider_name: env.("PROVIDER_NAME") || name
      ]
    end

  config :alexandria, :oidc_providers, providers
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise "environment variable DATABASE_URL is missing"

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "environment variable SECRET_KEY_BASE is missing"

  host = System.get_env("PHX_HOST") || "localhost"
  port = String.to_integer(System.get_env("PORT") || "4000")

  extra_origins =
    case System.get_env("PHX_EXTRA_ORIGINS") do
      nil -> []
      "" -> []
      s -> s |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    end

  allowed_origins = Enum.uniq(["https://#{host}" | extra_origins])

  if is_nil(Application.get_env(:alexandria, :sandbox_frame_ancestors)) do
    config :alexandria, :sandbox_frame_ancestors, allowed_origins
  end

  repo_ssl =
    case System.get_env("DATABASE_SSL") do
      "true" -> [verify: :verify_none]
      "require" -> [verify: :verify_none]
      _ -> false
    end

  repo_opts = [
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")
  ]

  repo_opts = if repo_ssl, do: Keyword.put(repo_opts, :ssl, repo_ssl), else: repo_opts

  config :alexandria, Alexandria.Repo, repo_opts

  config :alexandria, AlexandriaWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    check_origin: allowed_origins,
    http: [ip: {0, 0, 0, 0}, port: port],
    secret_key_base: secret_key_base,
    server: true
end
