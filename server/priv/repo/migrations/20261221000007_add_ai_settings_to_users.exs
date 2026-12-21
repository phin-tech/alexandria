defmodule Alexandria.Repo.Migrations.AddAiSettingsToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :ai_base_url, :string
      add :ai_model, :string
      add :ai_api_key_encrypted, :text
      add :ai_api_key_last4, :string
    end
  end
end
