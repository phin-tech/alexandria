defmodule Alexandria.AdminAndSignupsTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.Accounts

  setup do
    old = Application.get_env(:alexandria, :allow_signups)
    on_exit(fn ->
      if is_nil(old) do
        Application.delete_env(:alexandria, :allow_signups)
      else
        Application.put_env(:alexandria, :allow_signups, old)
      end
    end)

    :ok
  end

  test "blocks public signups on API, browser POST, and /register when disabled", %{conn: conn} do
    Application.put_env(:alexandria, :allow_signups, false)
    refute Accounts.signups_enabled?()

    # API signup returns 403
    api_resp =
      conn
      |> post("/api/v1/auth/register", %{
        "email" => "blocked@example.com",
        "password" => "password123"
      })
      |> json_response(403)

    assert api_resp["error"] == "signups_disabled"
    assert is_nil(Accounts.get_user_by_email("blocked@example.com"))

    # Browser POST /register blocked
    reg_conn =
      conn
      |> init_test_session(%{})
      |> post("/register", %{"user" => %{"email" => "blocked2@example.com", "password" => "password123"}})

    assert reg_conn.status == 302
    assert is_nil(Accounts.get_user_by_email("blocked2@example.com"))

    # OIDC auto-provisioning blocked for unknown email
    assert {:error, :email_not_allowed} =
             Accounts.find_or_create_oidc_user(%{
               provider: "test-oidc",
               subject: "sub-new-user",
               email: "new-oidc@example.com",
               email_verified: true
             })

    # Admin can still create users manually and bootstrap admin is idempotent
    assert {:ok, admin} =
             Accounts.ensure_bootstrap_admin("admin@phin.tech", "strongpass123")

    assert admin.is_admin == true

    assert {:ok, member} =
             Accounts.create_user_by_admin(%{
               "email" => "manual@phin.tech",
               "name" => "Manual User",
               "password" => "password123",
               "is_admin" => false
             })

    refute member.is_admin
    assert {:ok, _} = Accounts.reset_user_password(member, "newpassword123")
    assert {:ok, _} = Accounts.authenticate_user("manual@phin.tech", "newpassword123")
    assert {:ok, promoted} = Accounts.set_admin(member, true)
    assert promoted.is_admin
    assert {:ok, _} = Accounts.delete_user(promoted)
  end

  test "guards /admin/users against anonymous and non-admin users", %{conn: conn} do
    # Anonymous redirects to /login
    anon_conn = get(conn, "/admin/users")
    assert redirected_to(anon_conn) == "/login"

    # Non-admin redirects to /
    {:ok, user} = Accounts.register_user(%{email: "regular@example.com", password: "password123"})
    token = Accounts.create_session_token(user)

    user_conn =
      conn
      |> init_test_session(%{"session_token" => token})
      |> get("/admin/users")

    assert redirected_to(user_conn) == "/"

    # Admin can load /admin/users
    {:ok, admin} = Accounts.set_admin(user, true)
    admin_token = Accounts.create_session_token(admin)

    admin_conn =
      conn
      |> init_test_session(%{"session_token" => admin_token})
      |> get("/admin/users")

    assert html_response(admin_conn, 200) =~ "Users &amp; Access"
  end
end
