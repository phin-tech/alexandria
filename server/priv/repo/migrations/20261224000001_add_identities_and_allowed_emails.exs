defmodule Alexandria.Repo.Migrations.AddIdentitiesAndAllowedEmails do
  use Ecto.Migration

  # `users.oidc_provider` and `users.oidc_subject` are no longer read. They stay
  # for now so the previous release still works if this one is rolled back.
  def up do
    create table(:user_identities, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :subject, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:user_identities, [:provider, :subject])
    create unique_index(:user_identities, [:user_id, :provider])

    create table(:allowed_emails, primary_key: false) do
      add :email, :string, primary_key: true

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    execute """
    INSERT INTO user_identities (id, user_id, provider, subject, inserted_at, updated_at)
    SELECT gen_random_uuid(), id, oidc_provider, oidc_subject, now(), now()
    FROM users
    WHERE oidc_provider IS NOT NULL AND oidc_subject IS NOT NULL
    """

    # People who already sign in this way keep their access.
    execute """
    INSERT INTO allowed_emails (email, inserted_at)
    SELECT email, now()
    FROM users
    WHERE oidc_provider IS NOT NULL AND oidc_subject IS NOT NULL
    """
  end

  def down do
    drop table(:allowed_emails)
    drop table(:user_identities)
  end
end
