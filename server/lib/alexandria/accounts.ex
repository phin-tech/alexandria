defmodule Alexandria.Accounts do
  @moduledoc """
  Local user accounts, password authentication (`Pbkdf2`), SHA-256 hashed bearer
  API tokens, and signed browser session tokens.
  """

  import Ecto.Query

  alias Alexandria.Accounts.{AllowedEmail, ApiToken, User, UserIdentity}
  alias Alexandria.Repo

  @session_salt "alexandria_session_v1"
  @session_max_age 60 * 60 * 24 * 14

  # ---------------------------------------------------------------------------
  # Users
  # ---------------------------------------------------------------------------

  def signups_enabled? do
    Application.get_env(:alexandria, :allow_signups, true) == true
  end

  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Registers a user through a public self-signup endpoint.
  Returns `{:error, :signups_disabled}` when `ALLOW_SIGNUPS=false`.
  """
  def public_register_user(attrs) do
    if signups_enabled?() do
      register_user(attrs)
    else
      {:error, :signups_disabled}
    end
  end

  def list_users do
    rows =
      from(u in User,
        left_join: d in assoc(u, :documents),
        group_by: u.id,
        order_by: [asc: u.inserted_at],
        select: %{user: u, doc_count: count(d.id)}
      )
      |> Repo.all()

    users = rows |> Enum.map(& &1.user) |> Repo.preload(:identities)
    Enum.zip_with(rows, users, fn row, user -> %{row | user: user} end)
  end

  def create_user_by_admin(attrs) do
    %User{}
    |> User.admin_create_changeset(attrs)
    |> Repo.insert()
  end

  def set_admin(%User{} = user, is_admin) when is_boolean(is_admin) do
    user
    |> Ecto.Changeset.change(is_admin: is_admin)
    |> Repo.update()
  end

  @doc """
  Sets a new password and signs the user out everywhere: browser sessions stop
  verifying (see `create_session_token/1`), API tokens are revoked, and open
  collaboration sockets are closed.
  """
  def reset_user_password(%User{} = user, password) do
    result =
      Repo.transaction(fn ->
        case user |> User.password_changeset(%{password: password}) |> Repo.update() do
          {:ok, updated} ->
            revoke_all_api_tokens(user)
            updated

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    with {:ok, _} <- result, do: disconnect_sockets(user)
    result
  end

  @doc """
  Deletes a user. Fails with a changeset error while they still own documents,
  because deleting an account must not silently delete published work.
  """
  def delete_user(%User{} = user) do
    result =
      user
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.foreign_key_constraint(:documents,
        name: "documents_owner_id_fkey",
        message: "still owned by this user; delete them first"
      )
      |> Repo.delete()

    with {:ok, _} <- result, do: disconnect_sockets(user)
    result
  end

  defp disconnect_sockets(%User{id: user_id}) do
    AlexandriaWeb.Endpoint.broadcast("collab_socket:#{user_id}", "disconnect", %{})
  end

  @doc """
  Idempotently ensures a bootstrap admin exists when `BOOTSTRAP_ADMIN_EMAIL`
  (and optionally `BOOTSTRAP_ADMIN_PASSWORD`) are set. Never downgrades existing admins
  and never overwrites an existing user's password.
  """
  def ensure_bootstrap_admin(email, password \\ nil)

  def ensure_bootstrap_admin(email, password) when is_binary(email) and email != "" do
    normalized = email |> String.trim() |> String.downcase()

    case get_user_by_email(normalized) do
      %User{is_admin: true} = user ->
        {:ok, user}

      %User{} = user ->
        set_admin(user, true)

      nil when is_binary(password) and byte_size(password) >= 8 ->
        create_user_by_admin(%{
          email: normalized,
          name: "Admin",
          password: password,
          is_admin: true
        })

      nil ->
        {:error, :missing_password}
    end
  end

  def ensure_bootstrap_admin(_, _), do: :noop

  @doc """
  Whether this account is known to belong to whoever owns its email address.

  With open sign-ups anyone can register somebody else's address, so only
  accounts verified by single sign-on or created by an admin count. With
  sign-ups off, every account was created by an admin.
  """
  def email_trusted?(%User{email_verified: true}), do: true
  def email_trusted?(%User{}), do: not signups_enabled?()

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

  While public sign-ups are off, the email must be on the allowlist (see
  `allow_email/1`) or belong to an admin, on every sign-in.

  Only links an incoming OIDC identity to an existing local email account when
  `email_verified == true` to prevent account takeover via unverified IdP emails.
  If nobody had confirmed that the local account belongs to that address, its
  password, API tokens, sessions and AI settings are cleared while linking.
  """
  def find_or_create_oidc_user(%{
        provider: provider,
        subject: subject,
        email: email,
        email_verified: email_verified
      } = claims)
      when is_binary(provider) and is_binary(subject) and is_binary(email) do
    case get_user_by_identity(provider, subject) do
      %User{} = existing ->
        with :ok <- check_sso_allowed(existing, existing.email), do: {:ok, existing}

      nil ->
        email = User.normalize_email(email)
        user = get_user_by_email(email)
        verified = email_verified == true

        with :ok <- check_email_verified(user, verified),
             :ok <- check_sso_allowed(user, email) do
          attrs = %{email: email, name: Map.get(claims, :name), email_verified: verified}
          link_oidc_identity(user, attrs, provider, subject)
        end
    end
  end

  def find_or_create_oidc_user(_), do: {:error, :invalid_oidc_claims}

  defp get_user_by_identity(provider, subject) do
    from(u in User,
      join: i in assoc(u, :identities),
      where: i.provider == ^provider and i.subject == ^subject
    )
    |> Repo.one()
  end

  defp check_email_verified(_user, true), do: :ok

  defp check_email_verified(user, false) do
    if is_nil(user) and signups_enabled?(), do: :ok, else: {:error, :email_not_verified}
  end

  defp check_sso_allowed(%User{is_admin: true}, _email), do: :ok

  defp check_sso_allowed(_user, email) do
    if signups_enabled?() or Repo.exists?(from a in AllowedEmail, where: a.email == ^email) do
      :ok
    else
      {:error, :email_not_allowed}
    end
  end

  defp link_oidc_identity(user, attrs, provider, subject) do
    take_over? = user != nil and not email_trusted?(user)

    changeset =
      case user do
        nil -> User.oidc_changeset(%User{}, attrs)
        user -> User.oidc_changeset(user, %{attrs | name: user.name || attrs.name})
      end

    changeset = if take_over?, do: User.clear_credentials(changeset), else: changeset

    result =
      Repo.transaction(fn ->
        with {:ok, saved} <- Repo.insert_or_update(changeset),
             {:ok, _} <- put_identity(saved, provider, subject) do
          if take_over?, do: revoke_all_api_tokens(saved)
          saved
        else
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, saved} <- result, true <- take_over?, do: disconnect_sockets(saved)
    result
  end

  defp put_identity(user, provider, subject) do
    %UserIdentity{}
    |> UserIdentity.changeset(%{user_id: user.id, provider: provider, subject: subject})
    |> Repo.insert(
      on_conflict: {:replace, [:subject, :updated_at]},
      conflict_target: [:user_id, :provider]
    )
  end

  # ---------------------------------------------------------------------------
  # Single sign-on allowlist
  # ---------------------------------------------------------------------------

  def list_allowed_emails do
    Repo.all(from a in AllowedEmail, order_by: a.email, select: a.email)
  end

  @doc "Lets an email address use single sign-on while public sign-ups are off."
  def allow_email(email) do
    %AllowedEmail{}
    |> AllowedEmail.changeset(%{email: email})
    |> Repo.insert(on_conflict: :nothing, conflict_target: :email)
  end

  @doc """
  Stops future single sign-on for an address. Existing sessions, passwords and
  API tokens are left alone.
  """
  def disallow_email(email) when is_binary(email) do
    Repo.delete_all(from a in AllowedEmail, where: a.email == ^email)
    :ok
  end

  defp revoke_all_api_tokens(%User{id: user_id}) do
    from(t in ApiToken, where: t.user_id == ^user_id and is_nil(t.revoked_at))
    |> Repo.update_all(set: [revoked_at: DateTime.utc_now()])
  end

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

  @doc """
  Signs a session token bound to the user's current password hash, so changing
  the password invalidates every session issued before it.
  """
  def create_session_token(%User{} = user) do
    Phoenix.Token.sign(AlexandriaWeb.Endpoint, @session_salt, {user.id, password_fingerprint(user)})
  end

  defp password_fingerprint(%User{password_hash: hash}), do: hash_token(hash || "")

  def verify_session_token(token) when is_binary(token) do
    case Phoenix.Token.verify(AlexandriaWeb.Endpoint, @session_salt, token,
           max_age: @session_max_age
         ) do
      {:ok, {user_id, fingerprint}} ->
        with %User{} = user <- get_user(user_id),
             true <- Plug.Crypto.secure_compare(fingerprint, password_fingerprint(user)) do
          {:ok, user}
        else
          nil -> {:error, :not_found}
          false -> {:error, :invalid}
        end

      {:ok, _legacy_format} ->
        {:error, :invalid}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def verify_session_token(_), do: {:error, :invalid}
end
