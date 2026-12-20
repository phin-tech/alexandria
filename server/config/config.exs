import Config

config :alexandria,
  ecto_repos: [Alexandria.Repo],
  generators: [timestamp_type: :utc_datetime_usec, binary_id: true],
  storage_adapter: Alexandria.Storage.LocalAdapter,
  storage_dir: Path.expand("../priv/uploads", __DIR__),
  renderer_adapter: Alexandria.Renderer.NodeAdapter,
  renderer_cli: Path.expand("../../renderer/dist/cli.js", __DIR__),
  renderer_timeout_ms: 15_000,
  node_bin: System.find_executable("node")

config :alexandria, AlexandriaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: AlexandriaWeb.ErrorJSON, html: AlexandriaWeb.ErrorHTML],
    layout: false
  ],
  pubsub_server: Alexandria.PubSub,
  live_view: [signing_salt: "aL3xAndR1aLvS4lt"]

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, Jason

import_config "#{config_env()}.exs"
