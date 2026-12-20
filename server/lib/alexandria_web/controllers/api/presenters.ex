defmodule AlexandriaWeb.API.Presenters do
  @moduledoc false

  alias Alexandria.Accounts.{ApiToken, User}
  alias Alexandria.Documents.{Document, DocumentAsset, DocumentVersion}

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

  def document(%Document{} = d) do
    %{
      id: d.id,
      slug: d.slug,
      owner_id: d.owner_id,
      title: d.title,
      subtitle: d.subtitle,
      summary: d.summary,
      visibility: d.visibility,
      tags: d.tags || [],
      latest_version: d.latest_version,
      status: d.status,
      inserted_at: iso(d.inserted_at),
      updated_at: iso(d.updated_at)
    }
  end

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
