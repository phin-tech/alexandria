defmodule AlexandriaWeb.SessionController do
  use AlexandriaWeb, :controller

  alias Alexandria.{Accounts, Documents}

  def create(conn, %{"session" => %{"email" => email, "password" => password}}) do
    case Accounts.authenticate_user(email, password) do
      {:ok, user} ->
        Documents.redeem_invites_for_user(user)
        maybe_redeem_session_invite(conn, user)
        token = Accounts.create_session_token(user)
        return_to = get_session(conn, :oauth_return_to)
        dest = if is_binary(return_to) and String.starts_with?(return_to, "/oauth/authorize"), do: return_to, else: ~p"/"

        conn
        |> configure_session(renew: true)
        |> delete_session(:oauth_return_to)
        |> delete_session(:pending_invite_token)
        |> put_session(:session_token, token)
        |> put_flash(:info, "Welcome back, #{user.name || user.email}.")
        |> redirect(to: dest)

      {:error, :invalid_credentials} ->
        conn
        |> put_flash(:error, "Invalid email or password.")
        |> redirect(to: ~p"/login")
    end
  end

  def create(conn, _params) do
    conn
    |> put_flash(:error, "Please enter your email and password.")
    |> redirect(to: ~p"/login")
  end

  def register(conn, %{"user" => params}) do
    case Accounts.public_register_user(params) do
      {:ok, user} ->
        Documents.redeem_invites_for_user(user)
        maybe_redeem_session_invite(conn, user)
        token = Accounts.create_session_token(user)

        conn
        |> configure_session(renew: true)
        |> delete_session(:pending_invite_token)
        |> put_session(:session_token, token)
        |> put_flash(:info, "Account created. Welcome to Alexandria.")
        |> redirect(to: ~p"/")

      {:error, :signups_disabled} ->
        conn
        |> put_flash(:error, "Public sign-ups are disabled. Ask an administrator for an account.")
        |> redirect(to: ~p"/login")

      {:error, changeset} ->
        msg = format_changeset_errors(changeset)

        conn
        |> put_flash(:error, msg)
        |> redirect(to: ~p"/register")
    end
  end

  def delete(conn, _params) do
    conn
    |> configure_session(drop: true)
    |> put_flash(:info, "Signed out.")
    |> redirect(to: ~p"/")
  end

  defp maybe_redeem_session_invite(conn, user) do
    case get_session(conn, :pending_invite_token) do
      tok when is_binary(tok) and tok != "" -> Documents.redeem_invite_token(user, tok)
      _ -> :ok
    end
  end

  defp format_changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map(fn {field, errs} -> "#{field} #{Enum.join(errs, ", ")}" end)
    |> Enum.join("; ")
  end
end
