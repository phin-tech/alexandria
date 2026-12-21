defmodule Alexandria.Repo.Migrations.AddReviewModeToDocuments do
  use Ecto.Migration

  def change do
    alter table(:documents) do
      add :review_mode, :string, null: false, default: "direct"
    end
  end
end
