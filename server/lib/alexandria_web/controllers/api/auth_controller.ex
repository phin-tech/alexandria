defmodule AlexandriaWeb.API.AuthController do
  use AlexandriaWeb, :controller

  alias Alexandria.Accounts
  alias AlexandriaWeb.API.Presenters

  plug AlexandriaWeb.Plugs.RateLimit, :register when action == :register
  plug AlexandriaWeb.Plugs.RateLimit, :sign_in when action == :create_token

  def register(conn, params) do
    with {:ok, user} <- Accounts.public_register_user(params),
         {:ok, api_token, plaintext} <- Accounts.create_api_token(user, params["name"] || "default") do
      conn
      |> put_status(:created)
      |> json(%{
        user: Presenters.user(user),
        token: plaintext,
        token_meta: Presenters.api_token(api_token)
      })
    else
      {:error, :signups_disabled} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "signups_disabled", message: "Public sign-ups are disabled"})

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(changeset)})
    end
  end

  def create_token(conn, %{"email" => email, "password" => password} = params) do
    case Accounts.authenticate_user(email, password) do
      {:ok, user} ->
        case Accounts.create_api_token(user, params["name"] || "cli") do
          {:ok, api_token, plaintext} ->
            conn
            |> put_status(:created)
            |> json(%{
              token: plaintext,
              token_meta: Presenters.api_token(api_token),
              user: Presenters.user(user)
            })

          {:error, changeset} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(changeset)})
        end

      {:error, :invalid_credentials} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "invalid_credentials", message: "Invalid email or password"})
    end
  end

  def create_token(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "bad_request", message: "email and password are required"})
  end

  def list_tokens(conn, _params) do
    user = conn.assigns.current_user
    tokens = Accounts.list_api_tokens(user)
    json(conn, %{tokens: Enum.map(tokens, &Presenters.api_token/1)})
  end

  def revoke_token(conn, %{"id" => token_id}) do
    user = conn.assigns.current_user

    case Accounts.revoke_api_token(user, token_id) do
      {:ok, _token} ->
        send_resp(conn, :no_content, "")

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "not_found", message: "API token not found"})
    end
  end
end
