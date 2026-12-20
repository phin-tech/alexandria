defmodule AlexandriaWeb.Plugs.Auth do
  @moduledoc """
  Authentication plugs supporting:
  - `Authorization: Bearer alex_...` API tokens (preferred for CLI/MCP/API clients)
  - Browser session cookie (`_alexandria_key`) for LiveView and same-origin GETs
  """

  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  alias Alexandria.Accounts

  def init(opts), do: opts

  def call(conn, opts), do: fetch_current_user(conn, opts)

  def fetch_current_user(conn, _opts) do
    case extract_bearer_token(conn) do
      {:ok, token} ->
        case Accounts.verify_api_token(token) do
          {:ok, user, api_token} ->
            conn
            |> assign(:current_user, user)
            |> assign(:current_api_token, api_token)
            |> assign(:auth_method, :bearer)

          {:error, _} ->
            conn
            |> assign(:current_user, nil)
            |> assign(:auth_method, :invalid_bearer)
        end

      :none ->
        fetch_session_user(conn)
    end
  end

  def fetch_api_user(conn, opts), do: fetch_current_user(conn, opts)

  def require_auth(conn, _opts) do
    case conn.assigns[:current_user] do
      nil ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "unauthorized", message: "Authentication required"})
        |> halt()

      _user ->
        conn
    end
  end

  def require_bearer_auth(conn, _opts) do
    case {conn.assigns[:auth_method], conn.assigns[:current_user]} do
      {:bearer, user} when not is_nil(user) ->
        conn

      _ ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "unauthorized", message: "Valid bearer API token required"})
        |> halt()
    end
  end

  @doc """
  Applies `Plug.CSRFProtection` only when the request authenticated via browser
  cookie session; bearer API token requests are exempt.
  """
  def protect_session_from_forgery(conn, _opts) do
    if conn.assigns[:auth_method] == :bearer do
      conn
    else
      Plug.CSRFProtection.call(conn, Plug.CSRFProtection.init([]))
    end
  end

  defp fetch_session_user(conn) do
    case get_session(conn, :session_token) do
      token when is_binary(token) ->
        case Accounts.verify_session_token(token) do
          {:ok, user} ->
            conn
            |> assign(:current_user, user)
            |> assign(:auth_method, :session)

          {:error, _} ->
            conn
            |> assign(:current_user, nil)
            |> assign(:auth_method, :none)
        end

      _ ->
        conn
        |> assign(:current_user, nil)
        |> assign(:auth_method, :none)
    end
  end

  defp extract_bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      [header | _] ->
        case String.split(header, " ", parts: 2) do
          [scheme, token] ->
            if String.downcase(scheme) == "bearer" and String.trim(token) != "" do
              {:ok, String.trim(token)}
            else
              :none
            end

          _ ->
            :none
        end

      [] ->
        :none
    end
  end
end
