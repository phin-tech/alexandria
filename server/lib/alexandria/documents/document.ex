defmodule Alexandria.Documents.Document do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @valid_visibilities ~w(private shared)
  @valid_review_modes ~w(direct review)
  @valid_statuses ~w(draft review published archived)
  @valid_kinds ~w(xml html markdown)

  schema "documents" do
    field :slug, :string
    field :kind, :string, default: "xml"
    belongs_to :owner, Alexandria.Accounts.User
    field :title, :string
    field :subtitle, :string
    field :summary, :string
    field :visibility, :string, default: "private"
    field :review_mode, :string, default: "direct"
    field :tags, {:array, :string}, default: []
    field :latest_version, :integer, default: 0
    field :status, :string, default: "published"

    has_many :versions, Alexandria.Documents.DocumentVersion
    has_many :collaborators, Alexandria.Documents.DocumentCollaborator
    has_many :annotations, Alexandria.Documents.Annotation

    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(document, attrs) do
    document
    |> cast(attrs, [
      :id,
      :slug,
      :kind,
      :owner_id,
      :title,
      :subtitle,
      :summary,
      :visibility,
      :tags,
      :latest_version,
      :status
    ])
    |> validate_required([:owner_id, :title, :visibility, :latest_version, :status, :kind])
    |> validate_inclusion(:visibility, @valid_visibilities)
    |> validate_inclusion(:status, @valid_statuses)
    |> validate_inclusion(:kind, @valid_kinds)
    |> validate_slug()
    |> unique_constraint(:slug)
  end

  def visibility_changeset(document, attrs) do
    document
    |> cast(attrs, [:visibility])
    |> validate_required([:visibility])
    |> validate_inclusion(:visibility, @valid_visibilities)
  end

  def review_mode_changeset(document, attrs) do
    document
    |> cast(attrs, [:review_mode])
    |> validate_required([:review_mode])
    |> validate_inclusion(:review_mode, @valid_review_modes)
  end

  def status_changeset(document, attrs) do
    document
    |> cast(attrs, [:status])
    |> validate_required([:status])
    |> validate_inclusion(:status, @valid_statuses)
  end

  defp validate_slug(changeset) do
    case get_change(changeset, :slug) do
      nil ->
        changeset

      "" ->
        put_change(changeset, :slug, nil)

      slug ->
        changeset
        |> put_change(:slug, String.downcase(String.trim(slug)))
        |> validate_format(:slug, ~r/^[a-z0-9][a-z0-9-]{0,79}$/,
          message: "must contain only lowercase letters, numbers, and hyphens"
        )
        |> validate_exclusion(:slug, ~w(new edit), message: "is reserved")
    end
  end
end
