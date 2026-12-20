defmodule AlexandriaWeb.CollabSocket do
  @moduledoc """
  WebSocket transport for real-time Yjs collaboration (`y-phoenix-channel`).

  Authenticates via:
  1. `params["token"]` (`alex_*` bearer API token) — invalid token rejects connect.
  2. Browser cookie session (`_alexandria_key` containing `session_token`).
  3. Anonymous connection (read-only access to `shared` documents only).
  """

  use Phoenix.Socket

  alias Alexandria.Accounts

  channel "doc:*", AlexandriaWeb.CollabChannel

  @impl true
  def connect(params, socket, connect_info) do
    case params["token"] do
      token when is_binary(token) and token != "" ->
        case Accounts.verify_api_token(token) do
          {:ok, user, api_token} ->
            {:ok,
             socket
             |> assign(:current_user, user)
             |> assign(:current_api_token, api_token)
             |> assign(:auth_method, :bearer)}

          {:error, _} ->
            :error
        end

      _ ->
        case connect_info do
          %{session: %{"session_token" => session_token}} when is_binary(session_token) ->
            case Accounts.verify_session_token(session_token) do
              {:ok, user} ->
                {:ok,
                 socket
                 |> assign(:current_user, user)
                 |> assign(:auth_method, :session)}

              {:error, _} ->
                {:ok,
                 socket
                 |> assign(:current_user, nil)
                 |> assign(:auth_method, :anonymous)}
            end

          _ ->
            {:ok,
             socket
             |> assign(:current_user, nil)
             |> assign(:auth_method, :anonymous)}
        end
    end
  end

  @impl true
  def id(%{assigns: %{current_user: %{id: user_id}}}) when is_binary(user_id) do
    "collab_socket:#{user_id}"
  end

  def id(_socket), do: nil
end
