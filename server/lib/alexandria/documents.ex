defmodule Alexandria.Documents do
  @moduledoc """
  Document querying, role-based authorization, collaborator management,
  and immutable artifact retrieval.
  """

  import Ecto.Query
  require Logger

  alias Alexandria.Accounts
  alias Alexandria.Accounts.User
  alias Alexandria.Documents.{Annotation, Document, DocumentAsset, DocumentCollaborator, DocumentVersion, Invite, ShareLink}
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
    actor |> do_upsert_collaborator(doc, attrs) |> notify_access_changed(doc)
  end

  @doc "PubSub topic that announces changes to who may read or edit a document."
  def access_topic(doc_id), do: "document_access:#{doc_id}"

  defp notify_access_changed({:ok, _} = ok, %Document{id: doc_id}) do
    Phoenix.PubSub.broadcast(Alexandria.PubSub, access_topic(doc_id), :document_access_changed)
    ok
  end

  defp notify_access_changed(error, _doc), do: error

  defp do_upsert_collaborator(actor, doc, attrs) do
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
  def remove_collaborator(%Document{id: doc_id, owner_id: owner_id} = doc, user_id)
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
            collab -> collab |> Repo.delete() |> notify_access_changed(doc)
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
    |> apply_folder_filter(filters["folder"] || filters[:folder])
    |> apply_template_filter(filters["templates"] || filters[:templates])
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

  def list_folders(user_or_nil) do
    user_or_nil
    |> list_accessible()
    |> Enum.map(& &1.folder)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # ---------------------------------------------------------------------------
  # Subpages / Multi-Tab Documents
  # ---------------------------------------------------------------------------

  @doc """
  Lists accessible child subpages/tabs directly under `parent_doc`, ordered
  by `sort_order` then creation time.
  """
  def list_subpages(user_or_nil, %Document{id: parent_id}) do
    user_or_nil
    |> list_accessible(%{"status" => "all"})
    |> Enum.filter(&(&1.parent_document_id == parent_id))
    |> Enum.sort_by(&{&1.sort_order || 0, &1.inserted_at})
  end

  @doc """
  Returns the full multi-tab group (`[root | subpages]`) containing `doc`.
  If `doc` has no parent and no subpages, returns `[doc]`.
  """
  def list_sibling_tabs(user_or_nil, %Document{} = doc) do
    root =
      case doc.parent_document_id do
        pid when is_binary(pid) ->
          case get_document(pid) do
            %Document{} = p -> if can_read?(user_or_nil, p), do: p, else: doc
            _ -> doc
          end

        _ ->
          doc
      end

    children = list_subpages(user_or_nil, root)
    [root | children]
  end

  @doc """
  Attaches or detaches `doc` under `parent_id_or_nil` (with cycle guard).
  """
  def set_parent_document(%User{} = actor, %Document{} = doc, parent_id_or_nil) do
    cond do
      not can_manage?(actor, doc) ->
        {:error, :forbidden}

      is_nil(parent_id_or_nil) or parent_id_or_nil == "" ->
        update_metadata(doc, %{parent_document_id: nil})

      true ->
        case get_document(parent_id_or_nil) do
          nil ->
            {:error, :parent_not_found}

          %Document{id: same_id} when same_id == doc.id ->
            {:error, :cycle}

          %Document{parent_document_id: p_parent} when p_parent == doc.id ->
            {:error, :cycle}

          %Document{} = parent ->
            if can_edit?(actor, parent) do
              update_metadata(doc, %{parent_document_id: parent.id})
            else
              {:error, :forbidden}
            end
        end
    end
  end

  def update_metadata(%Document{} = doc, attrs) when is_map(attrs) do
    doc
    |> Document.metadata_changeset(attrs)
    |> Repo.update()
  end

  # ---------------------------------------------------------------------------
  # Unlisted Capability Share Links
  # ---------------------------------------------------------------------------

  def create_share_link(%User{} = actor, %Document{} = doc, attrs \\ %{}) do
    if not can_manage?(actor, doc) do
      {:error, :forbidden}
    else
      raw_token = "axsl_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
      token_hash = hash_token(raw_token)
      label = attrs["label"] || attrs[:label]
      expires_in_days = parse_optional_days(attrs["expires_in_days"] || attrs[:expires_in_days])
      now = DateTime.utc_now()

      expires_at =
        if is_integer(expires_in_days) and expires_in_days > 0 do
          DateTime.add(now, expires_in_days * 86_400, :second)
        else
          nil
        end

      cs =
        ShareLink.changeset(%ShareLink{}, %{
          document_id: doc.id,
          created_by_id: actor.id,
          token_hash: token_hash,
          label: if(is_binary(label) and String.trim(label) != "", do: String.trim(label), else: nil),
          expires_at: expires_at,
          inserted_at: now
        })

      case Repo.insert(cs) do
        {:ok, link} -> {:ok, link, raw_token}
        err -> err
      end
    end
  end

  def list_share_links(%Document{id: doc_id}) do
    from(l in ShareLink,
      where: l.document_id == ^doc_id and is_nil(l.revoked_at),
      order_by: [desc: l.inserted_at]
    )
    |> Repo.all()
  end

  def revoke_share_link(%User{} = actor, %Document{} = doc, link_id) when is_binary(link_id) do
    if not can_manage?(actor, doc) do
      {:error, :forbidden}
    else
      case Ecto.UUID.cast(link_id) do
        {:ok, uuid} ->
          from(l in ShareLink, where: l.id == ^uuid and l.document_id == ^doc.id)
          |> Repo.update_all(set: [revoked_at: DateTime.utc_now()])

          :ok

        :error ->
          {:error, :invalid_id}
      end
    end
  end

  def verify_share_token(raw_token) when is_binary(raw_token) and raw_token != "" do
    token_hash = hash_token(raw_token)

    case from(l in ShareLink, where: l.token_hash == ^token_hash, preload: [:document]) |> Repo.one() do
      %ShareLink{document: %Document{} = doc} = link ->
        if ShareLink.active?(link) do
          {:ok, doc, link}
        else
          {:error, :expired_or_revoked}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def verify_share_token(_), do: {:error, :not_found}

  # ---------------------------------------------------------------------------
  # Pending Email Invites (before account exists)
  # ---------------------------------------------------------------------------

  def create_invite(%User{} = actor, %Document{} = doc, attrs) when is_map(attrs) do
    if not can_manage?(actor, doc) do
      {:error, :forbidden}
    else
      email = (attrs["email"] || attrs[:email] || "") |> to_string() |> String.trim() |> String.downcase()
      role = (attrs["role"] || attrs[:role] || "commenter") |> to_string() |> String.trim() |> String.downcase()

      existing = Accounts.get_user_by_email(email)

      # An existing account gets access right away, unless it may have been
      # registered by someone other than the owner of the address.
      cond do
        existing && Accounts.email_trusted?(existing) ->
          case upsert_collaborator(actor, doc, %{"email" => email, "role" => role}) do
            {:ok, collab} -> {:ok, :collaborator, collab}
            err -> err
          end

        true ->
          raw_token = "axiv_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
          now = DateTime.utc_now()
          expires_at = DateTime.add(now, 30 * 86_400, :second)

          cs =
            Invite.changeset(%Invite{}, %{
              document_id: doc.id,
              invited_by_id: actor.id,
              email: email,
              role: role,
              token_hash: hash_token(raw_token),
              expires_at: expires_at,
              inserted_at: now
            })

          case Repo.insert(cs) do
            {:ok, invite} -> {:ok, :invite, invite, raw_token}
            err -> err
          end
      end
    end
  end

  def list_invites(%Document{id: doc_id}) do
    from(i in Invite,
      where: i.document_id == ^doc_id and is_nil(i.accepted_at),
      order_by: [desc: i.inserted_at]
    )
    |> Repo.all()
  end

  def revoke_invite(%User{} = actor, %Document{} = doc, invite_id) when is_binary(invite_id) do
    if not can_manage?(actor, doc) do
      {:error, :forbidden}
    else
      case Ecto.UUID.cast(invite_id) do
        {:ok, uuid} ->
          from(i in Invite, where: i.id == ^uuid and i.document_id == ^doc.id)
          |> Repo.delete_all()

          :ok

        :error ->
          {:error, :invalid_id}
      end
    end
  end

  def redeem_invite_token(%User{} = user, raw_token) when is_binary(raw_token) and raw_token != "" do
    token_hash = hash_token(raw_token)

    case from(i in Invite, where: i.token_hash == ^token_hash, preload: [:document]) |> Repo.one() do
      %Invite{document: %Document{} = doc} = invite ->
        if Invite.pending?(invite) do
          now = DateTime.utc_now()

          Repo.transaction(fn ->
            %DocumentCollaborator{}
            |> DocumentCollaborator.changeset(%{
              document_id: doc.id,
              user_id: user.id,
              role: invite.role,
              invited_by_id: invite.invited_by_id
            })
            |> Repo.insert!(
              on_conflict: {:replace, [:role, :updated_at]},
              conflict_target: [:document_id, :user_id]
            )

            invite
            |> Ecto.Changeset.change(%{accepted_by_id: user.id, accepted_at: now})
            |> Repo.update!()

            doc
          end)
        else
          {:error, :expired}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def redeem_invite_token(_, _), do: {:error, :not_found}

  @doc """
  Accepts what is waiting for a user who just signed in: the invite link they
  opened beforehand, and every invite sent to their address if it is known to be
  theirs. Otherwise they need the link from the invite itself.
  """
  def redeem_pending_invites(%User{} = user, invite_token) do
    if Accounts.email_trusted?(user), do: redeem_invites_for_user(user)
    redeem_invite_token(user, invite_token)
    :ok
  end

  defp redeem_invites_for_user(%User{id: uid, email: email}) when is_binary(email) do
    norm = String.downcase(String.trim(email))
    now = DateTime.utc_now()

    pending =
      from(i in Invite, where: i.email == ^norm and is_nil(i.accepted_at))
      |> Repo.all()
      |> Enum.filter(&Invite.pending?/1)

    Enum.each(pending, fn invite ->
      %DocumentCollaborator{}
      |> DocumentCollaborator.changeset(%{
        document_id: invite.document_id,
        user_id: uid,
        role: invite.role,
        invited_by_id: invite.invited_by_id
      })
      |> Repo.insert(
        on_conflict: :nothing,
        conflict_target: [:document_id, :user_id]
      )

      invite
      |> Ecto.Changeset.change(%{accepted_by_id: uid, accepted_at: now})
      |> Repo.update()
    end)

    length(pending)
  end

  defp redeem_invites_for_user(_), do: 0

  # ---------------------------------------------------------------------------
  # Cross-Document Backlinks & Source Helpers
  # ---------------------------------------------------------------------------

  @doc """
  Finds accessible documents whose latest version references `target_doc`'s
  slug or ID (via `/documents/<slug>`, `[[slug]]`, or raw URL).
  """
  def find_backlinks(user_or_nil, %Document{} = target_doc) do
    slug = target_doc.slug
    patterns =
      ["/documents/#{target_doc.id}"] ++
        if(is_binary(slug) and slug != "", do: ["/documents/#{slug}", "[[#{slug}]]"], else: [])

    docs =
      user_or_nil
      |> list_accessible(%{"status" => "all"})
      |> Enum.reject(&(&1.id == target_doc.id))

    doc_ids = Enum.map(docs, & &1.id)

    if doc_ids == [] do
      []
    else
      version_texts =
        from(v in DocumentVersion,
          join: d in Document,
          on: v.document_id == d.id and v.version == d.latest_version,
          where: d.id in ^doc_ids and not is_nil(v.search_text),
          select: {d.id, v.search_text}
        )
        |> Repo.all()
        |> Map.new()

      Enum.filter(docs, fn d ->
        text = Map.get(version_texts, d.id, "")
        text != "" and Enum.any?(patterns, &String.contains?(text, &1))
      end)
    end
  end

  @doc """
  Reads the canonical source text (`xml`, `markdown`, or `html`) for a version.
  """
  def read_version_source(%Document{kind: kind}, %DocumentVersion{} = v) do
    key =
      case kind do
        "html" -> v.rendered_key
        "markdown" -> v.markdown_key || v.xml_key
        _ -> v.xml_key || v.markdown_key
      end

    if is_binary(key), do: read_artifact(key), else: {:error, :not_found}
  end

  defp hash_token(raw), do: :crypto.hash(:sha256, raw) |> Base.encode16(case: :lower)

  defp parse_optional_days(nil), do: nil
  defp parse_optional_days(""), do: nil
  defp parse_optional_days(n) when is_integer(n), do: n

  defp parse_optional_days(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} when n > 0 -> min(n, 365)
      _ -> nil
    end
  end

  defp parse_optional_days(_), do: nil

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

  @doc """
  Removes other people's email addresses from versions, annotations, and
  manifests before they are shown to an anonymous viewer.
  """
  def redact_for(%User{}, data), do: data
  def redact_for(nil, list) when is_list(list), do: Enum.map(list, &redact_for(nil, &1))
  def redact_for(nil, %DocumentVersion{} = v), do: %{v | created_by: nil}

  def redact_for(nil, %Annotation{} = a),
    do: %{a | author: without_email(a.author), reviewer: without_email(a.reviewer)}

  def redact_for(nil, %{"created_by" => _} = manifest), do: %{manifest | "created_by" => nil}
  def redact_for(nil, other), do: other

  defp without_email(%User{} = user), do: %{user | email: nil}
  defp without_email(other), do: other

  def read_artifact(storage_key) when is_binary(storage_key) do
    Storage.get(storage_key)
  end

  def update_visibility(%Document{} = doc, visibility) do
    doc
    |> Document.visibility_changeset(%{visibility: visibility})
    |> Repo.update()
    |> notify_access_changed(doc)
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
      with {:ok, _} = ok <- Repo.delete(doc) do
        case Storage.delete_prefix("documents/#{doc.id}") do
          :ok -> :ok
          {:error, reason} -> Logger.warning("Files of deleted document #{doc.id} remain: #{inspect(reason)}")
        end

        ok
      end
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

  defp apply_folder_filter(query, folder) when is_binary(folder) and folder != "" do
    trimmed = String.trim(folder)
    from d in query, where: d.folder == ^trimmed
  end

  defp apply_folder_filter(query, _), do: query

  defp apply_template_filter(query, "only"), do: from(d in query, where: d.is_template == true)
  defp apply_template_filter(query, "true"), do: from(d in query, where: d.is_template == true)
  defp apply_template_filter(query, "exclude"), do: from(d in query, where: d.is_template == false)
  defp apply_template_filter(query, _), do: query

  defp apply_search_filter(query, q) when is_binary(q) and q != "" do
    pattern = "%" <> escape_like(String.trim(q)) <> "%"

    matching_version_doc_ids =
      from v in DocumentVersion,
        join: doc in Document,
        on: v.document_id == doc.id and v.version == doc.latest_version,
        where: ilike(v.search_text, ^pattern),
        select: v.document_id

    from d in query,
      where:
        ilike(d.title, ^pattern) or
          ilike(d.subtitle, ^pattern) or
          ilike(d.summary, ^pattern) or
          ilike(d.folder, ^pattern) or
          d.id in subquery(matching_version_doc_ids)
  end

  defp apply_search_filter(query, _), do: query

  defp escape_like(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
