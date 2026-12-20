defmodule Alexandria.Repo.Migrations.AddYdocStorage do
  use Ecto.Migration

  def change do
    alter table(:document_drafts) do
      add :ydoc_state, :binary
    end

    create table(:document_ydoc_updates, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all), null: false
      add :update, :binary, null: false
      add :author_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:document_ydoc_updates, [:document_id, :inserted_at])
  end
end
