import Config

config :pbkdf2_elixir, :rounds, 1

config :alexandria, Alexandria.Repo,
  username: System.get_env("PGUSER") || "postgres",
  password: System.get_env("PGPASSWORD") || "postgres",
  hostname: System.get_env("PGHOST") || "localhost",
  port: String.to_integer(System.get_env("PGPORT") || "5432"),
  database: System.get_env("PGDATABASE") || "alexandria_test",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :alexandria,
  rate_limits: false,
  storage_dir: Path.join(System.tmp_dir!(), "alexandria_test_uploads_#{System.unique_integer([:positive])}"),
  sandbox_origin: "http://127.0.0.1:4003",
  sandbox_frame_ancestors: ["http://127.0.0.1:4002", "http://localhost:4002"]

config :alexandria, AlexandriaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base:
    "test_only_secret_key_base_alexandria_automated_tests_only_0123456789abcdef0123456789",
  server: false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime
