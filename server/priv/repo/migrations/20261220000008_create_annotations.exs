defmodule Alexandria.Repo.Migrations.CreateAnnotations do
  use Ecto.Migration

  def change do
    create table(:annotations, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all), null: false
      add :version_number, :integer
      add :node_id, :string, null: false
      add :anchor_quote, :text
      add :kind, :string, null: false
      add :status, :string, null: false, default: "open"
      add :term, :string
      add :title, :string
      add :body, :text, null: false
      add :resolution_term, :string
      add :resolution_title, :string
      add :resolution_body, :text
      add :reviewer_note, :text
      add :origin, :map, null: false, default: %{}
      add :author_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :reviewer_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :reviewed_at, :utc_datetime_usec
      add :incorporated_version, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create index(:annotations, [:document_id, :status])
    create index(:annotations, [:document_id, :node_id])
  end
end
