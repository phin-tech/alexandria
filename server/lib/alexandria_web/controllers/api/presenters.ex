defmodule AlexandriaWeb.API.Presenters do
  @moduledoc false

  alias Alexandria.Accounts.{ApiToken, User}
  alias Alexandria.Documents.{Annotation, Document, DocumentAsset, DocumentCollaborator, DocumentVersion}

  def user(%User{} = u) do
    %{
      id: u.id,
      email: u.email,
      name: u.name,
      inserted_at: iso(u.inserted_at)
    }
  end

  def api_token(%ApiToken{} = t) do
    %{
      id: t.id,
      name: t.name,
      token_prefix: t.token_prefix,
      last_used_at: iso(t.last_used_at),
      revoked_at: iso(t.revoked_at),
      inserted_at: iso(t.inserted_at)
    }
  end

  def document(%Document{} = d, role \\ nil) do
    base = %{
      id: d.id,
      slug: d.slug,
      kind: d.kind || "xml",
      owner_id: d.owner_id,
      title: d.title,
      subtitle: d.subtitle,
      summary: d.summary,
      visibility: d.visibility,
      tags: d.tags || [],
      folder: d.folder,
      is_template: d.is_template || false,
      forked_from_id: d.forked_from_id,
      parent_document_id: d.parent_document_id,
      sort_order: d.sort_order || 0,
      latest_version: d.latest_version,
      status: d.status,
      inserted_at: iso(d.inserted_at),
      updated_at: iso(d.updated_at)
    }

    case role do
      nil -> base
      r when is_atom(r) -> Map.put(base, :my_role, Atom.to_string(r))
      r when is_binary(r) -> Map.put(base, :my_role, r)
    end
  end

  def collaborator(%DocumentCollaborator{} = c) do
    user_info =
      case c.user do
        %User{} = u -> %{email: u.email, name: u.name}
        _ -> %{email: nil, name: nil}
      end

    %{
      id: c.id,
      document_id: c.document_id,
      user_id: c.user_id,
      email: user_info.email,
      name: user_info.name,
      role: c.role,
      inserted_at: iso(c.inserted_at),
      updated_at: iso(c.updated_at)
    }
  end

  def annotation(%Annotation{} = a) do
    %{
      id: a.id,
      document_id: a.document_id,
      parent_id: a.parent_id,
      version_number: a.version_number,
      node_id: a.node_id,
      anchor_quote: a.anchor_quote,
      rel_start: a.rel_start,
      rel_end: a.rel_end,
      prefix: a.prefix,
      suffix: a.suffix,
      kind: a.kind,
      status: a.status,
      term: a.term,
      title: a.title,
      body: a.body,
      resolution_term: a.resolution_term,
      resolution_title: a.resolution_title,
      resolution_body: a.resolution_body,
      reviewer_note: a.reviewer_note,
      origin: a.origin || %{},
      author_id: a.author_id,
      author: party(a.author),
      reviewer_id: a.reviewer_id,
      reviewer: party(a.reviewer),
      reviewed_at: iso(a.reviewed_at),
      incorporated_version: a.incorporated_version,
      inserted_at: iso(a.inserted_at),
      updated_at: iso(a.updated_at)
    }
  end

  defp party(%User{} = u), do: %{id: u.id, email: u.email, name: u.name}
  defp party(_), do: nil

  def version(%DocumentVersion{} = v) do
    doc_id = v.document_id
    base = "/api/v1/documents/#{doc_id}/versions/#{v.version}"

    assets =
      case v.assets do
        %Ecto.Association.NotLoaded{} -> []
        list when is_list(list) -> Enum.map(list, &asset(&1, base))
      end

    %{
      id: v.id,
      document_id: doc_id,
      version: v.version,
      title: v.title,
      subtitle: v.subtitle,
      summary: v.summary,
      status: v.status,
      tags: v.tags || [],
      authors: v.authors || [],
      content_sha256: v.content_sha256,
      rendered_sha256: v.rendered_sha256,
      node_count: v.node_count,
      provenance: v.provenance || %{},
      context: v.context || [],
      created_by:
        case v.created_by do
          %User{email: email} -> email
          _ -> nil
        end,
      inserted_at: iso(v.inserted_at),
      links: %{
        source: "#{base}/source",
        rendered: "#{base}/rendered",
        manifest: "#{base}/manifest",
        ast: "#{base}/ast"
      },
      assets: assets
    }
  end

  def asset(%DocumentAsset{} = a, version_base_url) do
    %{
      name: a.name,
      content_type: a.content_type,
      byte_size: a.byte_size,
      sha256: a.sha256,
      url: "#{version_base_url}/assets/#{a.name}"
    }
  end

  def changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.flat_map(fn {field, messages} ->
      Enum.map(messages, fn message ->
        %{code: "invalid_#{field}", message: "#{field} #{message}", path: to_string(field), line: nil}
      end)
    end)
  end

  defp iso(nil), do: nil
  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
end
