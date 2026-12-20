defmodule Alexandria.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Alexandria.Repo,
      {Phoenix.PubSub, name: Alexandria.PubSub},
      AlexandriaWeb.Presence,
      {Registry, keys: :unique, name: Alexandria.Collaboration.RoomRegistry},
      {DynamicSupervisor, strategy: :one_for_one, name: Alexandria.Collaboration.RoomSupervisor},
      {Registry, keys: :unique, name: Alexandria.YDocRegistry},
      {DynamicSupervisor, strategy: :one_for_one, name: Alexandria.YDocSupervisor},
      {Alexandria.MCPServer, transport: {:streamable_http, start: true}},
      AlexandriaWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Alexandria.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    AlexandriaWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
