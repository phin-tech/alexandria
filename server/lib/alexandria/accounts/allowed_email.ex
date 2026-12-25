defmodule Alexandria.Accounts.AllowedEmail do
  @moduledoc "An email address that may use single sign-on while public sign-ups are off."

  use Ecto.Schema
  import Ecto.Changeset

  alias Alexandria.Accounts.User

  @primary_key {:email, :string, autogenerate: false}
  schema "allowed_emails" do
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(allowed_email, attrs) do
    allowed_email
    |> cast(attrs, [:email])
    |> validate_required([:email])
    |> User.validate_email()
    |> validate_length(:email, max: 255)
  end
end
