defmodule Alexandria.Repo.Migrations.CreateDocumentVersions do
  use Ecto.Migration

  def change do
    create table(:document_versions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all), null: false
      add :version, :integer, null: false
      add :title, :string, null: false
      add :subtitle, :string
      add :summary, :text
      add :status, :string, null: false, default: "published"
      add :tags, {:array, :string}, null: false, default: []
      add :authors, {:array, :string}, null: false, default: []
      add :content_sha256, :string, null: false
      add :rendered_sha256, :string
      add :node_count, :integer, null: false, default: 1
      add :xml_key, :string, null: false
      add :ast_key, :string, null: false
      add :manifest_key, :string, null: false
      add :rendered_key, :string, null: false
      add :provenance, :map, null: false, default: %{}
      add :context, {:array, :map}, null: false, default: []
      add :created_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:document_versions, [:document_id, :version])
    create index(:document_versions, [:document_id])
  end
end
