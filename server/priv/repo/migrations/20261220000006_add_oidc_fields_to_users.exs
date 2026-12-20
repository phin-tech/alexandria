defmodule Alexandria.Repo.Migrations.AddOidcFieldsToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      modify :password_hash, :string, null: true
      add :oidc_provider, :string
      add :oidc_subject, :string
      add :email_verified, :boolean, null: false, default: false
    end

    create unique_index(:users, [:oidc_provider, :oidc_subject],
             where: "oidc_provider IS NOT NULL AND oidc_subject IS NOT NULL"
           )
  end
end
