defmodule Alexandria.Documents.Notification do
  @moduledoc """
  In-app notification record for document comments, `@mention` / `@agent`
  requests, review decisions, and proposal incorporations.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @valid_kinds ~w(comment reply mention agent_request review incorporated invite share_created restored)

  schema "document_notifications" do
    belongs_to :user, Alexandria.Accounts.User
    belongs_to :document, Alexandria.Documents.Document
    field :kind, :string
    field :title, :string
    field :body, :string
    field :actor_name, :string
    field :href, :string
    field :read_at, :utc_datetime_usec

    field :inserted_at, :utc_datetime_usec
  end

  def changeset(notification, attrs) do
    notification
    |> cast(attrs, [:user_id, :document_id, :kind, :title, :body, :actor_name, :href, :read_at, :inserted_at])
    |> validate_required([:user_id, :kind, :title, :inserted_at])
    |> validate_inclusion(:kind, @valid_kinds)
  end
end
