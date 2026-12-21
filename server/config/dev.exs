import Config

config :alexandria, Alexandria.Repo,
  username: System.get_env("PGUSER") || "postgres",
  password: System.get_env("PGPASSWORD") || "postgres",
  hostname: System.get_env("PGHOST") || "localhost",
  port: String.to_integer(System.get_env("PGPORT") || "5432"),
  database: System.get_env("PGDATABASE") || "alexandria_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :alexandria, AlexandriaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4000],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base:
    "dev_only_secret_key_base_alexandria_local_development_change_in_prod_0123456789abcdef",
  watchers: []

config :alexandria,
  sandbox_origin: "http://127.0.0.1:4001",
  sandbox_frame_ancestors: ["http://localhost:4000", "http://127.0.0.1:4000"],
  sandbox_server: [ip: {127, 0, 0, 1}, port: 4001]

config :logger, :console, format: "[$level] $message\n"
config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime
config :phoenix_live_view, :debug_heex_annotations, true
