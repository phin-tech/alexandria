defmodule AlexandriaWeb.OIDCController do
  @moduledoc """
  Handles public OIDC config discovery and delegates Authorization Code + PKCE
  login/callback flows to `Assent.Strategy.OIDC` via `Alexandria.Accounts.OIDC`.

  Every failed sign-in shows the visitor the same message, so nobody can tell
  whether an address is on the allowlist. The reason is logged.
  """

  use AlexandriaWeb, :controller

  require Logger

  alias Alexandria.{Accounts, Documents}
  alias Alexandria.Accounts.OIDC

  @session_key :oidc_session_params

  def config(conn, _params) do
    json(conn, OIDC.public_config())
  end

  def login(conn, params) do
    with_provider(conn, params, fn cfg ->
      case OIDC.authorize_url(cfg) do
        {:ok, %{url: url, session_params: session_params}} ->
          conn
          |> put_session(@session_key, {cfg[:id], session_params})
          |> redirect(external: url)

        {:error, reason} ->
          sign_in_failed(conn, cfg, reason)
      end
    end)
  end

  def callback(conn, params) do
    with_provider(conn, params, fn cfg ->
      session = get_session(conn, @session_key)
      conn = delete_session(conn, @session_key)

      with {:ok, session_params} <- session_params_for(session, cfg[:id]),
           {:ok, %{user: claims}} <- OIDC.callback(params, session_params, cfg),
           {:ok, user} <- find_or_create_user(claims, cfg) do
        sign_in(conn, user, cfg)
      else
        {:error, reason} -> sign_in_failed(conn, cfg, reason)
      end
    end)
  end

  defp with_provider(conn, params, fun) do
    cfg = if id = params["provider"], do: OIDC.provider(id), else: OIDC.provider()

    if cfg do
      fun.(cfg)
    else
      conn
      |> put_status(:not_found)
      |> json(%{error: "oidc_not_configured", message: "OIDC/SSO is not configured"})
    end
  end

  # The state, nonce and PKCE verifier only count for the provider they were made for.
  defp session_params_for({id, %{} = session_params}, id), do: {:ok, session_params}
  defp session_params_for(_, _), do: {:error, :missing_session_params}

  defp find_or_create_user(claims, cfg) do
    result =
      Accounts.find_or_create_oidc_user(%{
        provider: Keyword.fetch!(cfg, :issuer),
        subject: claims["sub"],
        email: claims["email"],
        name: claims["name"],
        email_verified: claims["email_verified"] == true
      })

    with {:error, reason} when is_atom(reason) <- result do
      {:error, {reason, claims["email"]}}
    end
  end

  defp sign_in(conn, user, cfg) do
    Documents.redeem_pending_invites(user, get_session(conn, :pending_invite_token))
    token = Accounts.create_session_token(user)

    dest =
      case get_session(conn, :oauth_return_to) do
        "/oauth/authorize" <> _ = return_to -> return_to
        _ -> ~p"/"
      end

    conn
    |> configure_session(renew: true)
    |> delete_session(:oauth_return_to)
    |> delete_session(:pending_invite_token)
    |> put_session(:session_token, token)
    |> put_flash(:info, "Signed in with #{OIDC.provider_name(cfg)}.")
    |> redirect(to: dest)
  end

  defp sign_in_failed(conn, cfg, reason) do
    Logger.warning("OIDC sign-in failed (#{cfg[:id]}): #{format_error(reason)}")

    conn
    |> put_flash(:error, "We couldn't sign you in. Please try again.")
    |> redirect(to: ~p"/login")
  end

  defp format_error(err) when is_exception(err), do: Exception.message(err)
  defp format_error(%Ecto.Changeset{errors: errors}), do: inspect(errors)
  defp format_error(err), do: inspect(err)
end
