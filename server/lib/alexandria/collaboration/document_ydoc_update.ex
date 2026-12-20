defmodule Alexandria.Collaboration.DocumentYDocUpdate do
  @moduledoc """
  Append-only Yjs binary update log row for a collaborative document draft.
  Periodically compacted into `document_drafts.ydoc_state`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "document_ydoc_updates" do
    belongs_to :document, Alexandria.Documents.Document
    belongs_to :author, Alexandria.Accounts.User

    field :update, :binary
    field :inserted_at, :utc_datetime_usec
  end

  def changeset(record, attrs) do
    record
    |> cast(attrs, [:document_id, :update, :author_id, :inserted_at])
    |> validate_required([:document_id, :update, :inserted_at])
  end
end
