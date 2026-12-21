defmodule Alexandria.McpOAuthTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, OAuth}

  setup do
    {:ok, user} = Accounts.register_user(%{email: "oauth_user@example.com", password: "password123"})
    session_token = Accounts.create_session_token(user)

    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

    {:ok, user: user, session_token: session_token, verifier: verifier, challenge: challenge}
  end

  test "discovery metadata endpoints return RFC 9728 and RFC 8414 documents", %{conn: conn} do
    prm = conn |> get("/.well-known/oauth-protected-resource") |> json_response(200)
    assert prm["resource"] =~ "/mcp"
    assert is_list(prm["authorization_servers"])

    prm_mcp = conn |> get("/.well-known/oauth-protected-resource/mcp") |> json_response(200)
    assert prm_mcp["resource"] == prm["resource"]

    asm = conn |> get("/.well-known/oauth-authorization-server") |> json_response(200)
    assert asm["registration_endpoint"] =~ "/oauth/register"
    assert asm["authorization_endpoint"] =~ "/oauth/authorize"
    assert asm["token_endpoint"] =~ "/oauth/token"
    assert asm["code_challenge_methods_supported"] == ["S256"]
  end

  test "full DCR -> authorize -> PKCE S256 token exchange -> single-use enforcement", %{
    conn: conn,
    user: user,
    session_token: session_token,
    verifier: verifier,
    challenge: challenge
  } do
    # Reject dangerous or arbitrary non-TLS redirect URIs
    assert conn
           |> post("/oauth/register", %{
             "client_name" => "Evil Client",
             "redirect_uris" => ["javascript:alert(1)"]
           })
           |> json_response(400)

    assert conn
           |> post("/oauth/register", %{
             "client_name" => "Insecure HTTP",
             "redirect_uris" => ["http://evil.example/cb"]
           })
           |> json_response(400)

    # Register legitimate loopback MCP client
    reg =
      conn
      |> post("/oauth/register", %{
        "client_name" => "Claude Code",
        "redirect_uris" => ["http://127.0.0.1:54321/callback", "cursor://mcp/callback"]
      })
      |> json_response(201)

    client_id = reg["client_id"]
    redirect_uri = "http://127.0.0.1:54321/callback"
    assert String.starts_with?(client_id, "axc_")

    # Unauthenticated authorize redirects to /login and remembers return_to
    query =
      URI.encode_query(%{
        "client_id" => client_id,
        "redirect_uri" => redirect_uri,
        "response_type" => "code",
        "code_challenge" => challenge,
        "code_challenge_method" => "S256",
        "state" => "xyz123"
      })

    anon_conn = conn |> init_test_session(%{}) |> get("/oauth/authorize?#{query}")
    assert redirected_to(anon_conn) == "/login"
    assert get_session(anon_conn, :oauth_return_to) =~ "/oauth/authorize?"

    # Reject missing/non-S256 PKCE
    bad_pkce =
      conn
      |> init_test_session(%{"session_token" => session_token})
      |> get("/oauth/authorize?client_id=#{client_id}&redirect_uri=#{URI.encode_www_form(redirect_uri)}&response_type=code&code_challenge=plain&code_challenge_method=plain")

    assert bad_pkce.status == 400

    # Authenticated GET renders consent screen
    consent_conn =
      conn
      |> init_test_session(%{"session_token" => session_token})
      |> get("/oauth/authorize?#{query}")

    assert html_response(consent_conn, 200) =~ "Authorize Claude Code"
    assert html_response(consent_conn, 200) =~ user.email

    # Deny returns access_denied
    deny_conn =
      conn
      |> init_test_session(%{"session_token" => session_token})
      |> post("/oauth/authorize", %{
        "client_id" => client_id,
        "redirect_uri" => redirect_uri,
        "response_type" => "code",
        "code_challenge" => challenge,
        "code_challenge_method" => "S256",
        "state" => "xyz123",
        "decision" => "deny"
      })

    deny_loc = redirected_to(deny_conn)
    assert deny_loc =~ "error=access_denied"
    assert deny_loc =~ "state=xyz123"

    # Allow issues single-use authorization code
    allow_conn =
      conn
      |> init_test_session(%{"session_token" => session_token})
      |> post("/oauth/authorize", %{
        "client_id" => client_id,
        "redirect_uri" => redirect_uri,
        "response_type" => "code",
        "code_challenge" => challenge,
        "code_challenge_method" => "S256",
        "state" => "xyz123",
        "decision" => "allow"
      })

    allow_loc = redirected_to(allow_conn)
    code_params = URI.parse(allow_loc).query |> URI.decode_query()
    code = code_params["code"]
    assert code_params["state"] == "xyz123"
    assert String.starts_with?(code, "axcode_")

    # Wrong PKCE verifier fails without consuming code
    assert conn
           |> post("/oauth/token", %{
             "grant_type" => "authorization_code",
             "code" => code,
             "client_id" => client_id,
             "redirect_uri" => redirect_uri,
             "code_verifier" => String.duplicate("a", 48)
           })
           |> json_response(400)

    # Correct PKCE S256 verifier issues revocable alex_ bearer token
    tok_resp =
      conn
      |> post("/oauth/token", %{
        "grant_type" => "authorization_code",
        "code" => code,
        "client_id" => client_id,
        "redirect_uri" => redirect_uri,
        "code_verifier" => verifier
      })
      |> json_response(200)

    assert tok_resp["token_type"] == "Bearer"
    assert String.starts_with?(tok_resp["access_token"], "alex_")
    assert {:ok, authed_user, api_token} = Accounts.verify_api_token(tok_resp["access_token"])
    assert authed_user.id == user.id
    assert api_token.name == "MCP: Claude Code"

    # Replaying the same authorization code is rejected
    assert conn
           |> post("/oauth/token", %{
             "grant_type" => "authorization_code",
             "code" => code,
             "client_id" => client_id,
             "redirect_uri" => redirect_uri,
             "code_verifier" => verifier
           })
           |> json_response(400)

    # Verify helper rejects plain invalid verifier
    refute OAuth.verify_pkce_s256("short", challenge)
  end
end
