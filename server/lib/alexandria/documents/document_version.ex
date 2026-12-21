defmodule Alexandria.Documents.DocumentVersion do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "document_versions" do
    belongs_to :document, Alexandria.Documents.Document
    field :version, :integer
    field :title, :string
    field :subtitle, :string
    field :summary, :string
    field :status, :string, default: "published"
    field :tags, {:array, :string}, default: []
    field :authors, {:array, :string}, default: []
    field :content_sha256, :string
    field :rendered_sha256, :string
    field :node_count, :integer, default: 1
    field :xml_key, :string
    field :markdown_key, :string
    field :ast_key, :string
    field :manifest_key, :string
    field :rendered_key, :string
    field :provenance, :map, default: %{}
    field :context, {:array, :map}, default: []
    field :search_text, :string
    belongs_to :created_by, Alexandria.Accounts.User

    has_many :assets, Alexandria.Documents.DocumentAsset, foreign_key: :version_id

    field :inserted_at, :utc_datetime_usec
  end

  def changeset(version, attrs) do
    version
    |> cast(attrs, [
      :id,
      :document_id,
      :version,
      :title,
      :subtitle,
      :summary,
      :status,
      :tags,
      :authors,
      :content_sha256,
      :rendered_sha256,
      :node_count,
      :xml_key,
      :markdown_key,
      :ast_key,
      :manifest_key,
      :rendered_key,
      :provenance,
      :context,
      :search_text,
      :created_by_id,
      :inserted_at
    ])
    |> validate_required([
      :document_id,
      :version,
      :title,
      :content_sha256,
      :node_count,
      :ast_key,
      :manifest_key,
      :rendered_key,
      :inserted_at
    ])
    |> unique_constraint([:document_id, :version])
  end
end
