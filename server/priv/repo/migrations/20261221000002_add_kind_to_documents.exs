defmodule Alexandria.Repo.Migrations.AddKindToDocuments do
  use Ecto.Migration

  def change do
    alter table(:documents) do
      add :kind, :string, null: false, default: "xml"
    end

    alter table(:document_versions) do
      modify :xml_key, :string, null: true, from: {:string, null: false}
    end
  end
end
