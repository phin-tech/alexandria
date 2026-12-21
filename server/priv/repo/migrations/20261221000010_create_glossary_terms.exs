defmodule Alexandria.Repo.Migrations.CreateGlossaryTerms do
  use Ecto.Migration

  def change do
    create table(:glossary_terms, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :term, :string, null: false
      add :term_lower, :string, null: false
      add :definition, :text, null: false
      add :status, :string, null: false, default: "approved"
      add :source_document_id, references(:documents, type: :binary_id, on_delete: :nilify_all)
      add :created_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:glossary_terms, [:term_lower])
    create index(:glossary_terms, [:status])

    alter table(:documents) do
      add :use_global_glossary, :boolean, null: false, default: true
    end
  end
end
