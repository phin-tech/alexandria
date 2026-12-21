defmodule Alexandria.OAuth.Client do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "oauth_clients" do
    field :client_id, :string
    field :client_name, :string
    field :redirect_uris, {:array, :string}, default: []
    field :inserted_at, :utc_datetime_usec
  end

  def changeset(client, attrs) do
    client
    |> cast(attrs, [:client_id, :client_name, :redirect_uris, :inserted_at])
    |> validate_required([:client_id, :client_name, :redirect_uris, :inserted_at])
    |> validate_length(:client_name, min: 1, max: 120)
    |> validate_change(:redirect_uris, fn :redirect_uris, uris ->
      cond do
        uris == [] -> [redirect_uris: "must include at least one redirect URI"]
        length(uris) > 10 -> [redirect_uris: "cannot exceed 10 redirect URIs"]
        not Enum.all?(uris, &Alexandria.OAuth.valid_redirect_uri?/1) -> [redirect_uris: "contains an invalid redirect URI"]
        true -> []
      end
    end)
    |> unique_constraint(:client_id)
  end
end
