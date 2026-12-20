defmodule Alexandria.Accounts do
  @moduledoc """
  Local user accounts, password authentication (`Pbkdf2`), SHA-256 hashed bearer
  API tokens, and signed browser session tokens.
  """

  import Ecto.Query

  alias Alexandria.Accounts.{ApiToken, User}
  alias Alexandria.Repo

  @session_salt "alexandria_session_v1"
  @session_max_age 60 * 60 * 24 * 14

  # ---------------------------------------------------------------------------
  # Users
  # ---------------------------------------------------------------------------

  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  def get_user(nil), do: nil

  def get_user(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(User, uuid)
      :error -> nil
    end
  end

  def get_user_by_email(email) when is_binary(email) do
    normalized = email |> String.trim() |> String.downcase()
    Repo.get_by(User, email: normalized)
  end

  def get_user_by_email(_), do: nil

  def authenticate_user(email, password) when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)

    cond do
      user && is_binary(user.password_hash) && Pbkdf2.verify_pass(password, user.password_hash) ->
        {:ok, user}

      user ->
        {:error, :invalid_credentials}

      true ->
        Pbkdf2.no_user_verify()
        {:error, :invalid_credentials}
    end
  end

  def authenticate_user(_, _), do: {:error, :invalid_credentials}

  @doc """
  Finds or creates a user from verified OIDC claims.

  Only links an incoming OIDC identity to an existing local email account when
  `email_verified == true` to prevent account takeover via unverified IdP emails.
  """
  def find_or_create_oidc_user(%{
        provider: provider,
        subject: subject,
        email: email,
        email_verified: email_verified
      } = claims)
      when is_binary(provider) and is_binary(subject) and is_binary(email) do
    normalized_email = email |> String.trim() |> String.downcase()
    name = Map.get(claims, :name)

    case Repo.get_by(User, oidc_provider: provider, oidc_subject: subject) do
      %User{} = existing ->
        {:ok, existing}

      nil ->
        case get_user_by_email(normalized_email) do
          %User{} = local_user ->
            if email_verified == true do
              local_user
              |> User.oidc_changeset(%{
                email: local_user.email,
                name: local_user.name || name,
                oidc_provider: provider,
                oidc_subject: subject,
                email_verified: true
              })
              |> Repo.update()
            else
              {:error, :email_not_verified}
            end

          nil ->
            %User{}
            |> User.oidc_changeset(%{
              email: normalized_email,
              name: name,
              oidc_provider: provider,
              oidc_subject: subject,
              email_verified: email_verified == true
            })
            |> Repo.insert()
        end
    end
  end

  def find_or_create_oidc_user(_), do: {:error, :invalid_oidc_claims}

  # ---------------------------------------------------------------------------
  # API Tokens (bearer auth; only SHA-256 digest stored in DB)
  # ---------------------------------------------------------------------------

  def create_api_token(%User{} = user, name \\ "cli") do
    token_name =
      case name do
        n when is_binary(n) ->
          case String.trim(n) do
            "" -> "cli"
            trimmed -> String.slice(trimmed, 0, 80)
          end

        _ ->
          "cli"
      end

    plaintext = "alex_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    token_hash = hash_token(plaintext)
    token_prefix = String.slice(plaintext, 0, 12)
    now = DateTime.utc_now()

    changeset =
      ApiToken.changeset(%ApiToken{}, %{
        user_id: user.id,
        name: token_name,
        token_hash: token_hash,
        token_prefix: token_prefix,
        inserted_at: now
      })

    case Repo.insert(changeset) do
      {:ok, api_token} -> {:ok, api_token, plaintext}
      {:error, changeset} -> {:error, changeset}
    end
  end

  def verify_api_token(plaintext) when is_binary(plaintext) do
    trimmed = String.trim(plaintext)

    if trimmed == "" or not String.starts_with?(trimmed, "alex_") do
      {:error, :invalid_token}
    else
      digest = hash_token(trimmed)

      query =
        from t in ApiToken,
          where: t.token_hash == ^digest and is_nil(t.revoked_at),
          preload: [:user]

      case Repo.one(query) do
        %ApiToken{user: %User{} = user} = token ->
          now = DateTime.utc_now()

          _ =
            from(t in ApiToken, where: t.id == ^token.id)
            |> Repo.update_all(set: [last_used_at: now])

          {:ok, user, %{token | last_used_at: now}}

        _ ->
          {:error, :invalid_token}
      end
    end
  end

  def verify_api_token(_), do: {:error, :invalid_token}

  def list_api_tokens(%User{} = user) do
    from(t in ApiToken,
      where: t.user_id == ^user.id,
      order_by: [desc: t.inserted_at]
    )
    |> Repo.all()
  end

  def revoke_api_token(%User{} = user, token_id) when is_binary(token_id) do
    case Ecto.UUID.cast(token_id) do
      :error ->
        {:error, :not_found}

      {:ok, uuid} ->
        case Repo.get_by(ApiToken, id: uuid, user_id: user.id) do
          nil ->
            {:error, :not_found}

          %ApiToken{revoked_at: nil} = token ->
            token
            |> Ecto.Changeset.change(revoked_at: DateTime.utc_now())
            |> Repo.update()

          %ApiToken{} = token ->
            {:ok, token}
        end
    end
  end

  def hash_token(plaintext) when is_binary(plaintext) do
    :crypto.hash(:sha256, plaintext) |> Base.encode16(case: :lower)
  end

  # ---------------------------------------------------------------------------
  # Browser session tokens (signed via Phoenix.Token)
  # ---------------------------------------------------------------------------

  def create_session_token(%User{id: user_id}) do
    Phoenix.Token.sign(AlexandriaWeb.Endpoint, @session_salt, user_id)
  end

  def verify_session_token(token) when is_binary(token) do
    case Phoenix.Token.verify(AlexandriaWeb.Endpoint, @session_salt, token,
           max_age: @session_max_age
         ) do
      {:ok, user_id} ->
        case get_user(user_id) do
          %User{} = user -> {:ok, user}
          nil -> {:error, :not_found}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  def verify_session_token(_), do: {:error, :invalid}
end
