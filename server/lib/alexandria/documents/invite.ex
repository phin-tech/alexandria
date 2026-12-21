defmodule Alexandria.Documents.Invite do
  @moduledoc """
  Pending collaborator invitation for an email address (supports inviting
  teammates before they create an Alexandria account).
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @valid_roles ~w(viewer commenter editor author)

  schema "document_invites" do
    belongs_to :document, Alexandria.Documents.Document
    belongs_to :invited_by, Alexandria.Accounts.User
    belongs_to :accepted_by, Alexandria.Accounts.User
    field :email, :string
    field :role, :string
    field :token_hash, :string
    field :accepted_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec

    field :inserted_at, :utc_datetime_usec
  end

  def changeset(invite, attrs) do
    invite
    |> cast(attrs, [
      :document_id,
      :invited_by_id,
      :accepted_by_id,
      :email,
      :role,
      :token_hash,
      :accepted_at,
      :expires_at,
      :inserted_at
    ])
    |> validate_required([:document_id, :email, :role, :token_hash, :inserted_at])
    |> update_change(:email, fn e -> e |> String.trim() |> String.downcase() end)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, message: "must be a valid email")
    |> validate_inclusion(:role, @valid_roles)
    |> unique_constraint(:token_hash)
  end

  def pending?(%__MODULE__{accepted_at: nil, expires_at: nil}), do: true

  def pending?(%__MODULE__{accepted_at: nil, expires_at: exp}) do
    DateTime.compare(exp, DateTime.utc_now()) == :gt
  end

  def pending?(%__MODULE__{}), do: false
end
