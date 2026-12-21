defmodule Alexandria.Repo.Migrations.AddParentDocumentId do
  use Ecto.Migration

  def change do
    alter table(:documents) do
      add :parent_document_id, references(:documents, type: :binary_id, on_delete: :nilify_all)
      add :sort_order, :integer, default: 0, null: false
    end

    create index(:documents, [:parent_document_id, :sort_order])
  end
end
