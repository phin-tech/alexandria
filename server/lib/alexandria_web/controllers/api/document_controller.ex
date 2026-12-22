defmodule AlexandriaWeb.API.DocumentController do
  use AlexandriaWeb, :controller

  alias Alexandria.Annotations
  alias Alexandria.Diff
  alias Alexandria.Documents
  alias Alexandria.Export.Docx
  alias Alexandria.Markdown
  alias Alexandria.Publishing
  alias Alexandria.Renderer
  alias Alexandria.Sandbox
  alias Alexandria.XML.{SvgSanitizer, Validator}
  alias AlexandriaWeb.API.Presenters

  plug AlexandriaWeb.Plugs.RateLimit, :diagram when action == :diagram

  @rendered_csp "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' https: http:; frame-ancestors 'self'"

  def index(conn, params) do
    user = conn.assigns[:current_user]
    docs = Documents.list_accessible(user, params)
    roles = Documents.roles_for_documents(user, docs)
    json(conn, %{documents: Enum.map(docs, fn d -> Presenters.document(d, Map.get(roles, d.id)) end)})
  end

  def create(conn, params) do
    user = conn.assigns.current_user
    attrs = normalize_publish_params(params)

    case Publishing.publish_new(user, attrs) do
      {:ok, %{document: doc, version: version, manifest: manifest}} ->
        conn
        |> put_status(:created)
        |> json(%{
          document: Presenters.document(doc, :author),
          version: Presenters.version(version),
          manifest: manifest
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(changeset)})

      {:error, errors} when is_list(errors) ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "validation_failed", errors: errors})

      {:error, {:render_failed, reason}} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{error: "render_failed", message: format_render_error(reason)})

      {:error, reason} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{error: "publish_failed", message: inspect(reason)})
    end
  end

  def show(conn, %{"id" => id}) do
    case Documents.authorize_role(conn.assigns[:current_user], id, :read) do
      {:ok, doc, role} ->
        latest = Documents.redact_for(conn.assigns[:current_user], Documents.get_version(doc, "latest"))

        json(conn, %{
          document: Presenters.document(doc, role),
          latest_version: if(latest, do: Presenters.version(latest), else: nil)
        })

      {:error, :not_found} ->
        not_found(conn, "Document not found")

      {:error, :forbidden} ->
        forbidden(conn)
    end
  end

  def update(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :manage) do
      {:ok, doc, role} ->
        result =
          with {:ok, d} <- maybe_update_visibility(doc, params["visibility"]),
               {:ok, d} <- maybe_update_status(d, params["status"]),
               {:ok, d} <- maybe_update_review_mode(d, params["review_mode"]),
               {:ok, d} <- maybe_update_folder_template_webhook(d, params) do
            {:ok, d}
          end

        case result do
          {:ok, updated} ->
            json(conn, %{document: Presenters.document(updated, role)})

          {:error, cs} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(cs)})
        end

      {:error, :not_found} ->
        not_found(conn, "Document not found")

      {:error, :forbidden} ->
        forbidden(conn)

      {:error, :unauthorized} ->
        unauthorized(conn)
    end
  end

  def delete(conn, %{"id" => id}) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :manage) do
      {:ok, doc, _role} ->
        case Documents.delete_document(user, doc) do
          {:ok, _} -> json(conn, %{deleted: true, id: doc.id})
          {:error, :forbidden} -> forbidden(conn)
          {:error, reason} -> conn |> put_status(:internal_server_error) |> json(%{error: inspect(reason)})
        end

      {:error, :not_found} ->
        not_found(conn, "Document not found")

      {:error, :forbidden} ->
        forbidden(conn)

      {:error, :unauthorized} ->
        unauthorized(conn)
    end
  end

  defp maybe_update_visibility(doc, nil), do: {:ok, doc}
  defp maybe_update_visibility(doc, v), do: Documents.update_visibility(doc, v)

  defp maybe_update_status(doc, nil), do: {:ok, doc}
  defp maybe_update_status(doc, s), do: Documents.update_status(doc, s)

  defp maybe_update_review_mode(doc, nil), do: {:ok, doc}
  defp maybe_update_review_mode(doc, m), do: Documents.update_review_mode(doc, m)

  def diff(conn, %{"id" => id, "version" => to_ver} = params) do
    from_ver = params["from"] || "1"

    case Documents.authorize_read(conn.assigns[:current_user], id) do
      {:ok, doc} ->
        with %{} = old_v <- Documents.get_version(doc, from_ver),
             %{} = new_v <- Documents.get_version(doc, to_ver),
             {:ok, old_src} <- Documents.read_version_source(doc, old_v),
             {:ok, new_src} <- Documents.read_version_source(doc, new_v) do
          d = Diff.diff_texts(old_src, new_src)

          json(conn, %{
            from_version: old_v.version,
            to_version: new_v.version,
            stats: d.stats,
            identical: d.identical,
            meta: Diff.diff_versions_meta(old_v, new_v),
            unified_diff: Diff.to_unified(d, "v#{old_v.version}", "v#{new_v.version}"),
            lines: d.lines
          })
        else
          nil -> not_found(conn, "One or both versions not found")
          {:error, reason} -> conn |> put_status(:internal_server_error) |> json(%{error: inspect(reason)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
    end
  end

  def docx(conn, %{"id" => id, "version" => ver}) do
    case Documents.authorize_read(conn.assigns[:current_user], id) do
      {:ok, doc} ->
        with %{} = version <- Documents.get_version(doc, ver),
             {:ok, ast_json} <- Documents.read_artifact(version.ast_key),
             {:ok, ast} <- Jason.decode(ast_json),
             {:ok, bytes} <- Docx.from_ast(ast) do
          filename = "#{Documents.slugify(doc.slug || doc.title) || "document"}-v#{version.version}.docx"

          conn
          |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
          |> put_resp_content_type("application/vnd.openxmlformats-officedocument.wordprocessingml.document")
          |> send_resp(:ok, bytes)
        else
          nil -> not_found(conn, "Version not found")
          {:error, reason} -> conn |> put_status(:internal_server_error) |> json(%{error: inspect(reason)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
    end
  end

  def backlinks(conn, %{"id" => id}) do
    user = conn.assigns[:current_user]

    case Documents.authorize_read(user, id) do
      {:ok, doc} ->
        links = Documents.find_backlinks(user, doc)
        json(conn, %{backlinks: Enum.map(links, &Presenters.document/1)})

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
    end
  end

  def restore_version(conn, %{"id" => id, "version" => ver}) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :edit) do
      {:ok, doc, role} ->
        case Publishing.restore_version(user, doc, ver) do
          {:ok, %{document: updated, version: new_v, manifest: manifest}} ->
            conn
            |> put_status(:created)
            |> json(%{
              document: Presenters.document(updated, role),
              version: Presenters.version(new_v),
              manifest: manifest
            })

          {:error, :not_found} -> not_found(conn, "Version not found")
          {:error, :forbidden} -> forbidden(conn)
          {:error, reason} -> conn |> put_status(:unprocessable_entity) |> json(%{error: inspect(reason)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
      {:error, :unauthorized} -> unauthorized(conn)
    end
  end

  def fork(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_read(user, id) do
      {:ok, doc} ->
        case Publishing.duplicate_document(user, doc, %{"folder" => params["folder"]}) do
          {:ok, %{document: new_doc, version: v, manifest: manifest}} ->
            conn
            |> put_status(:created)
            |> json(%{
              document: Presenters.document(new_doc, :author),
              version: Presenters.version(v),
              manifest: manifest
            })

          {:error, reason} -> conn |> put_status(:unprocessable_entity) |> json(%{error: inspect(reason)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
    end
  end

  def list_share_links(conn, %{"id" => id}) do
    case Documents.authorize_role(conn.assigns.current_user, id, :manage) do
      {:ok, doc, _role} ->
        links =
          Documents.list_share_links(doc)
          |> Enum.map(fn l ->
            %{
              id: l.id,
              label: l.label,
              expires_at: l.expires_at && DateTime.to_iso8601(l.expires_at),
              inserted_at: l.inserted_at && DateTime.to_iso8601(l.inserted_at)
            }
          end)

        json(conn, %{share_links: links})

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
      {:error, :unauthorized} -> unauthorized(conn)
    end
  end

  def create_share_link(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :manage) do
      {:ok, doc, _role} ->
        case Documents.create_share_link(user, doc, params) do
          {:ok, link, raw_token} ->
            conn
            |> put_status(:created)
            |> json(%{
              share_link: %{
                id: link.id,
                label: link.label,
                url: AlexandriaWeb.Endpoint.url() <> "/s/" <> raw_token,
                embed_url: AlexandriaWeb.Endpoint.url() <> "/embed/s/" <> raw_token,
                token: raw_token,
                expires_at: link.expires_at && DateTime.to_iso8601(link.expires_at)
              }
            })

          {:error, cs} ->
            conn |> put_status(:unprocessable_entity) |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(cs)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
      {:error, :unauthorized} -> unauthorized(conn)
    end
  end

  def revoke_share_link(conn, %{"id" => id, "link_id" => link_id}) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :manage) do
      {:ok, doc, _role} ->
        case Documents.revoke_share_link(user, doc, link_id) do
          :ok -> json(conn, %{revoked: true, id: link_id})
          {:error, :forbidden} -> forbidden(conn)
          {:error, reason} -> conn |> put_status(:unprocessable_entity) |> json(%{error: inspect(reason)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
      {:error, :unauthorized} -> unauthorized(conn)
    end
  end

  defp maybe_update_folder_template_webhook(doc, params) do
    attrs =
      %{}
      |> then(fn m -> if Map.has_key?(params, "folder"), do: Map.put(m, :folder, params["folder"]), else: m end)
      |> then(fn m -> if Map.has_key?(params, "is_template"), do: Map.put(m, :is_template, params["is_template"]), else: m end)
      |> then(fn m -> if Map.has_key?(params, "webhook_url"), do: Map.put(m, :webhook_url, params["webhook_url"]), else: m end)

    if map_size(attrs) == 0, do: {:ok, doc}, else: Documents.update_metadata(doc, attrs)
  end

  def agent_suggest(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :comment) do
      {:ok, doc, _role} ->
        case Alexandria.AI.suggest_edit(user, doc, %{
               quote: params["quote"] || params["anchor_quote"] || "",
               instruction: params["instruction"] || params["prompt"] || ""
             }) do
          {:ok, res} ->
            json(conn, %{
              suggestion: res.body,
              model: res.model,
              source: Atom.to_string(res.source)
            })

          {:error, :not_configured} ->
            conn
            |> put_status(:precondition_required)
            |> json(%{error: "ai_not_configured", message: "Configure BYOK at /settings/ai or set AI_BASE_URL/AI_MODEL env vars."})

          {:error, reason} ->
            conn
            |> put_status(:bad_gateway)
            |> json(%{error: "ai_request_failed", message: inspect(reason)})
        end

      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
      {:error, :unauthorized} -> unauthorized(conn)
    end
  end

  def list_versions(conn, %{"id" => id}) do
    with_readable_document(conn, id, fn doc ->
      versions = Documents.redact_for(conn.assigns[:current_user], Documents.list_versions(doc))
      json(conn, %{versions: Enum.map(versions, &Presenters.version/1)})
    end)
  end

  def create_version(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :edit) do
      {:ok, doc, role} ->
        attrs = normalize_publish_params(params)

        case Publishing.publish_version(user, doc, attrs) do
          {:ok, %{document: updated_doc, version: version, manifest: manifest}} ->
            conn
            |> put_status(:created)
            |> json(%{
              document: Presenters.document(updated_doc, role),
              version: Presenters.version(version),
              manifest: manifest
            })

          {:error, :version_conflict} ->
            conn
            |> put_status(:conflict)
            |> json(%{error: "version_conflict", message: "Another version was published concurrently; retry"})

          {:error, %Ecto.Changeset{} = changeset} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(changeset)})

          {:error, errors} when is_list(errors) ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "validation_failed", errors: errors})

          {:error, {:render_failed, reason}} ->
            conn
            |> put_status(:internal_server_error)
            |> json(%{error: "render_failed", message: format_render_error(reason)})

          {:error, reason} ->
            conn
            |> put_status(:internal_server_error)
            |> json(%{error: "publish_failed", message: inspect(reason)})
        end

      {:error, :not_found} ->
        not_found(conn, "Document not found")

      {:error, :forbidden} ->
        forbidden(conn)

      {:error, :unauthorized} ->
        unauthorized(conn)
    end
  end

  def show_version(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      json(conn, %{version: Presenters.version(Documents.redact_for(conn.assigns[:current_user], version))})
    end)
  end

  def markdown(conn, %{"id" => id} = params) do
    ver = Map.get(params, "version") || "latest"

    with_readable_version(conn, id, ver, fn doc, version ->
      md_headers = [
        {"content-security-policy", "default-src 'none'; frame-ancestors 'none'"},
        {"x-content-type-options", "nosniff"},
        {"referrer-policy", "no-referrer"}
      ]

      cond do
        doc.kind == "html" ->
          conn
          |> put_status(:not_acceptable)
          |> put_resp_content_type("text/plain")
          |> send_resp(:not_acceptable, "Interactive HTML reports do not have a Markdown representation.")

        doc.kind == "markdown" and is_binary(version.markdown_key) ->
          serve_artifact(conn, version.markdown_key, "text/markdown; charset=utf-8", md_headers)

        true ->
          case Documents.read_artifact(version.ast_key) do
            {:ok, ast_json} ->
              case Jason.decode(ast_json) do
                {:ok, ast} ->
                  md = Markdown.from_ast(ast)

                  conn =
                    Enum.reduce(md_headers, conn, fn {k, v}, c -> put_resp_header(c, k, v) end)

                  conn
                  |> put_resp_header("content-type", "text/markdown; charset=utf-8")
                  |> send_resp(:ok, md)

                {:error, reason} ->
                  conn
                  |> put_status(:internal_server_error)
                  |> json(%{error: "corrupt_ast", message: inspect(reason)})
              end

            {:error, :not_found} ->
              not_found(conn, "Artifact not found in storage")

            {:error, reason} ->
              conn
              |> put_status(:internal_server_error)
              |> json(%{error: "storage_error", message: inspect(reason)})
          end
      end
    end)
  end

  def source(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn doc, version ->
      cond do
        doc.kind == "markdown" and is_binary(version.markdown_key) ->
          serve_artifact(conn, version.markdown_key, "text/markdown; charset=utf-8", [
            {"x-content-type-options", "nosniff"}
          ])

        doc.kind == "html" or is_nil(version.xml_key) ->
          serve_html_download(conn, doc, version)

        true ->
          serve_artifact(conn, version.xml_key, "application/xml; charset=utf-8", [
            {"x-content-type-options", "nosniff"}
          ])
      end
    end)
  end

  def rendered(conn, %{"id" => id, "version" => ver} = params) do
    with_readable_version(conn, id, ver, fn doc, version ->
      cond do
        doc.kind == "html" and params["download"] == "1" ->
          serve_html_download(conn, doc, version)

        doc.kind == "html" ->
          # Never execute uploaded HTML on the main app origin; always redirect to the isolated sandbox.
          redirect(conn, external: Sandbox.report_url(doc.id, version.version))

        params["standalone"] == "1" or params["download"] == "1" ->
          serve_standalone_html(conn, doc, version, params["download"] == "1")

        params["reader"] == "1" ->
          render_with_reader_header(conn, doc, version)

        true ->
          serve_artifact(conn, version.rendered_key, "text/html; charset=utf-8", [
            {"content-security-policy", @rendered_csp},
            {"x-content-type-options", "nosniff"},
            {"referrer-policy", "no-referrer"}
          ])
      end
    end)
  end

  defp serve_html_download(conn, doc, version) do
    slug =
      Documents.public_id(doc)
      |> String.replace(~r/[^a-zA-Z0-9_-]/, "-")

    serve_artifact(conn, version.rendered_key, "text/html; charset=utf-8", [
      {"content-security-policy", "default-src 'none'; frame-ancestors 'none'"},
      {"x-content-type-options", "nosniff"},
      {"referrer-policy", "no-referrer"},
      {"content-disposition", ~s(attachment; filename="#{slug}-v#{version.version}.html")}
    ])
  end

  defp serve_standalone_html(conn, doc, version, as_download?) do
    case Documents.read_artifact(version.rendered_key) do
      {:ok, html_bytes} ->
        inlined = inline_local_images(html_bytes, doc, version)

        slug =
          Documents.public_id(doc)
          |> String.replace(~r/[^a-zA-Z0-9_-]/, "-")

        conn =
          conn
          |> put_resp_header(
            "content-security-policy",
            "default-src 'none'; style-src 'unsafe-inline'; img-src data:; frame-ancestors 'self'"
          )
          |> put_resp_header("x-content-type-options", "nosniff")
          |> put_resp_header("referrer-policy", "no-referrer")
          |> put_resp_header("content-type", "text/html; charset=utf-8")

        conn =
          if as_download? do
            put_resp_header(
              conn,
              "content-disposition",
              ~s(attachment; filename="#{slug}-v#{version.version}.html")
            )
          else
            conn
          end

        send_resp(conn, :ok, inlined)

      {:error, :not_found} ->
        not_found(conn, "Rendered snapshot not found")

      {:error, reason} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{error: "storage_error", message: inspect(reason)})
    end
  end

  # Replaces references to Alexandria-hosted image assets with base64 data URIs
  # so exported HTML works completely offline. Never fetches external URLs.
  defp inline_local_images(html, doc, version) do
    pattern =
      ~r<(src=["'])/api/v1/documents/[^/"']+(?:/versions/\d+)?/assets/([a-zA-Z0-9][a-zA-Z0-9._-]{0,120})(["'])>

    Regex.replace(pattern, html, fn full, prefix, name, suffix ->
      if String.contains?(name, "..") do
        full
      else
        case read_local_image(doc, version, name) do
          {:ok, mime, bytes} ->
            prefix <> "data:" <> mime <> ";base64," <> Base.encode64(bytes) <> suffix

          :error ->
            full
        end
      end
    end)
  end

  defp read_local_image(doc, version, name) do
    mime =
      case Path.extname(name) |> String.downcase() do
        ".png" -> "image/png"
        ".jpg" -> "image/jpeg"
        ".jpeg" -> "image/jpeg"
        ".webp" -> "image/webp"
        ".gif" -> "image/gif"
        ".svg" -> "image/svg+xml"
        _ -> nil
      end

    if is_nil(mime) do
      :error
    else
      case Documents.get_asset(version, name) do
        %{storage_key: key} ->
          case Documents.read_artifact(key) do
            {:ok, bytes} -> {:ok, mime, bytes}
            _ -> :error
          end

        nil ->
          case Documents.read_artifact("documents/#{doc.id}/assets/#{name}") do
            {:ok, bytes} -> {:ok, mime, bytes}
            _ -> :error
          end
      end
    end
  end

  defp render_with_reader_header(conn, doc, version) do
    with {:ok, ast_json} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(ast_json),
         {:ok, manifest_json} <- Documents.read_artifact(version.manifest_key),
         {:ok, manifest} <- Jason.decode(manifest_json) do
      pub_id = Documents.public_id(doc)
      asset_base_url = "/api/v1/documents/#{doc.id}/versions/#{version.version}/assets/"
      prov = version.provenance || %{}
      prov_label = prov["agent"] || prov["harness"]

      reader_header = %{
        "back_url" => "/documents/#{pub_id}",
        "annotations_url" => "/documents/#{pub_id}#annotations",
        "version" => version.version,
        "visibility" => doc.visibility,
        "status" => version.status,
        "annotations_count" => Annotations.count_open(doc),
        "provenance_label" => prov_label
      }

      inline_annotations =
        doc
        |> Annotations.list(%{})
        |> then(&Documents.redact_for(conn.assigns[:current_user], &1))
        |> Enum.reject(&(&1.status == "rejected" or not is_nil(&1.parent_id)))
        |> Enum.map(fn ann ->
          origin = ann.origin || %{}

          %{
            "id" => ann.id,
            "node_id" => ann.node_id,
            "kind" => ann.kind,
            "status" => ann.status,
            "term" => ann.resolution_term || ann.term,
            "title" => ann.resolution_title || ann.title,
            "body" => ann.resolution_body || ann.body,
            "anchor_quote" => ann.anchor_quote,
            "author_label" => Annotations.author_label(ann),
            "origin_label" => if(origin["agent"], do: nil, else: origin["harness"]),
            "incorporated_version" => ann.incorporated_version,
            "created_at" => if(ann.inserted_at, do: DateTime.to_iso8601(ann.inserted_at), else: nil)
          }
        end)

      global_glossary =
        doc
        |> Alexandria.Glossary.approved_for_document()
        |> Alexandria.Glossary.to_renderer_entries()

      case Renderer.render(ast, manifest,
             asset_base_url: asset_base_url,
             interactive: false,
             reader_header: reader_header,
             annotations: inline_annotations,
             global_glossary: global_glossary
           ) do
        {:ok, html} ->
          conn
          |> put_resp_header("content-security-policy", @rendered_csp)
          |> put_resp_header("x-content-type-options", "nosniff")
          |> put_resp_header("referrer-policy", "no-referrer")
          |> put_resp_header("content-type", "text/html; charset=utf-8")
          |> send_resp(:ok, html)

        {:error, reason} ->
          conn
          |> put_status(:internal_server_error)
          |> json(%{error: "render_failed", message: format_render_error(reason)})
      end
    else
      {:error, :not_found} ->
        not_found(conn, "Artifact not found in storage")

      {:error, reason} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{error: "render_failed", message: inspect(reason)})
    end
  end

  def manifest(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      with {:ok, raw} <- Documents.read_artifact(version.manifest_key),
           {:ok, manifest} <- Jason.decode(raw) do
        conn
        |> put_resp_header("x-content-type-options", "nosniff")
        |> json(Documents.redact_for(conn.assigns[:current_user], manifest))
      else
        {:error, :not_found} ->
          not_found(conn, "Artifact not found in storage")

        {:error, reason} ->
          conn
          |> put_status(:internal_server_error)
          |> json(%{error: "storage_error", message: inspect(reason)})
      end
    end)
  end

  def ast(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      serve_artifact(conn, version.ast_key, "application/json; charset=utf-8", [
        {"x-content-type-options", "nosniff"}
      ])
    end)
  end

  def diagram(conn, %{"id" => id, "version" => ver, "node_id" => node_id}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      with {:ok, ast_json} <- Documents.read_artifact(version.ast_key),
           {:ok, ast} <- Jason.decode(ast_json),
           %{"diagram" => %{"format" => "mermaid", "content" => source}} <- find_figure(ast["sections"] || [], node_id),
           {:ok, svg} <- Alexandria.Renderer.NodeAdapter.render_mermaid(source) do
        conn
        |> put_resp_header("content-security-policy", "default-src 'none'; style-src 'unsafe-inline'")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("cache-control", "no-cache")
        |> put_resp_header("content-type", "image/svg+xml; charset=utf-8")
        |> send_resp(:ok, svg)
      else
        nil -> not_found(conn, "Diagram not found")
        _ -> conn |> put_status(:unprocessable_entity) |> json(%{error: "diagram_render_failed"})
      end
    end)
  end

  defp find_figure(blocks, target_id) when is_list(blocks) do
    Enum.find_value(blocks, fn
      %{"type" => "figure", "id" => ^target_id} = fig -> fig
      %{"type" => "section", "children" => children} -> find_figure(children, target_id)
      _ -> nil
    end)
  end

  defp find_figure(_, _), do: nil

  @doc """
  Serves an image of the latest version to someone holding a share link, who has
  no access to the `/api/v1` asset URLs of a private document.
  """
  def shared_asset(conn, %{"token" => token, "name" => name_parts}) do
    name = Enum.join(name_parts, "/")

    with true <- Validator.safe_asset_path?(name),
         {:ok, doc, _link} <- Documents.verify_share_token(token),
         %{} = version <- Documents.get_version(doc, "latest") do
      send_version_asset(conn, doc, version, name)
    else
      _ -> not_found(conn, "Asset not found")
    end
  end

  def asset(conn, %{"id" => id, "version" => ver, "name" => name_parts}) do
    asset_name = name_parts |> List.wrap() |> Enum.join("/")

    if not Validator.safe_asset_path?(asset_name) do
      conn
      |> put_status(:bad_request)
      |> json(%{error: "invalid_asset_path", message: "Invalid asset path"})
    else
      with_readable_version(conn, id, ver, fn doc, version ->
        send_version_asset(conn, doc, version, asset_name)
      end)
    end
  end

  defp send_version_asset(conn, doc, version, name) do
    case Documents.get_asset(version, name) do
      nil -> serve_doc_upload(conn, doc, name)
      asset -> serve_artifact(conn, asset.storage_key, asset.content_type, asset_headers(asset.content_type))
    end
  end

  defp asset_headers("image/svg+xml"),
    do: [{"x-content-type-options", "nosniff"}, {"content-security-policy", "default-src 'none'"}]

  defp asset_headers(_),
    do: [{"x-content-type-options", "nosniff"}]

  @allowed_image_types %{
    "image/png" => "png",
    "image/jpeg" => "jpg",
    "image/webp" => "webp",
    "image/gif" => "gif"
  }
  @max_upload_bytes 10 * 1024 * 1024
  @safe_upload_name ~r/^[a-zA-Z0-9][a-zA-Z0-9._-]{0,120}$/

  def upload_asset(conn, %{"id" => id} = params) do
    case Documents.authorize_role(conn.assigns[:current_user], id, :edit) do
      {:ok, doc, _role} ->
        case Map.get(params, "file") do
          %Plug.Upload{path: path, content_type: ct, filename: filename} ->
            handle_image_upload(conn, doc, path, ct, filename)

          _ ->
            conn
            |> put_status(:bad_request)
            |> json(%{error: "missing_file", message: "Expected multipart file field"})
        end

      {:error, :not_found} ->
        not_found(conn, "Document not found")

      {:error, :forbidden} ->
        forbidden(conn)

      {:error, :unauthorized} ->
        unauthorized(conn)
    end
  end

  def doc_asset(conn, %{"id" => id, "name" => name}) do
    if not Regex.match?(@safe_upload_name, name) or String.contains?(name, "..") do
      conn
      |> put_status(:bad_request)
      |> json(%{error: "invalid_asset_path", message: "Invalid asset name"})
    else
      with_readable_document(conn, id, fn doc ->
        case Documents.get_version(doc, "latest") do
          nil ->
            serve_doc_upload(conn, doc, name)

          version ->
            case Documents.get_asset(version, name) do
              nil ->
                serve_doc_upload(conn, doc, name)

              asset ->
                serve_artifact(conn, asset.storage_key, asset.content_type, asset_headers(asset.content_type))
            end
        end
      end)
    end
  end

  defp handle_image_upload(conn, doc, path, content_type, filename) do
    lower_name = String.downcase(filename || "")

    cond do
      String.ends_with?(lower_name, ".excalidraw") ->
        bytes = File.read!(path)

        case SvgSanitizer.excalidraw_to_svg(bytes) do
          {:ok, svg} ->
            store_uploaded_asset(conn, doc, svg, "svg", "image/svg+xml")

          {:error, reason} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "invalid_excalidraw", message: "Could not convert Excalidraw file: #{reason}"})
        end

      content_type == "image/svg+xml" or String.ends_with?(lower_name, ".svg") ->
        bytes = File.read!(path)

        case SvgSanitizer.sanitize_svg(bytes) do
          {:ok, clean_svg} ->
            store_uploaded_asset(conn, doc, clean_svg, "svg", "image/svg+xml")

          {:error, reason} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "invalid_svg", message: "SVG rejected: #{reason}"})
        end

      ext = Map.get(@allowed_image_types, content_type) ->
        bytes = File.read!(path)

        if byte_size(bytes) > @max_upload_bytes do
          conn
          |> put_status(:request_entity_too_large)
          |> json(%{error: "file_too_large", message: "Images must be 10 MiB or smaller"})
        else
          store_uploaded_asset(conn, doc, bytes, ext, content_type)
        end

      true ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          error: "unsupported_media_type",
          message: "Only PNG, JPEG, WebP, GIF, SVG, and .excalidraw files are allowed"
        })
    end
  end

  defp store_uploaded_asset(conn, doc, bytes, ext, content_type) do
    name = "img-#{Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)}.#{ext}"
    storage_key = "documents/#{doc.id}/assets/#{name}"

    case Alexandria.Storage.put(storage_key, bytes) do
      :ok ->
        pub_id = Documents.public_id(doc)

        conn
        |> put_status(:created)
        |> json(%{
          name: name,
          content_type: content_type,
          byte_size: byte_size(bytes),
          url: "/api/v1/documents/#{pub_id}/assets/#{name}"
        })

      {:error, reason} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{error: "storage_error", message: inspect(reason)})
    end
  end

  defp serve_doc_upload(conn, doc, name) do
    if not Regex.match?(@safe_upload_name, name) or String.contains?(name, "..") do
      not_found(conn, "Asset not found")
    else
      content_type =
        case Path.extname(name) |> String.downcase() do
          ".png" -> "image/png"
          ".jpg" -> "image/jpeg"
          ".jpeg" -> "image/jpeg"
          ".webp" -> "image/webp"
          ".gif" -> "image/gif"
          ".svg" -> "image/svg+xml"
          _ -> "application/octet-stream"
        end

      storage_key = "documents/#{doc.id}/assets/#{name}"

      serve_artifact(conn, storage_key, content_type, [
        {"x-content-type-options", "nosniff"},
        {"content-security-policy", "default-src 'none'"},
        {"cache-control", "private, max-age=3600"}
      ])
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp with_readable_document(conn, id, fun) do
    case Documents.authorize_read(conn.assigns[:current_user], id) do
      {:ok, doc} -> fun.(doc)
      {:error, :not_found} -> not_found(conn, "Document not found")
      {:error, :forbidden} -> forbidden(conn)
    end
  end

  defp with_readable_version(conn, id, ver, fun) do
    with_readable_document(conn, id, fn doc ->
      case Documents.get_version(doc, ver) do
        nil -> not_found(conn, "Version not found")
        version -> fun.(doc, version)
      end
    end)
  end

  defp serve_artifact(conn, storage_key, content_type, headers) do
    case Documents.read_artifact(storage_key) do
      {:ok, bytes} ->
        conn =
          Enum.reduce(headers, conn, fn {k, v}, c ->
            put_resp_header(c, k, v)
          end)

        conn
        |> put_resp_header("content-type", content_type)
        |> send_resp(:ok, bytes)

      {:error, :not_found} ->
        not_found(conn, "Artifact not found in storage")

      {:error, reason} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{error: "storage_error", message: inspect(reason)})
    end
  end

  defp normalize_publish_params(params) do
    xml =
      case params["xml"] do
        %Plug.Upload{path: path} -> File.read!(path)
        str when is_binary(str) -> str
        other -> other
      end

    html =
      case params["html"] do
        %Plug.Upload{path: path} -> File.read!(path)
        str when is_binary(str) -> str
        other -> other
      end

    markdown =
      case params["markdown"] do
        %Plug.Upload{path: path} -> File.read!(path)
        str when is_binary(str) -> str
        other -> other
      end

    assets =
      case params["assets"] do
        %Plug.Upload{} = u -> [u]
        list when is_list(list) -> list
        nil -> []
        _ -> params["assets"]
      end

    kind =
      cond do
        params["kind"] in ["xml", "html", "markdown"] -> params["kind"]
        is_binary(html) and html != "" -> "html"
        is_binary(markdown) and markdown != "" -> "markdown"
        true -> "xml"
      end

    %{
      "kind" => kind,
      "xml" => xml,
      "html" => html,
      "markdown" => markdown,
      "title" => params["title"],
      "subtitle" => params["subtitle"],
      "summary" => params["summary"],
      "tags" => params["tags"],
      "authors" => params["authors"],
      "status" => params["status"],
      "visibility" => params["visibility"] || "private",
      "slug" => params["slug"],
      "provenance" => params["provenance"],
      "context" => params["context"],
      "assets" => assets
    }
  end

  defp format_render_error({:renderer_exit, status, stderr}),
    do: "Renderer exited with status #{status}: #{stderr}"

  defp format_render_error(reason), do: inspect(reason)

  defp not_found(conn, msg) do
    conn |> put_status(:not_found) |> json(%{error: "not_found", message: msg})
  end

  defp forbidden(conn) do
    conn |> put_status(:forbidden) |> json(%{error: "forbidden", message: "Access denied"})
  end

  defp unauthorized(conn) do
    conn |> put_status(:unauthorized) |> json(%{error: "unauthorized", message: "Authentication required"})
  end
end
