defmodule Alexandria.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    base_children = [
      Alexandria.Repo,
      {Alexandria.RateLimit, clean_period: :timer.minutes(10)},
      {Phoenix.PubSub, name: Alexandria.PubSub},
      {Registry, keys: :unique, name: Alexandria.YDocRegistry},
      {DynamicSupervisor, strategy: :one_for_one, name: Alexandria.YDocSupervisor},
      {Alexandria.MCPServer, transport: {:streamable_http, start: true}},
      AlexandriaWeb.Endpoint
    ]

    children =
      case Application.get_env(:alexandria, :sandbox_server) do
        opts when is_list(opts) ->
          base_children ++ [{Bandit, [plug: AlexandriaWeb.SandboxPlug] ++ opts}]

        _ ->
          base_children
      end

    opts = [strategy: :one_for_one, name: Alexandria.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    AlexandriaWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
