defmodule AlexandriaWeb.OIDCControllerTest do
  use AlexandriaWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  @moduletag :db

  alias Alexandria.{Accounts, Repo}
  alias Alexandria.Test.FakeIdP

  @google "https://accounts.google.example"
  @authelia "https://auth.example.com"
  @generic "We couldn't sign you in. Please try again."

  setup do
    old = for k <- [:allow_signups, :oidc, :oidc_providers], do: {k, Application.get_env(:alexandria, k)}

    on_exit(fn ->
      Enum.each(old, fn {k, v} ->
        if v == nil, do: Application.delete_env(:alexandria, k), else: Application.put_env(:alexandria, k, v)
      end)
    end)

    Application.put_env(:alexandria, :allow_signups, false)
    Application.put_env(:alexandria, :oidc, FakeIdP.provider("ignored", @authelia, "Authelia"))
    Application.put_env(:alexandria, :oidc_providers, [FakeIdP.provider("google", @google, "Google")])
    :ok
  end

  defp start(path, session \\ %{}) do
    conn = build_conn() |> init_test_session(session) |> get(path)
    query = conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    {conn, query}
  end

  defp finish(conn, query, path, issuer, claims) do
    FakeIdP.put_claims(
      Map.merge(
        %{"iss" => issuer, "aud" => query["client_id"], "nonce" => query["nonce"], "email_verified" => true},
        claims
      )
    )

    conn |> recycle() |> get(path, %{"code" => "code", "state" => query["state"]})
  end

  defp google(claims, session \\ %{}) do
    {conn, query} = start("/auth/oidc/google/login", session)
    finish(conn, query, "/auth/oidc/google/callback", @google, claims)
  end

  defp authelia(claims) do
    {conn, query} = start("/auth/oidc/login")
    finish(conn, query, "/auth/oidc/callback", @authelia, claims)
  end

  defp flash(conn, kind), do: Phoenix.Flash.get(conn.assigns.flash, kind)

  defp assert_refused(fun) do
    log =
      capture_log(fn ->
        conn = fun.()
        assert redirected_to(conn) == "/login"
        assert flash(conn, :error) == @generic
        refute get_session(conn, :session_token)
      end)

    assert log =~ "OIDC sign-in failed"
    log
  end

  test "the config endpoint and login page list every provider", %{conn: conn} do
    body = conn |> get("/api/v1/auth/oidc/config") |> json_response(200)
    assert %{"enabled" => true, "provider_name" => "Authelia", "login_url" => "/auth/oidc/login"} = body

    assert body["providers"] == [
             %{"id" => "default", "name" => "Authelia", "login_url" => "/auth/oidc/login"},
             %{"id" => "google", "name" => "Google", "login_url" => "/auth/oidc/google/login"}
           ]

    html = conn |> get("/login") |> html_response(200)
    assert html =~ "Sign in with Authelia"
    assert html =~ "Sign in with Google"
    assert html =~ ~s(href="/auth/oidc/google/login")
  end

  test "an unknown provider is not found", %{conn: conn} do
    assert conn |> get("/auth/oidc/okta/login") |> json_response(404)
  end

  test "an allowed address gets an account on first sign-in, any case" do
    {:ok, _} = Accounts.allow_email(" New@Example.com ")
    conn = google(%{"sub" => "g1", "email" => "New@example.com", "name" => "New"})

    assert redirected_to(conn) == "/"
    assert flash(conn, :info) == "Signed in with Google."
    user = Accounts.get_user_by_email("new@example.com")
    assert {:ok, %{id: id}} = Accounts.verify_session_token(get_session(conn, :session_token))
    assert id == user.id
    assert user.name == "New" and user.email_verified and not user.is_admin
  end

  test "every refusal looks the same, and the log says why" do
    {:ok, _} = Accounts.allow_email("allowed@example.com")
    {:ok, _} = Accounts.create_user_by_admin(%{email: "staff@example.com", password: "password123"})

    assert assert_refused(fn -> google(%{"sub" => "g2", "email" => "stranger@example.com"}) end) =~ "email_not_allowed"
    assert assert_refused(fn -> google(%{"sub" => "g3", "email" => "staff@example.com"}) end) =~ "email_not_allowed"

    assert assert_refused(fn ->
             google(%{"sub" => "g4", "email" => "allowed@example.com", "email_verified" => false})
           end) =~ "email_not_verified"

    assert_refused(fn -> google(%{"sub" => "g5"}) end)
    assert_refused(fn -> google(%{"sub" => "g6", "email" => "allowed@example.com", "nonce" => "wrong"}) end)
    assert_refused(fn -> get(build_conn(), "/auth/oidc/google/callback", %{"code" => "x", "state" => "y"}) end)

    assert Accounts.get_user_by_email("stranger@example.com") == nil
    assert Accounts.get_user_by_email("allowed@example.com") == nil
  end

  test "a sign-in started with one provider cannot finish at another" do
    {:ok, _} = Accounts.allow_email("a@example.com")

    log =
      assert_refused(fn ->
        {conn, query} = start("/auth/oidc/google/login")
        finish(conn, query, "/auth/oidc/callback", @authelia, %{"sub" => "x", "email" => "a@example.com"})
      end)

    assert log =~ "missing_session_params"
  end

  test "one account keeps both providers linked" do
    {:ok, _} = Accounts.allow_email("both@example.com")

    for sign_in <- [&google/1, &authelia/1, &google/1] do
      assert redirected_to(sign_in.(%{"sub" => "same-sub", "email" => "both@example.com"})) == "/"
    end

    user = Accounts.get_user_by_email("both@example.com") |> Repo.preload(:identities)
    assert user.identities |> Enum.map(& &1.provider) |> Enum.sort() == Enum.sort([@google, @authelia])
  end

  test "removing an address blocks an account that already signed in" do
    {:ok, _} = Accounts.allow_email("gone@example.com")
    claims = %{"sub" => "g7", "email" => "gone@example.com"}
    assert redirected_to(google(claims)) == "/"

    :ok = Accounts.disallow_email("gone@example.com")
    assert_refused(fn -> google(claims) end)
    # The account's own address counts, not whatever the provider sends now.
    {:ok, _} = Accounts.allow_email("other@example.com")
    assert_refused(fn -> google(%{claims | "email" => "other@example.com"}) end)
  end

  test "admins don't need to be on the allowlist, and keep their password" do
    {:ok, admin} = Accounts.ensure_bootstrap_admin("admin@example.com", "password123")
    assert redirected_to(google(%{"sub" => "g8", "email" => "admin@example.com"})) == "/"
    assert {:ok, %{id: id}} = Accounts.authenticate_user("admin@example.com", "password123")
    assert id == admin.id
  end

  test "the allowlist is not used while sign-ups are open" do
    Application.put_env(:alexandria, :allow_signups, true)
    assert redirected_to(google(%{"sub" => "g9", "email" => "anyone@example.com"})) == "/"
  end

  test "returns to a pending MCP client authorization" do
    {:ok, _} = Accounts.allow_email("mcp@example.com")
    return_to = "/oauth/authorize?client_id=abc"
    conn = google(%{"sub" => "g10", "email" => "mcp@example.com"}, %{oauth_return_to: return_to})
    assert redirected_to(conn) == return_to
  end

  test "admin page shows the allowlist and each account's sign-in methods" do
    {:ok, admin} = Accounts.ensure_bootstrap_admin("admin@example.com", "password123")
    {:ok, _} = Accounts.allow_email("listed@example.com")
    google(%{"sub" => "g11", "email" => "listed@example.com"})

    html =
      build_conn()
      |> init_test_session(%{session_token: Accounts.create_session_token(admin)})
      |> get("/admin/users")
      |> html_response(200)

    assert html =~ "Single sign-on allowlist (1)"
    assert html =~ "listed@example.com · Google ·"
    assert html =~ "admin@example.com · Password ·"
  end

  test "rejects addresses that aren't emails" do
    assert {:error, %Ecto.Changeset{}} = Accounts.allow_email("nope")
    assert {:ok, _} = Accounts.allow_email("twice@example.com")
    assert {:ok, _} = Accounts.allow_email("twice@example.com")
    assert Accounts.list_allowed_emails() == ["twice@example.com"]
  end
end
