defmodule Alexandria.Glossary.Term do
  @moduledoc """
  Shared global glossary definition merged dynamically into live reader and
  editor tooltips (without mutating immutable archived snapshots).
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @valid_statuses ~w(approved proposed)

  schema "glossary_terms" do
    field :term, :string
    field :term_lower, :string
    field :definition, :string
    field :status, :string, default: "approved"

    belongs_to :source_document, Alexandria.Documents.Document
    belongs_to :created_by, Alexandria.Accounts.User

    timestamps(type: :utc_datetime_usec)
  end

  def valid_statuses, do: @valid_statuses

  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:term, :definition, :status, :source_document_id, :created_by_id])
    |> trim_field(:term)
    |> trim_field(:definition)
    |> put_term_lower()
    |> validate_required([:term, :term_lower, :definition, :status])
    |> validate_length(:term, min: 2, max: 200)
    |> validate_length(:definition, min: 1, max: 4_000)
    |> validate_inclusion(:status, @valid_statuses)
    |> unique_constraint(:term_lower, message: "already exists in the global glossary")
  end

  defp trim_field(cs, field) do
    update_change(cs, field, fn
      v when is_binary(v) -> String.trim(v)
      other -> other
    end)
  end

  defp put_term_lower(cs) do
    case get_field(cs, :term) do
      t when is_binary(t) and t != "" -> put_change(cs, :term_lower, String.downcase(t))
      _ -> cs
    end
  end
end
