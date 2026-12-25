defmodule Alexandria.Accounts.UserIdentity do
  @moduledoc """
  A single sign-on login linked to a user. `provider` is the OIDC issuer and
  `subject` its `sub` claim. A user has at most one identity per provider.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "user_identities" do
    belongs_to :user, Alexandria.Accounts.User
    field :provider, :string
    field :subject, :string

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(identity, attrs) do
    identity
    |> cast(attrs, [:user_id, :provider, :subject])
    |> validate_required([:user_id, :provider, :subject])
    |> unique_constraint([:provider, :subject])
  end
end
