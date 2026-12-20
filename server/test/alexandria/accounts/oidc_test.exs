defmodule Alexandria.Accounts.OIDCTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest

  @endpoint AlexandriaWeb.Endpoint

  alias Alexandria.Accounts.OIDC

  @static_discovery %{
    "issuer" => "https://idp.example.com",
    "authorization_endpoint" => "https://idp.example.com/oauth2/authorize",
    "token_endpoint" => "https://idp.example.com/oauth2/token",
    "jwks_uri" => "https://idp.example.com/oauth2/keys",
    "id_token_signing_alg_values_supported" => ["RS256"]
  }

  test "disabled config returns safe public JSON without secrets" do
    cfg = [issuer: nil, client_id: nil, client_secret: "super-secret", redirect_uri: nil, provider_name: "Okta"]
    refute OIDC.enabled?(cfg)

    pub = OIDC.public_config(cfg)
    assert pub == %{enabled: false, provider_name: "Okta", login_url: nil}
    refute Map.has_key?(pub, :client_secret)
    assert {:error, :oidc_not_configured} = OIDC.assent_config(cfg)
    assert {:error, :oidc_not_configured} = OIDC.authorize_url(cfg)
  end

  test "enabled config returns login_url without leaking client_secret" do
    cfg = [
      issuer: "https://idp.example.com",
      client_id: "alexandria-web",
      client_secret: "super-secret",
      redirect_uri: "https://app.example.com/auth/oidc/callback",
      provider_name: "Google Workspace"
    ]

    assert OIDC.enabled?(cfg)
    pub = OIDC.public_config(cfg)
    assert pub == %{enabled: true, provider_name: "Google Workspace", login_url: "/auth/oidc/login"}
    refute Map.has_key?(pub, :client_secret)
  end

  test "assent_config enables PKCE code_verifier, nonce, and state and handles public clients" do
    confidential_cfg = [
      issuer: "https://idp.example.com",
      client_id: "client-1",
      client_secret: "secret-1",
      redirect_uri: "https://app.example.com/auth/oidc/callback",
      scopes: "openid email profile"
    ]

    assert {:ok, acfg} = OIDC.assent_config(confidential_cfg)
    assert acfg[:base_url] == "https://idp.example.com"
    assert acfg[:client_id] == "client-1"
    assert acfg[:client_secret] == "secret-1"
    assert acfg[:code_verifier] == true
    assert acfg[:nonce] == true
    assert acfg[:state] == true
    assert acfg[:authorization_params] == [scope: "openid email profile"]

    public_cfg = Keyword.delete(confidential_cfg, :client_secret)
    assert {:ok, pcfg} = OIDC.assent_config(public_cfg)
    assert pcfg[:client_authentication_method] == :none
    refute Keyword.has_key?(pcfg, :client_secret)
  end

  test "authorize_url delegates to Assent.Strategy.OIDC and emits PKCE, state, and nonce" do
    cfg = [
      issuer: "https://idp.example.com",
      client_id: "alexandria-web",
      client_secret: "super-secret",
      redirect_uri: "https://app.example.com/auth/oidc/callback",
      openid_configuration: @static_discovery
    ]

    assert {:ok, %{url: url, session_params: session_params}} = OIDC.authorize_url(cfg)

    uri = URI.parse(url)
    assert uri.scheme == "https"
    assert uri.host == "idp.example.com"
    assert uri.path == "/oauth2/authorize"

    query = URI.decode_query(uri.query)
    assert query["response_type"] == "code"
    assert query["client_id"] == "alexandria-web"
    assert query["code_challenge_method"] == "S256"
    assert is_binary(query["code_challenge"])
    assert is_binary(query["state"])
    assert is_binary(query["nonce"])
    assert is_binary(session_params[:state])
    assert is_binary(session_params[:nonce])
    assert is_binary(session_params[:code_verifier])
  end

  test "HTTP endpoints return safe config and 404 when OIDC is unconfigured" do
    cfg_conn =
      build_conn()
      |> Phoenix.ConnTest.dispatch(@endpoint, :get, "/api/v1/auth/oidc/config", nil)

    body = json_response(cfg_conn, 200)
    assert body["enabled"] == false
    assert body["login_url"] == nil

    login_conn =
      build_conn()
      |> Phoenix.ConnTest.dispatch(@endpoint, :get, "/auth/oidc/login", nil)

    assert login_conn.status == 404

    cb_conn =
      build_conn()
      |> Phoenix.ConnTest.dispatch(@endpoint, :get, "/auth/oidc/callback?code=x&state=y", nil)

    assert cb_conn.status == 404
  end
end
