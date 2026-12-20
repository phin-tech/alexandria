defmodule Alexandria.Documents.DocumentAsset do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "document_assets" do
    belongs_to :version, Alexandria.Documents.DocumentVersion
    field :name, :string
    field :content_type, :string
    field :byte_size, :integer
    field :sha256, :string
    field :storage_key, :string

    field :inserted_at, :utc_datetime_usec
  end

  def changeset(asset, attrs) do
    asset
    |> cast(attrs, [:version_id, :name, :content_type, :byte_size, :sha256, :storage_key, :inserted_at])
    |> validate_required([:version_id, :name, :content_type, :byte_size, :sha256, :storage_key, :inserted_at])
    |> unique_constraint([:version_id, :name])
  end
end
