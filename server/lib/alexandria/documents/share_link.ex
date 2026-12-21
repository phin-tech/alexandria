defmodule Alexandria.Documents.ShareLink do
  @moduledoc """
  Unlisted read-only capability share link for a document.
  Only the SHA-256 hash of the raw token (`axsl_*`) is persisted.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "document_share_links" do
    belongs_to :document, Alexandria.Documents.Document
    belongs_to :created_by, Alexandria.Accounts.User
    field :token_hash, :string
    field :label, :string
    field :expires_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec

    field :inserted_at, :utc_datetime_usec
  end

  def changeset(link, attrs) do
    link
    |> cast(attrs, [:document_id, :created_by_id, :token_hash, :label, :expires_at, :revoked_at, :inserted_at])
    |> validate_required([:document_id, :token_hash, :inserted_at])
    |> validate_length(:label, max: 120)
    |> unique_constraint(:token_hash)
  end

  def active?(%__MODULE__{revoked_at: nil, expires_at: nil}), do: true

  def active?(%__MODULE__{revoked_at: nil, expires_at: exp}) do
    DateTime.compare(exp, DateTime.utc_now()) == :gt
  end

  def active?(%__MODULE__{}), do: false
end
