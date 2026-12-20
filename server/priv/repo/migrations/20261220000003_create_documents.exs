defmodule Alexandria.Repo.Migrations.CreateDocuments do
  use Ecto.Migration

  def change do
    create table(:documents, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :slug, :string
      add :owner_id, references(:users, type: :binary_id, on_delete: :restrict), null: false
      add :title, :string, null: false
      add :subtitle, :string
      add :summary, :text
      add :visibility, :string, null: false, default: "private"
      add :tags, {:array, :string}, null: false, default: []
      add :latest_version, :integer, null: false, default: 0
      add :status, :string, null: false, default: "published"

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:documents, [:slug], where: "slug IS NOT NULL")
    create index(:documents, [:owner_id])
    create index(:documents, [:visibility])
    create constraint(:documents, :visibility_must_be_valid, check: "visibility IN ('private', 'shared')")
  end
end
