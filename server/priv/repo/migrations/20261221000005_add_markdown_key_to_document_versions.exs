defmodule Alexandria.Repo.Migrations.AddMarkdownKeyToDocumentVersions do
  use Ecto.Migration

  def change do
    alter table(:document_versions) do
      add :markdown_key, :string
    end
  end
end
