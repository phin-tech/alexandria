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

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise "environment variable DATABASE_URL is missing"

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "environment variable SECRET_KEY_BASE is missing"

  host = System.get_env("PHX_HOST") || "localhost"
  port = String.to_integer(System.get_env("PORT") || "4000")

  config :alexandria, Alexandria.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")

  config :alexandria, AlexandriaWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0}, port: port],
    secret_key_base: secret_key_base,
    server: true
end
