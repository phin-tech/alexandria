defmodule Alexandria.Documents.Annotation do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @kinds ~w(comment definition footnote revision)
  @statuses ~w(open accepted revised rejected)
  @allowed_origin_keys ~w(agent model harness session_ref)

  schema "annotations" do
    belongs_to :document, Alexandria.Documents.Document
    belongs_to :author, Alexandria.Accounts.User
    belongs_to :reviewer, Alexandria.Accounts.User
    belongs_to :parent, __MODULE__
    has_many :replies, __MODULE__, foreign_key: :parent_id

    field :version_number, :integer
    field :node_id, :string
    field :anchor_quote, :string
    field :rel_start, :string
    field :rel_end, :string
    field :prefix, :string
    field :suffix, :string
    field :kind, :string
    field :status, :string, default: "open"
    field :term, :string
    field :title, :string
    field :body, :string
    field :resolution_term, :string
    field :resolution_title, :string
    field :resolution_body, :string
    field :reviewer_note, :string
    field :origin, :map, default: %{}
    field :reviewed_at, :utc_datetime_usec
    field :incorporated_version, :integer

    timestamps(type: :utc_datetime_usec)
  end

  def kinds, do: @kinds
  def statuses, do: @statuses
  def allowed_origin_keys, do: @allowed_origin_keys

  def create_changeset(annotation, attrs) do
    annotation
    |> cast(attrs, [
      :document_id,
      :parent_id,
      :version_number,
      :node_id,
      :anchor_quote,
      :rel_start,
      :rel_end,
      :prefix,
      :suffix,
      :kind,
      :term,
      :title,
      :body,
      :origin,
      :author_id
    ])
    |> put_change(:status, "open")
    |> trim_fields([:node_id, :anchor_quote, :term, :title, :body])
    |> validate_required([:document_id, :node_id, :kind, :body])
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:node_id, max: 200)
    |> validate_length(:term, max: 200)
    |> validate_length(:title, max: 300)
    |> validate_length(:anchor_quote, max: 2_000)
    |> validate_length(:rel_start, max: 2_000)
    |> validate_length(:rel_end, max: 2_000)
    |> validate_length(:prefix, max: 500)
    |> validate_length(:suffix, max: 500)
    |> validate_length(:body, max: 20_000)
    |> validate_number(:version_number, greater_than: 0)
    |> validate_definition_term()
    |> validate_origin()
  end

  def review_changeset(annotation, attrs) do
    annotation
    |> cast(attrs, [
      :status,
      :resolution_term,
      :resolution_title,
      :resolution_body,
      :reviewer_note,
      :reviewer_id,
      :reviewed_at
    ])
    |> trim_fields([:resolution_term, :resolution_title, :resolution_body, :reviewer_note])
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:resolution_term, max: 200)
    |> validate_length(:resolution_title, max: 300)
    |> validate_length(:resolution_body, max: 20_000)
    |> validate_length(:reviewer_note, max: 5_000)
  end

  defp trim_fields(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, cs ->
      case get_change(cs, field) do
        val when is_binary(val) ->
          case String.trim(val) do
            "" -> put_change(cs, field, nil)
            trimmed -> put_change(cs, field, trimmed)
          end

        _ ->
          cs
      end
    end)
  end

  defp validate_definition_term(changeset) do
    if get_field(changeset, :kind) == "definition" do
      validate_required(changeset, [:term])
    else
      changeset
    end
  end

  defp validate_origin(changeset) do
    case get_field(changeset, :origin) do
      nil ->
        put_change(changeset, :origin, %{})

      map when is_map(map) ->
        Enum.reduce(map, %{}, fn {k, v}, acc ->
          key = to_string(k)

          if key in @allowed_origin_keys and is_binary(v) do
            trimmed = String.trim(v)
            if trimmed != "", do: Map.put(acc, key, String.slice(trimmed, 0, 300)), else: acc
          else
            acc
          end
        end)
        |> then(fn clean -> put_change(changeset, :origin, clean) end)

      _ ->
        add_error(changeset, :origin, "must be a map")
    end
  end
end
