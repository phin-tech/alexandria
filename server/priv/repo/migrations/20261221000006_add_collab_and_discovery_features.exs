defmodule Alexandria.Repo.Migrations.AddCollabAndDiscoveryFeatures do
  use Ecto.Migration

  def change do
    alter table(:documents) do
      add :folder, :string
      add :is_template, :boolean, default: false, null: false
      add :webhook_url, :string
      add :forked_from_id, :binary_id
    end

    create index(:documents, [:folder])
    create index(:documents, [:is_template])

    alter table(:document_versions) do
      add :search_text, :text
    end

    create table(:document_share_links, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all), null: false
      add :token_hash, :string, null: false
      add :label, :string
      add :expires_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec
      add :created_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:document_share_links, [:token_hash])
    create index(:document_share_links, [:document_id])

    create table(:document_invites, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all), null: false
      add :email, :string, null: false
      add :role, :string, null: false
      add :token_hash, :string, null: false
      add :invited_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :accepted_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :accepted_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:document_invites, [:token_hash])
    create index(:document_invites, [:document_id])
    create index(:document_invites, [:email])

    create table(:document_notifications, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :document_id, references(:documents, type: :binary_id, on_delete: :delete_all)
      add :kind, :string, null: false
      add :title, :string, null: false
      add :body, :text
      add :actor_name, :string
      add :href, :string
      add :read_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:document_notifications, [:user_id, :read_at])
    create index(:document_notifications, [:document_id])
  end
end
