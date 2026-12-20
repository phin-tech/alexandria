defmodule Alexandria.Repo.Migrations.AddParentIdToAnnotations do
  use Ecto.Migration

  def change do
    alter table(:annotations) do
      add :parent_id, references(:annotations, type: :binary_id, on_delete: :delete_all)
    end

    create index(:annotations, [:parent_id])
  end
end
