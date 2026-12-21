defmodule Alexandria.OAuth do
  @moduledoc """
  OAuth 2.1 Authorization Server for Alexandria's Streamable HTTP MCP endpoint.

  Implements:
  - RFC 9728 Protected Resource Metadata (`/.well-known/oauth-protected-resource`)
  - RFC 8414 Authorization Server Metadata (`/.well-known/oauth-authorization-server`)
  - RFC 7591 Dynamic Client Registration (`POST /oauth/register`)
  - OAuth 2.1 Authorization Code + mandatory PKCE `S256` (`/oauth/authorize`, `/oauth/token`)

  Access tokens issued by `/oauth/token` are standard revocable `alex_...` rows
  in `api_tokens` (stored as SHA-256 digests) so users can inspect and revoke
  connected MCP clients directly on `/settings/tokens`.
  """

  import Ecto.Query

  alias Alexandria.Accounts
  alias Alexandria.Accounts.User
  alias Alexandria.OAuth.{Client, Code}
  alias Alexandria.Repo

  @code_ttl_seconds 300
  @allowed_custom_schemes ~w(cursor vscode vscode-insiders claude windsurf zed)

  def enabled? do
    Application.get_env(:alexandria, :mcp_oauth_enabled, true) == true
  end

  def issuer do
    AlexandriaWeb.Endpoint.url() |> String.trim_trailing("/")
  end

  def resource_url do
    issuer() <> "/mcp"
  end

  def protected_resource_metadata do
    %{
      "resource" => resource_url(),
      "authorization_servers" => [issuer()],
      "bearer_methods_supported" => ["header"],
      "scopes_supported" => ["mcp"]
    }
  end

  def authorization_server_metadata do
    base = issuer()

    %{
      "issuer" => base,
      "authorization_endpoint" => "#{base}/oauth/authorize",
      "token_endpoint" => "#{base}/oauth/token",
      "registration_endpoint" => "#{base}/oauth/register",
      "response_types_supported" => ["code"],
      "grant_types_supported" => ["authorization_code"],
      "code_challenge_methods_supported" => ["S256"],
      "token_endpoint_auth_methods_supported" => ["none"],
      "scopes_supported" => ["mcp"]
    }
  end

  # ---------------------------------------------------------------------------
  # Dynamic Client Registration (RFC 7591)
  # ---------------------------------------------------------------------------

  def register_client(params) when is_map(params) do
    client_name =
      case params["client_name"] do
        s when is_binary(s) ->
          case String.trim(s) do
            "" -> "MCP Client"
            trimmed -> String.slice(trimmed, 0, 120)
          end

        _ ->
          "MCP Client"
      end

    redirect_uris =
      case params["redirect_uris"] do
        list when is_list(list) ->
          list |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.uniq()

        _ ->
          []
      end

    client_id = "axc_" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

    %Client{}
    |> Client.changeset(%{
      client_id: client_id,
      client_name: client_name,
      redirect_uris: redirect_uris,
      inserted_at: DateTime.utc_now()
    })
    |> Repo.insert()
  end

  def get_client(client_id) when is_binary(client_id) and client_id != "" do
    Repo.get_by(Client, client_id: client_id)
  end

  def get_client(_), do: nil

  def valid_redirect_uri?(uri_str) when is_binary(uri_str) do
    uri_str = String.trim(uri_str)

    cond do
      uri_str == "" or byte_size(uri_str) > 512 ->
        false

      String.contains?(uri_str, "#") ->
        false

      true ->
        case URI.parse(uri_str) do
          %URI{scheme: "https", host: host} when is_binary(host) and host != "" ->
            true

          %URI{scheme: "http", host: host} when host in ["localhost", "127.0.0.1", "[::1]", "::1"] ->
            true

          %URI{scheme: scheme} when scheme in @allowed_custom_schemes ->
            true

          _ ->
            false
        end
    end
  end

  def valid_redirect_uri?(_), do: false

  # ---------------------------------------------------------------------------
  # Authorization Requests & Single-Use Codes
  # ---------------------------------------------------------------------------

  def validate_authorize_params(params) when is_map(params) do
    client_id = params["client_id"]
    redirect_uri = params["redirect_uri"]
    response_type = params["response_type"]
    code_challenge = params["code_challenge"]
    code_challenge_method = params["code_challenge_method"]
    state = params["state"]
    scope = normalize_scope(params["scope"])

    with %Client{} = client <- get_client(client_id) || {:error, :invalid_client},
         :ok <- validate_registered_redirect(client, redirect_uri),
         :ok <- validate_response_type(response_type),
         :ok <- validate_pkce_challenge(code_challenge, code_challenge_method) do
      {:ok,
       %{
         client: client,
         redirect_uri: redirect_uri,
         code_challenge: code_challenge,
         code_challenge_method: code_challenge_method,
         state: state,
         scope: scope
       }}
    end
  end

  def issue_code(%User{} = user, %{
        client: %Client{client_id: client_id},
        redirect_uri: redirect_uri,
        code_challenge: challenge,
        code_challenge_method: method,
        scope: scope
      }) do
    plaintext = "axcode_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    now = DateTime.utc_now()
    expires_at = DateTime.add(now, @code_ttl_seconds, :second)

    attrs = %{
      code_hash: Accounts.hash_token(plaintext),
      client_id: client_id,
      user_id: user.id,
      redirect_uri: redirect_uri,
      code_challenge: challenge,
      code_challenge_method: method,
      scope: scope,
      expires_at: expires_at,
      inserted_at: now
    }

    case %Code{} |> Code.changeset(attrs) |> Repo.insert() do
      {:ok, _record} -> {:ok, plaintext}
      {:error, cs} -> {:error, cs}
    end
  end

  # ---------------------------------------------------------------------------
  # Token Exchange (PKCE S256 mandatory, single-use authorization code)
  # ---------------------------------------------------------------------------

  def exchange_code(params) when is_map(params) do
    grant_type = params["grant_type"]
    code = params["code"]
    client_id = params["client_id"]
    redirect_uri = params["redirect_uri"]
    code_verifier = params["code_verifier"]

    cond do
      grant_type != "authorization_code" ->
        {:error, :unsupported_grant_type}

      not is_binary(code) or code == "" ->
        {:error, :invalid_grant}

      not is_binary(code_verifier) or byte_size(code_verifier) < 43 or byte_size(code_verifier) > 128 ->
        {:error, :invalid_grant}

      true ->
        digest = Accounts.hash_token(code)
        now = DateTime.utc_now()

        Repo.transaction(fn ->
          query =
            from c in Code,
              where: c.code_hash == ^digest,
              lock: "FOR UPDATE",
              preload: [:user]

          with %Code{} = record <- Repo.one(query) || Repo.rollback(:invalid_grant),
               true <- is_nil(record.used_at) || Repo.rollback(:invalid_grant),
               true <- DateTime.compare(record.expires_at, now) == :gt || Repo.rollback(:invalid_grant),
               true <- record.client_id == client_id || Repo.rollback(:invalid_grant),
               true <- record.redirect_uri == redirect_uri || Repo.rollback(:invalid_grant),
               true <- verify_pkce_s256(code_verifier, record.code_challenge) || Repo.rollback(:invalid_grant),
               %Client{} = client <- get_client(record.client_id) || Repo.rollback(:invalid_client) do
            record
            |> Ecto.Changeset.change(used_at: now)
            |> Repo.update!()

            token_label = "MCP: #{client.client_name}"

            case Accounts.create_api_token(record.user, token_label) do
              {:ok, _api_token, plaintext} ->
                %{
                  "access_token" => plaintext,
                  "token_type" => "Bearer",
                  "scope" => record.scope
                }

              {:error, _cs} ->
                Repo.rollback(:token_issue_failed)
            end
          end
        end)
    end
  end

  def verify_pkce_s256(verifier, expected_challenge)
      when is_binary(verifier) and is_binary(expected_challenge) do
    computed =
      :crypto.hash(:sha256, verifier)
      |> Base.url_encode64(padding: false)

    byte_size(computed) == byte_size(expected_challenge) and
      Plug.Crypto.secure_compare(computed, expected_challenge)
  end

  def verify_pkce_s256(_, _), do: false

  defp validate_registered_redirect(%Client{redirect_uris: uris}, redirect_uri) do
    if is_binary(redirect_uri) and redirect_uri in uris do
      :ok
    else
      {:error, :invalid_redirect_uri}
    end
  end

  defp validate_response_type("code"), do: :ok
  defp validate_response_type(_), do: {:error, :unsupported_response_type}

  defp validate_pkce_challenge(challenge, "S256")
       when is_binary(challenge) and byte_size(challenge) >= 43 and byte_size(challenge) <= 128 do
    :ok
  end

  defp validate_pkce_challenge(_, _), do: {:error, :invalid_pkce}

  defp normalize_scope(_), do: "mcp"
end
