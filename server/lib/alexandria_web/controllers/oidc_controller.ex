defmodule AlexandriaWeb.OIDCController do
  @moduledoc """
  Handles public OIDC config discovery and delegates Authorization Code + PKCE
  login/callback flows to `Assent.Strategy.OIDC` via `Alexandria.Accounts.OIDC`.
  """

  use AlexandriaWeb, :controller

  alias Alexandria.{Accounts, Documents}
  alias Alexandria.Accounts.OIDC

  @session_key :oidc_session_params

  def config(conn, _params) do
    json(conn, OIDC.public_config())
  end

  def login(conn, _params) do
    cfg = OIDC.config()

    if not OIDC.enabled?(cfg) do
      not_configured(conn)
    else
      case OIDC.authorize_url(cfg) do
        {:ok, %{url: url, session_params: session_params}} ->
          conn
          |> put_session(@session_key, session_params)
          |> redirect(external: url)

        {:error, reason} ->
          conn
          |> put_status(:bad_gateway)
          |> json(%{error: "oidc_authorize_failed", message: format_error(reason)})
      end
    end
  end

  def callback(conn, params) do
    cfg = OIDC.config()
    session_params = get_session(conn, @session_key)
    conn = delete_session(conn, @session_key)

    cond do
      not OIDC.enabled?(cfg) ->
        not_configured(conn)

      not is_map(session_params) ->
        unauthorized(conn, "Missing OIDC session parameters")

      true ->
        case OIDC.callback(params, session_params, cfg) do
          {:ok, %{user: oidc_user}} ->
            claims = %{
              provider: Keyword.fetch!(cfg, :issuer),
              subject: oidc_user["sub"],
              email: oidc_user["email"],
              name: oidc_user["name"],
              email_verified: oidc_user["email_verified"] == true
            }

            case Accounts.find_or_create_oidc_user(claims) do
              {:ok, user} ->
                Documents.redeem_pending_invites(user, get_session(conn, :pending_invite_token))
                token = Accounts.create_session_token(user)

                conn
                |> configure_session(renew: true)
                |> delete_session(:pending_invite_token)
                |> put_session(:session_token, token)
                |> put_flash(:info, "Signed in with #{Keyword.get(cfg, :provider_name, "SSO")}.")
                |> redirect(to: ~p"/")

              {:error, :email_not_verified} ->
                unauthorized(conn, "Email must be verified by identity provider to link an existing account")

              {:error, reason} ->
                unauthorized(conn, "Failed to sign in: #{format_error(reason)}")
            end

          {:error, reason} ->
            unauthorized(conn, "OIDC authentication failed: #{format_error(reason)}")
        end
    end
  end

  defp not_configured(conn) do
    conn
    |> put_status(:not_found)
    |> json(%{error: "oidc_not_configured", message: "OIDC/SSO is not configured"})
  end

  defp unauthorized(conn, msg) do
    conn
    |> put_status(:unauthorized)
    |> json(%{error: "oidc_auth_failed", message: msg})
  end

  defp format_error(err) when is_exception(err), do: Exception.message(err)
  defp format_error(err), do: inspect(err)
end
