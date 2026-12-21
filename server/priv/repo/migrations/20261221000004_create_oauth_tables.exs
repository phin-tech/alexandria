defmodule Alexandria.Repo.Migrations.CreateOAuthTables do
  use Ecto.Migration

  def change do
    create table(:oauth_clients, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :client_id, :string, null: false
      add :client_name, :string, null: false
      add :redirect_uris, {:array, :string}, null: false, default: []
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:oauth_clients, [:client_id])

    create table(:oauth_codes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :code_hash, :string, null: false
      add :client_id, :string, null: false
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :redirect_uri, :string, null: false
      add :code_challenge, :string, null: false
      add :code_challenge_method, :string, null: false
      add :scope, :string, null: false, default: "mcp"
      add :expires_at, :utc_datetime_usec, null: false
      add :used_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:oauth_codes, [:code_hash])
    create index(:oauth_codes, [:user_id])
  end
end
