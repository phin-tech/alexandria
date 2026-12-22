defmodule Alexandria.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "users" do
    field :email, :string
    field :name, :string
    field :password, :string, virtual: true, redact: true
    field :password_hash, :string, redact: true
    field :oidc_provider, :string
    field :oidc_subject, :string
    field :email_verified, :boolean, default: false
    field :is_admin, :boolean, default: false
    field :ai_provider, :string
    field :ai_base_url, :string
    field :ai_model, :string
    field :ai_api_key_encrypted, :string, redact: true
    field :ai_api_key_last4, :string

    has_many :api_tokens, Alexandria.Accounts.ApiToken
    has_many :documents, Alexandria.Documents.Document, foreign_key: :owner_id

    timestamps(type: :utc_datetime_usec)
  end

  def registration_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :name, :password])
    |> validate_required([:email, :password])
    |> update_change(:email, &normalize_email/1)
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+\.[^\s]+$/, message: "must be a valid email address")
    |> validate_length(:password, min: 8, max: 128)
    |> validate_length(:name, max: 120)
    |> unique_constraint(:email)
    |> put_password_hash()
  end

  def admin_create_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :name, :password, :is_admin])
    |> validate_required([:email, :password])
    |> update_change(:email, &normalize_email/1)
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+\.[^\s]+$/, message: "must be a valid email address")
    |> validate_length(:password, min: 8, max: 128)
    |> validate_length(:name, max: 120)
    |> unique_constraint(:email)
    |> put_password_hash()
    # An admin choosing the address vouches for it.
    |> put_change(:email_verified, true)
  end

  @doc "Removes everything a previous holder of the account could still use."
  def clear_credentials(changeset) do
    change(changeset, %{
      password_hash: nil,
      ai_provider: nil,
      ai_base_url: nil,
      ai_model: nil,
      ai_api_key_encrypted: nil,
      ai_api_key_last4: nil
    })
  end

  def password_changeset(user, attrs) do
    user
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_length(:password, min: 8, max: 128)
    |> put_password_hash()
  end

  def ai_settings_changeset(user, attrs) do
    user
    |> cast(attrs, [:ai_provider, :ai_base_url, :ai_model, :ai_api_key_encrypted, :ai_api_key_last4])
    |> update_change(:ai_provider, &trim_or_nil/1)
    |> update_change(:ai_base_url, &trim_or_nil/1)
    |> update_change(:ai_model, &trim_or_nil/1)
    |> validate_ai_provider()
    |> validate_ai_base_url()
    |> validate_length(:ai_model, max: 160)
  end

  defp validate_ai_provider(changeset) do
    case get_change(changeset, :ai_provider) do
      nil ->
        changeset

      prov ->
        if Alexandria.AI.valid_provider?(prov) do
          changeset
        else
          add_error(changeset, :ai_provider, "is not a supported provider")
        end
    end
  end

  defp trim_or_nil(nil), do: nil

  defp trim_or_nil(str) when is_binary(str) do
    case String.trim(str) do
      "" -> nil
      t -> t
    end
  end

  defp validate_ai_base_url(changeset) do
    case get_change(changeset, :ai_base_url) do
      nil ->
        changeset

      url ->
        if Alexandria.AI.valid_base_url?(url) do
          changeset
        else
          add_error(changeset, :ai_base_url, "must be an https:// URL (or http://localhost / http://127.0.0.1)")
        end
    end
  end

  def oidc_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :name, :oidc_provider, :oidc_subject, :email_verified])
    |> validate_required([:email, :oidc_provider, :oidc_subject])
    |> update_change(:email, &normalize_email/1)
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+\.[^\s]+$/, message: "must be a valid email address")
    |> validate_length(:name, max: 120)
    |> unique_constraint(:email)
    |> unique_constraint([:oidc_provider, :oidc_subject])
  end

  defp normalize_email(email) when is_binary(email) do
    email |> String.trim() |> String.downcase()
  end

  defp put_password_hash(%Ecto.Changeset{valid?: true, changes: %{password: password}} = changeset) do
    put_change(changeset, :password_hash, Pbkdf2.hash_pwd_salt(password))
  end

  defp put_password_hash(changeset), do: changeset
end
