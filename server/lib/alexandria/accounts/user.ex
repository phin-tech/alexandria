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
  end

  def password_changeset(user, attrs) do
    user
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_length(:password, min: 8, max: 128)
    |> put_password_hash()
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
