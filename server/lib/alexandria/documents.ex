defmodule Alexandria.Documents do
  @moduledoc """
  Document querying, role-based authorization, collaborator management,
  and immutable artifact retrieval.
  """

  import Ecto.Query

  alias Alexandria.Accounts
  alias Alexandria.Accounts.User
  alias Alexandria.Documents.{Document, DocumentAsset, DocumentCollaborator, DocumentVersion}
  alias Alexandria.Repo
  alias Alexandria.Storage

  @role_ranks %{nil => 0, viewer: 1, commenter: 2, editor: 3, author: 4}
  @role_atoms %{
    "viewer" => :viewer,
    "commenter" => :commenter,
    "editor" => :editor,
    "author" => :author
  }

  # ---------------------------------------------------------------------------
  # Role-Based Authorization
  # ---------------------------------------------------------------------------

  @doc """
  Computes the effective role for `user_or_nil` on `doc`.

  - Owner (`doc.owner_id == user.id`) is always `:author`.
  - Otherwise takes the highest rank between implicit (`"shared"` => `:viewer`,
    `"private"` => `nil`) and any explicit `document_collaborators` row.
  """
  @spec role_for(User.t() | nil, Document.t()) :: :author | :editor | :commenter | :viewer | nil
  def role_for(%User{id: uid}, %Document{owner_id: uid}), do: :author

  def role_for(user_or_nil, %Document{id: doc_id, visibility: visibility}) do
    implicit = if visibility == "shared", do: :viewer, else: nil

    explicit =
      case user_or_nil do
        %User{id: uid} ->
          from(c in DocumentCollaborator,
            where: c.document_id == ^doc_id and c.user_id == ^uid,
            select: c.role
          )
          |> Repo.one()
          |> role_to_atom()

        _ ->
          nil
      end

    higher_role(implicit, explicit)
  end

  def role_for(_, _), do: nil

  def role_name(nil), do: nil
  def role_name(role) when is_atom(role), do: Atom.to_string(role)

  def can_read?(user, %Document{} = doc), do: role_for(user, doc) in [:author, :editor, :commenter, :viewer]
  def can_read?(_, _), do: false

  def can_comment?(user, %Document{} = doc), do: role_for(user, doc) in [:author, :editor, :commenter]
  def can_comment?(_, _), do: false

  def can_edit?(user, %Document{} = doc), do: role_for(user, doc) in [:author, :editor]
  def can_edit?(_, _), do: false

  def can_manage?(user, %Document{} = doc), do: role_for(user, doc) == :author
  def can_manage?(_, _), do: false

  @doc "Delegates to `can_edit?/2` for publishing new versions."
  def can_write?(user, doc), do: can_edit?(user, doc)

  @doc """
  Authorizes `user_or_nil` for `required_capability` (`:read | :comment | :edit | :write | :manage`)
  on the document identified by UUID or slug.
  """
  def authorize_role(user_or_nil, id_or_slug, required_capability) do
    case get_document(id_or_slug) do
      nil ->
        {:error, :not_found}

      doc ->
        role = role_for(user_or_nil, doc)

        cond do
          required_capability != :read and is_nil(user_or_nil) ->
            {:error, :unauthorized}

          capability_allowed?(role, required_capability) ->
            {:ok, doc, role}

          true ->
            {:error, :forbidden}
        end
    end
  end

  def authorize_read(user_or_nil, id_or_slug) do
    case authorize_role(user_or_nil, id_or_slug, :read) do
      {:ok, doc, _role} -> {:ok, doc}
      err -> err
    end
  end

  def authorize_write(nil, _id_or_slug), do: {:error, :unauthorized}

  def authorize_write(%User{} = user, id_or_slug) do
    case authorize_role(user, id_or_slug, :edit) do
      {:ok, doc, _role} -> {:ok, doc}
      err -> err
    end
  end

  defp capability_allowed?(role, :read), do: role in [:author, :editor, :commenter, :viewer]
  defp capability_allowed?(role, :comment), do: role in [:author, :editor, :commenter]
  defp capability_allowed?(role, :edit), do: role in [:author, :editor]
  defp capability_allowed?(role, :write), do: role in [:author, :editor]
  defp capability_allowed?(role, :manage), do: role == :author
  defp capability_allowed?(_role, _), do: false

  defp higher_role(a, b) do
    if Map.get(@role_ranks, a, 0) >= Map.get(@role_ranks, b, 0), do: a, else: b
  end

  defp role_to_atom(role) when is_binary(role), do: Map.get(@role_atoms, role)
  defp role_to_atom(_), do: nil

  # ---------------------------------------------------------------------------
  # Collaborator CRUD
  # ---------------------------------------------------------------------------

  @doc """
  Returns explicit collaborator rows for `doc` with `:user` preloaded.
  """
  def list_collaborators(%Document{id: doc_id}) do
    from(c in DocumentCollaborator,
      where: c.document_id == ^doc_id,
      preload: [:user],
      order_by: [asc: c.inserted_at]
    )
    |> Repo.all()
  end

  @doc """
  Adds or updates a collaborator role by email. Only `:author` (`can_manage?`) may manage collaborators.
  The document owner cannot be added or downgraded as a collaborator row.
  """
  def upsert_collaborator(%User{} = actor, %Document{} = doc, attrs) when is_map(attrs) do
    if not can_manage?(actor, doc) do
      {:error, :forbidden}
    else
      email = Map.get(attrs, "email") || Map.get(attrs, :email)
      role = Map.get(attrs, "role") || Map.get(attrs, :role)

      cond do
        not is_binary(email) or String.trim(email) == "" ->
          {:error, :invalid_email}

        role not in DocumentCollaborator.roles() ->
          {:error, :invalid_role}

        true ->
          case Accounts.get_user_by_email(email) do
            nil ->
              {:error, :user_not_found}

            %User{id: target_id} = target_user ->
              if target_id == doc.owner_id do
                {:error, :cannot_modify_owner}
              else
                case Repo.get_by(DocumentCollaborator, document_id: doc.id, user_id: target_id) do
                  nil ->
                    %DocumentCollaborator{}
                    |> DocumentCollaborator.changeset(%{
                      document_id: doc.id,
                      user_id: target_id,
                      role: role,
                      invited_by_id: actor.id
                    })
                    |> Repo.insert()
                    |> preload_collaborator_user(target_user)

                  %DocumentCollaborator{} = existing ->
                    existing
                    |> DocumentCollaborator.changeset(%{role: role, invited_by_id: actor.id})
                    |> Repo.update()
                    |> preload_collaborator_user(target_user)
                end
              end
          end
      end
    end
  end

  defp preload_collaborator_user({:ok, collab}, user), do: {:ok, %{collab | user: user}}
  defp preload_collaborator_user(err, _user), do: err

  @doc """
  Removes a collaborator from `doc` by `user_id`. The document owner cannot be removed.
  """
  def remove_collaborator(%Document{id: doc_id, owner_id: owner_id}, user_id)
      when is_binary(user_id) do
    case Ecto.UUID.cast(user_id) do
      :error ->
        {:error, :not_found}

      {:ok, uuid} ->
        if uuid == owner_id do
          {:error, :cannot_remove_owner}
        else
          case Repo.get_by(DocumentCollaborator, document_id: doc_id, user_id: uuid) do
            nil -> {:error, :not_found}
            collab -> Repo.delete(collab)
          end
        end
    end
  end

  def remove_collaborator(%User{} = actor, %Document{} = doc, user_id) do
    if can_manage?(actor, doc) do
      remove_collaborator(doc, user_id)
    else
      {:error, :forbidden}
    end
  end

  # ---------------------------------------------------------------------------
  # Identifiers & slugs
  # ---------------------------------------------------------------------------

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

  # ---------------------------------------------------------------------------
  # Querying & Versions
  # ---------------------------------------------------------------------------

  def list_accessible(user_or_nil, filters \\ %{}) do
    base =
      case user_or_nil do
        %User{id: uid} ->
          collab_doc_ids =
            from c in DocumentCollaborator,
              where: c.user_id == ^uid,
              select: c.document_id

          from d in Document,
            where:
              d.visibility == "shared" or
                d.owner_id == ^uid or
                d.id in subquery(collab_doc_ids)

        nil ->
          from d in Document, where: d.visibility == "shared"
      end

    base
    |> apply_visibility_filter(filters["visibility"] || filters[:visibility])
    |> apply_status_filter(filters["status"] || filters[:status])
    |> apply_tag_filter(filters["tag"] || filters[:tag])
    |> apply_search_filter(filters["q"] || filters[:q])
    |> order_by([d], desc: d.updated_at)
    |> Repo.all()
  end

  @doc """
  Returns a map `%{document_id => role_atom}` for efficient role labeling across lists.
  """
  def roles_for_documents(nil, docs) do
    Map.new(docs, fn d ->
      {d.id, if(d.visibility == "shared", do: :viewer, else: nil)}
    end)
  end

  def roles_for_documents(%User{id: uid}, docs) do
    doc_ids = Enum.map(docs, & &1.id)

    explicit_map =
      if doc_ids == [] do
        %{}
      else
        from(c in DocumentCollaborator,
          where: c.user_id == ^uid and c.document_id in ^doc_ids,
          select: {c.document_id, c.role}
        )
        |> Repo.all()
        |> Map.new(fn {doc_id, role} -> {doc_id, role_to_atom(role)} end)
      end

    Map.new(docs, fn d ->
      role =
        if d.owner_id == uid do
          :author
        else
          implicit = if d.visibility == "shared", do: :viewer, else: nil
          higher_role(implicit, Map.get(explicit_map, d.id))
        end

      {d.id, role}
    end)
  end

  def list_all_tags(user_or_nil) do
    user_or_nil
    |> list_accessible()
    |> Enum.flat_map(& &1.tags)
    |> Enum.uniq()
    |> Enum.sort()
  end

  def get_document(id_or_slug) when is_binary(id_or_slug) do
    if byte_size(id_or_slug) == 36 do
      case Ecto.UUID.cast(id_or_slug) do
        {:ok, uuid} -> Repo.get(Document, uuid)
        :error -> Repo.get_by(Document, slug: String.downcase(id_or_slug))
      end
    else
      Repo.get_by(Document, slug: String.downcase(id_or_slug))
    end
  end

  def get_document(_), do: nil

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

  def update_review_mode(%Document{} = doc, review_mode) do
    doc
    |> Document.review_mode_changeset(%{review_mode: review_mode})
    |> Repo.update()
  end

  def update_status(%Document{} = doc, status) do
    doc
    |> Document.status_changeset(%{status: status})
    |> Repo.update()
  end

  def delete_document(%User{} = actor, %Document{} = doc) do
    if not can_manage?(actor, doc) do
      {:error, :forbidden}
    else
      # Stop any live Yjs room before deleting DB rows
      case Registry.lookup(Alexandria.YDocRegistry, doc.id) do
        [{pid, _}] -> DynamicSupervisor.terminate_child(Alexandria.YDocSupervisor, pid)
        [] -> :ok
      end

      # Delete DB row (cascades versions, assets, collaborators, annotations, drafts, ydoc updates)
      Repo.delete(doc)
    end
  end

  defp apply_status_filter(query, "archived") do
    from d in query, where: d.status == "archived"
  end

  defp apply_status_filter(query, "all"), do: query

  defp apply_status_filter(query, _active_default) do
    from d in query, where: d.status != "archived"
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
