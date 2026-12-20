defmodule Alexandria.AccountsTest do
  use Alexandria.DataCase, async: true

  @moduletag :db

  alias Alexandria.Accounts

  test "register, authenticate, and manage bearer tokens" do
    assert {:ok, user} =
             Accounts.register_user(%{
               email: "Alice@Example.com",
               name: "Alice",
               password: "correcthorsebatterystaple"
             })

    assert user.email == "alice@example.com"
    assert {:ok, authed} = Accounts.authenticate_user("alice@example.com", "correcthorsebatterystaple")
    assert authed.id == user.id
    assert {:error, :invalid_credentials} = Accounts.authenticate_user("alice@example.com", "wrong")
    assert {:error, :invalid_credentials} = Accounts.authenticate_user("nobody@example.com", "wrong")

    assert {:ok, api_token, plaintext} = Accounts.create_api_token(user, "laptop")
    assert String.starts_with?(plaintext, "alex_")
    assert api_token.token_hash != plaintext
    assert api_token.token_hash == Accounts.hash_token(plaintext)

    assert {:ok, verified_user, _} = Accounts.verify_api_token(plaintext)
    assert verified_user.id == user.id

    assert [listed] = Accounts.list_api_tokens(user)
    assert listed.id == api_token.id

    assert {:ok, revoked} = Accounts.revoke_api_token(user, api_token.id)
    assert revoked.revoked_at != nil
    assert {:error, :invalid_token} = Accounts.verify_api_token(plaintext)
  end
end
