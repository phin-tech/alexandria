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
    field :folder, :string
    field :is_template, :boolean, default: false
    field :use_global_glossary, :boolean, default: true
    field :webhook_url, :string
    field :forked_from_id, :binary_id
    field :parent_document_id, :binary_id
    field :sort_order, :integer, default: 0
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
      :folder,
      :is_template,
      :use_global_glossary,
      :webhook_url,
      :forked_from_id,
      :parent_document_id,
      :sort_order,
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

  def metadata_changeset(document, attrs) do
    document
    |> cast(attrs, [:folder, :is_template, :use_global_glossary, :webhook_url, :parent_document_id, :sort_order])
    |> update_change(:folder, fn
      nil -> nil
      f ->
        case String.trim(f) do
          "" -> nil
          t -> String.slice(t, 0, 80)
        end
    end)
    |> update_change(:webhook_url, fn
      nil -> nil
      u ->
        case String.trim(u) do
          "" -> nil
          t -> t
        end
    end)
    |> validate_webhook_url()
  end

  defp validate_webhook_url(changeset) do
    case get_change(changeset, :webhook_url) do
      nil ->
        changeset

      url ->
        if Alexandria.Notifications.valid_webhook_url?(url) do
          changeset
        else
          add_error(changeset, :webhook_url, "must be an https:// URL (or http://localhost in dev)")
        end
    end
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
