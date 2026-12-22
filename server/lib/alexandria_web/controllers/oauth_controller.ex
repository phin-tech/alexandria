defmodule AlexandriaWeb.OAuthController do
  @moduledoc """
  OAuth 2.1 Authorization Server endpoints for MCP clients (Claude Desktop,
  Claude Code, Cursor, VS Code, Codex CLI).

  - `GET /.well-known/oauth-protected-resource` (RFC 9728)
  - `GET /.well-known/oauth-protected-resource/mcp` (RFC 9728 path form)
  - `GET /.well-known/oauth-authorization-server` (RFC 8414)
  - `POST /oauth/register` (RFC 7591 Dynamic Client Registration)
  - `GET /oauth/authorize` (consent screen backed by Alexandria session)
  - `POST /oauth/authorize` (user approves/denies, redirects with PKCE code)
  - `POST /oauth/token` (single-use code + mandatory PKCE S256 -> revocable `alex_` token)
  """

  use AlexandriaWeb, :controller

  alias Alexandria.OAuth

  plug AlexandriaWeb.Plugs.RateLimit, :client_registration when action == :register

  def protected_resource(conn, _params) do
    if OAuth.enabled?() do
      json(conn, OAuth.protected_resource_metadata())
    else
      conn |> put_status(:not_found) |> json(%{error: "oauth_disabled"})
    end
  end

  def authorization_server(conn, _params) do
    if OAuth.enabled?() do
      json(conn, OAuth.authorization_server_metadata())
    else
      conn |> put_status(:not_found) |> json(%{error: "oauth_disabled"})
    end
  end

  def register(conn, params) do
    if not OAuth.enabled?() do
      conn |> put_status(:not_found) |> json(%{error: "oauth_disabled"})
    else
      case OAuth.register_client(params) do
        {:ok, client} ->
          conn
          |> put_status(:created)
          |> json(%{
            "client_id" => client.client_id,
            "client_name" => client.client_name,
            "redirect_uris" => client.redirect_uris,
            "token_endpoint_auth_method" => "none",
            "grant_types" => ["authorization_code"],
            "response_types" => ["code"]
          })

        {:error, cs} ->
          conn
          |> put_status(:bad_request)
          |> json(%{
            "error" => "invalid_client_metadata",
            "error_description" => format_errors(cs)
          })
      end
    end
  end

  def authorize(conn, params) do
    if not OAuth.enabled?() do
      send_resp(conn, :not_found, "MCP OAuth is disabled.")
    else
      case OAuth.validate_authorize_params(params) do
        {:ok, req} ->
          case conn.assigns[:current_user] do
            nil ->
              return_to =
                if conn.query_string == "" do
                  conn.request_path
                else
                  conn.request_path <> "?" <> conn.query_string
                end

              conn
              |> put_session(:oauth_return_to, return_to)
              |> put_flash(:info, "Sign in to authorize #{req.client.client_name}.")
              |> redirect(to: ~p"/login")

            user ->
              render_consent_page(conn, user, req)
          end

        {:error, reason} ->
          conn
          |> put_status(:bad_request)
          |> put_resp_content_type("text/plain")
          |> send_resp(:bad_request, "Invalid OAuth authorization request: #{reason}")
      end
    end
  end

  def authorize_decision(conn, params) do
    user = conn.assigns[:current_user]

    cond do
      not OAuth.enabled?() ->
        send_resp(conn, :not_found, "MCP OAuth is disabled.")

      is_nil(user) ->
        conn |> put_flash(:error, "Please sign in first.") |> redirect(to: ~p"/login")

      true ->
        case OAuth.validate_authorize_params(params) do
          {:ok, req} ->
            if params["decision"] == "allow" do
              case OAuth.issue_code(user, req) do
                {:ok, code} ->
                  redirect(conn, external: append_query(req.redirect_uri, %{"code" => code, "state" => req.state}))

                {:error, _} ->
                  redirect(conn, external: append_query(req.redirect_uri, %{"error" => "server_error", "state" => req.state}))
              end
            else
              redirect(conn, external: append_query(req.redirect_uri, %{"error" => "access_denied", "state" => req.state}))
            end

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> put_resp_content_type("text/plain")
            |> send_resp(:bad_request, "Invalid OAuth authorization request: #{reason}")
        end
    end
  end

  def token(conn, params) do
    if not OAuth.enabled?() do
      conn |> put_status(:not_found) |> json(%{"error" => "oauth_disabled"})
    else
      conn =
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("pragma", "no-cache")

      case OAuth.exchange_code(params) do
        {:ok, payload} ->
          json(conn, payload)

        {:error, :unsupported_grant_type} ->
          conn |> put_status(:bad_request) |> json(%{"error" => "unsupported_grant_type"})

        {:error, :invalid_client} ->
          conn |> put_status(:unauthorized) |> json(%{"error" => "invalid_client"})

        {:error, _} ->
          conn |> put_status(:bad_request) |> json(%{"error" => "invalid_grant"})
      end
    end
  end

  defp render_consent_page(conn, user, req) do
    csrf = Plug.CSRFProtection.get_csrf_token()
    esc = &Phoenix.HTML.html_escape/1
    esc_s = fn val -> val |> to_string() |> esc.() |> Phoenix.HTML.safe_to_string() end

    redirect_host =
      case URI.parse(req.redirect_uri) do
        %URI{scheme: s, host: h} when is_binary(h) and h != "" -> "#{s}://#{h}"
        %URI{scheme: s} when is_binary(s) -> "#{s}://"
        _ -> req.redirect_uri
      end

    state_input =
      if is_binary(req.state) and req.state != "" do
        ~s(<input type="hidden" name="state" value="#{esc_s.(req.state)}" />)
      else
        ""
      end

    html_body = """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Authorize #{esc_s.(req.client.client_name)} · Alexandria</title>
        <script src="/theme.js"></script>
        <link rel="stylesheet" href="/app.css" />
      </head>
      <body>
        <div class="auth-wrap">
          <div class="panel">
            <h1 class="page-title" style="font-size: 1.45rem; margin-bottom: 0.35rem;">
              Authorize #{esc_s.(req.client.client_name)}
            </h1>
            <p class="page-subtitle" style="margin-bottom: 1.15rem;">
              This MCP client wants access to Alexandria on behalf of
              <strong>#{esc_s.(user.email)}</strong>.
            </p>
            <div class="side-card" style="margin-bottom: 1.25rem;">
              <dl class="meta-list" style="margin: 0;">
                <dt>Client</dt>
                <dd>#{esc_s.(req.client.client_name)}</dd>
                <dt>Scope</dt>
                <dd class="mono">#{esc_s.(req.scope)} (your account's document roles)</dd>
                <dt>Redirects to</dt>
                <dd class="mono" style="word-break: break-all;">#{esc_s.(redirect_host)}</dd>
              </dl>
            </div>
            <p style="margin: 0 0 1rem; font-size: 0.82rem; color: var(--ink-muted);">
              Approving issues a revocable API token that you can view or revoke anytime under
              <strong>API Tokens</strong>.
            </p>
            <form method="post" action="/oauth/authorize" style="display: flex; gap: 0.6rem;">
              <input type="hidden" name="_csrf_token" value="#{esc_s.(csrf)}" />
              <input type="hidden" name="client_id" value="#{esc_s.(req.client.client_id)}" />
              <input type="hidden" name="redirect_uri" value="#{esc_s.(req.redirect_uri)}" />
              <input type="hidden" name="response_type" value="code" />
              <input type="hidden" name="code_challenge" value="#{esc_s.(req.code_challenge)}" />
              <input type="hidden" name="code_challenge_method" value="#{esc_s.(req.code_challenge_method)}" />
              <input type="hidden" name="scope" value="#{esc_s.(req.scope)}" />
              #{state_input}
              <button type="submit" name="decision" value="deny" class="btn" style="flex: 1;">Deny</button>
              <button type="submit" name="decision" value="allow" class="btn btn-primary" style="flex: 1;">Allow access</button>
            </form>
          </div>
        </div>
      </body>
    </html>
    """

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("content-security-policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; frame-ancestors 'none'")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_content_type("text/html")
    |> send_resp(:ok, html_body)
  end

  defp append_query(base_uri, params) do
    filtered =
      params
      |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
      |> Map.new()

    uri = URI.parse(base_uri)
    existing = if is_binary(uri.query) and uri.query != "", do: URI.decode_query(uri.query), else: %{}
    merged = Map.merge(existing, filtered)
    URI.to_string(%{uri | query: URI.encode_query(merged)})
  end

  defp format_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {field, errs} -> "#{field} #{Enum.join(errs, ", ")}" end)
  end
end
