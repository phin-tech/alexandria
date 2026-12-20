defmodule AlexandriaWeb.API.HealthController do
  use AlexandriaWeb, :controller

  def index(conn, _params) do
    json(conn, %{status: "ok", service: "alexandria"})
  end
end
