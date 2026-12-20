defmodule Alexandria.Repo.Migrations.CreateDocumentAssets do
  use Ecto.Migration

  def change do
    create table(:document_assets, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :version_id, references(:document_versions, type: :binary_id, on_delete: :delete_all),
        null: false
      add :name, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :sha256, :string, null: false
      add :storage_key, :string, null: false

      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:document_assets, [:version_id, :name])
    create index(:document_assets, [:version_id])
  end
end
