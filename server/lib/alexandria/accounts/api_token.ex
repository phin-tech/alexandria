defmodule Alexandria.Accounts.ApiToken do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "api_tokens" do
    belongs_to :user, Alexandria.Accounts.User
    field :name, :string
    field :token_hash, :string, redact: true
    field :token_prefix, :string
    field :last_used_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec

    field :inserted_at, :utc_datetime_usec
  end

  def changeset(api_token, attrs) do
    api_token
    |> cast(attrs, [:user_id, :name, :token_hash, :token_prefix, :last_used_at, :revoked_at, :inserted_at])
    |> validate_required([:user_id, :name, :token_hash, :token_prefix, :inserted_at])
    |> validate_length(:name, min: 1, max: 80)
    |> unique_constraint(:token_hash)
  end
end
