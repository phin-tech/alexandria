defmodule AlexandriaWeb.AuthHooks do
  @moduledoc """
  LiveView `on_mount` hooks for loading and requiring the current browser user.
  """

  import Phoenix.LiveView
  import Phoenix.Component, only: [assign: 3]

  alias Alexandria.Accounts

  def on_mount(:mount_current_user, _params, session, socket) do
    {:cont, assign_current_user(socket, session)}
  end

  def on_mount(:require_authenticated_user, _params, session, socket) do
    socket = assign_current_user(socket, session)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      socket =
        socket
        |> put_flash(:error, "Please sign in to continue.")
        |> redirect(to: "/login")

      {:halt, socket}
    end
  end

  def on_mount(:require_admin, _params, session, socket) do
    socket = assign_current_user(socket, session)

    cond do
      is_nil(socket.assigns.current_user) ->
        {:halt,
         socket
         |> put_flash(:error, "Please sign in to continue.")
         |> redirect(to: "/login")}

      socket.assigns.current_user.is_admin != true ->
        {:halt,
         socket
         |> put_flash(:error, "Admin access required.")
         |> redirect(to: "/")}

      true ->
        {:cont, socket}
    end
  end

  defp assign_current_user(socket, session) do
    user =
      case session["session_token"] do
        token when is_binary(token) ->
          case Accounts.verify_session_token(token) do
            {:ok, u} -> u
            _ -> nil
          end

        _ ->
          nil
      end

    assign(socket, :current_user, user)
  end
end
