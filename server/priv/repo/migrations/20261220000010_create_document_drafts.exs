defmodule Alexandria.Repo.Migrations.CreateDocumentDrafts do
  use Ecto.Migration

  def change do
    create table(:document_drafts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all), null: false
      add :base_version, :integer, null: false, default: 1
      add :revision, :integer, null: false, default: 0
      add :state, :map, null: false, default: %{}
      add :updated_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:document_drafts, [:document_id])
  end
end
