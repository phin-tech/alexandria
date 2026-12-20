defmodule AlexandriaWeb.ConnCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint AlexandriaWeb.Endpoint

      use AlexandriaWeb, :verified_routes

      import Plug.Conn
      import Phoenix.ConnTest
      import AlexandriaWeb.ConnCase
    end
  end

  setup tags do
    Alexandria.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
