defmodule Alexandria.OAuth.Code do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "oauth_codes" do
    field :code_hash, :string
    field :client_id, :string
    belongs_to :user, Alexandria.Accounts.User
    field :redirect_uri, :string
    field :code_challenge, :string
    field :code_challenge_method, :string
    field :scope, :string, default: "mcp"
    field :expires_at, :utc_datetime_usec
    field :used_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec
  end

  def changeset(code, attrs) do
    code
    |> cast(attrs, [
      :code_hash,
      :client_id,
      :user_id,
      :redirect_uri,
      :code_challenge,
      :code_challenge_method,
      :scope,
      :expires_at,
      :used_at,
      :inserted_at
    ])
    |> validate_required([
      :code_hash,
      :client_id,
      :user_id,
      :redirect_uri,
      :code_challenge,
      :code_challenge_method,
      :scope,
      :expires_at,
      :inserted_at
    ])
    |> validate_inclusion(:code_challenge_method, ["S256"])
    |> unique_constraint(:code_hash)
  end
end
