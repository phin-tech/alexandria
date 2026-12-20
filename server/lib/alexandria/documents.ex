defmodule Alexandria.Documents do
  @moduledoc """
  Document querying, authorization, and immutable artifact retrieval.
  """

  import Ecto.Query

  alias Alexandria.Accounts.User
  alias Alexandria.Documents.{Document, DocumentAsset, DocumentVersion}
  alias Alexandria.Repo
  alias Alexandria.Storage

  def can_read?(_user, %Document{visibility: "shared"}), do: true
  def can_read?(%User{id: uid}, %Document{owner_id: uid}), do: true
  def can_read?(_, _), do: false

  def can_write?(%User{id: uid}, %Document{owner_id: uid}), do: true
  def can_write?(_, _), do: false

  @doc """
  Returns the preferred URL/CLI identifier for a document (human-readable slug if present,
  otherwise its UUID).
  """
  def public_id(%Document{slug: slug}) when is_binary(slug) and slug != "", do: slug
  def public_id(%Document{id: id}), do: id

  @doc """
  Converts a title or XML document ID into a URL-safe slug (lowercase ASCII letters,
  digits, and single hyphens).
  """
  def slugify(nil), do: nil

  def slugify(raw) when is_binary(raw) do
    slug =
      raw
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 72)
      |> String.trim("-")

    cond do
      slug == "" -> nil
      slug in ["new", "edit"] -> "#{slug}-doc"
      true -> slug
    end
  end

  def list_accessible(user_or_nil, filters \\ %{}) do
    base =
      case user_or_nil do
        %User{id: uid} ->
          from d in Document, where: d.visibility == "shared" or d.owner_id == ^uid

        nil ->
          from d in Document, where: d.visibility == "shared"
      end

    base
    |> apply_visibility_filter(filters["visibility"] || filters[:visibility])
    |> apply_tag_filter(filters["tag"] || filters[:tag])
    |> apply_search_filter(filters["q"] || filters[:q])
    |> order_by([d], desc: d.updated_at)
    |> Repo.all()
  end

  def list_all_tags(user_or_nil) do
    user_or_nil
    |> list_accessible()
    |> Enum.flat_map(& &1.tags)
    |> Enum.uniq()
    |> Enum.sort()
  end

  def get_document(id_or_slug) when is_binary(id_or_slug) do
    case Ecto.UUID.cast(id_or_slug) do
      {:ok, uuid} -> Repo.get(Document, uuid)
      :error -> Repo.get_by(Document, slug: String.downcase(id_or_slug))
    end
  end

  def get_document(_), do: nil

  def authorize_read(user_or_nil, id_or_slug) do
    case get_document(id_or_slug) do
      nil -> {:error, :not_found}
      doc -> if can_read?(user_or_nil, doc), do: {:ok, doc}, else: {:error, :forbidden}
    end
  end

  def authorize_write(nil, _id_or_slug), do: {:error, :unauthorized}

  def authorize_write(%User{} = user, id_or_slug) do
    case get_document(id_or_slug) do
      nil -> {:error, :not_found}
      doc -> if can_write?(user, doc), do: {:ok, doc}, else: {:error, :forbidden}
    end
  end

  def list_versions(%Document{id: doc_id}) do
    from(v in DocumentVersion,
      where: v.document_id == ^doc_id,
      order_by: [desc: v.version],
      preload: [:assets, :created_by]
    )
    |> Repo.all()
  end

  def get_version(%Document{id: doc_id, latest_version: latest}, "latest") when latest > 0 do
    get_version_by_number(doc_id, latest)
  end

  def get_version(%Document{id: doc_id}, version) when is_integer(version) and version > 0 do
    get_version_by_number(doc_id, version)
  end

  def get_version(%Document{} = doc, version_str) when is_binary(version_str) do
    case Integer.parse(version_str) do
      {num, ""} when num > 0 -> get_version(doc, num)
      _ -> nil
    end
  end

  def get_version(_, _), do: nil

  defp get_version_by_number(doc_id, version_num) do
    from(v in DocumentVersion,
      where: v.document_id == ^doc_id and v.version == ^version_num,
      preload: [:assets, :created_by]
    )
    |> Repo.one()
  end

  def get_asset(%DocumentVersion{id: version_id}, name) when is_binary(name) do
    from(a in DocumentAsset, where: a.version_id == ^version_id and a.name == ^name)
    |> Repo.one()
  end

  def get_asset(_, _), do: nil

  def read_artifact(storage_key) when is_binary(storage_key) do
    Storage.get(storage_key)
  end

  def update_visibility(%Document{} = doc, visibility) do
    doc
    |> Document.visibility_changeset(%{visibility: visibility})
    |> Repo.update()
  end

  defp apply_visibility_filter(query, vis) when vis in ["private", "shared"] do
    from d in query, where: d.visibility == ^vis
  end

  defp apply_visibility_filter(query, _), do: query

  defp apply_tag_filter(query, tag) when is_binary(tag) and tag != "" do
    trimmed = String.trim(tag)
    from d in query, where: ^trimmed in d.tags
  end

  defp apply_tag_filter(query, _), do: query

  defp apply_search_filter(query, q) when is_binary(q) and q != "" do
    pattern = "%" <> escape_like(String.trim(q)) <> "%"

    from d in query,
      where:
        ilike(d.title, ^pattern) or
          ilike(d.subtitle, ^pattern) or
          ilike(d.summary, ^pattern)
  end

  defp apply_search_filter(query, _), do: query

  defp escape_like(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
