defmodule Alexandria.Documents.DocumentCollaborator do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @roles ~w(author editor commenter viewer)

  schema "document_collaborators" do
    belongs_to :document, Alexandria.Documents.Document
    belongs_to :user, Alexandria.Accounts.User
    belongs_to :invited_by, Alexandria.Accounts.User
    field :role, :string

    timestamps(type: :utc_datetime_usec)
  end

  def roles, do: @roles

  def changeset(collaborator, attrs) do
    collaborator
    |> cast(attrs, [:document_id, :user_id, :role, :invited_by_id])
    |> validate_required([:document_id, :user_id, :role])
    |> validate_inclusion(:role, @roles)
    |> unique_constraint([:document_id, :user_id])
  end
end
