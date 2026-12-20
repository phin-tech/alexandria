defmodule Alexandria.Repo.Migrations.AddDualAnchorsToAnnotations do
  use Ecto.Migration

  def change do
    alter table(:annotations) do
      add :rel_start, :text
      add :rel_end, :text
      add :prefix, :text
      add :suffix, :text
    end
  end
end
