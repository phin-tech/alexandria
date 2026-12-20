defmodule Alexandria.Collaboration.DocumentDraft do
  @moduledoc """
  Persisted collaborative working draft for a document, backing the live
  `Grove.Tree` CRDT session.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "document_drafts" do
    belongs_to :document, Alexandria.Documents.Document
    belongs_to :updated_by, Alexandria.Accounts.User

    field :base_version, :integer, default: 1
    field :revision, :integer, default: 0
    field :state, :map, default: %{}
    field :ydoc_state, :binary

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(draft, attrs) do
    draft
    |> cast(attrs, [:document_id, :base_version, :revision, :state, :ydoc_state, :updated_by_id])
    |> validate_required([:document_id, :base_version, :revision, :state])
    |> validate_number(:base_version, greater_than_or_equal_to: 1)
    |> validate_number(:revision, greater_than_or_equal_to: 0)
    |> unique_constraint(:document_id)
  end
end
