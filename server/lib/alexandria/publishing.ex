defmodule Alexandria.Publishing do
  @moduledoc """
  Orchestrates validation, normalization, manifest generation, static HTML
  rendering, object storage persistence, and immutable version creation.
  """

  import Ecto.Query

  alias Alexandria.Accounts.User
  alias Alexandria.Annotations
  alias Alexandria.Documents
  alias Alexandria.Documents.{Annotation, Document, DocumentAsset, DocumentVersion}
  alias Alexandria.Markdown
  alias Alexandria.Notifications
  alias Alexandria.Renderer
  alias Alexandria.Repo
  alias Alexandria.Storage
  alias Alexandria.XML.{Incorporator, SvgSanitizer, Validator}
  alias Alexandria.YDoc

  @max_asset_bytes 10 * 1024 * 1024
  @max_html_bytes 25 * 1024 * 1024
  @allowed_content_types ~w(
    image/png
    image/jpeg
    image/webp
    image/gif
    image/svg+xml
    text/plain
    text/csv
    text/markdown
    application/json
    application/pdf
  )
  @allowed_provenance_keys ~w(agent model harness session_ref source_commit notes)
  @allowed_context_kinds ~w(decision constraint source assumption note)

  def validate_xml(xml), do: Validator.validate(xml)
  def validate_markdown(markdown, opts \\ []), do: Markdown.validate(markdown, opts)

  @doc """
  Restores an older immutable version by republishing its source as a new
  immutable version `vN+1` (preserving complete audit history).
  """
  def restore_version(%User{} = user, %Document{} = doc, target_version_num) do
    if not Documents.can_edit?(user, doc) do
      {:error, :forbidden}
    else
      case Documents.get_version(doc, target_version_num) do
        nil ->
          {:error, :not_found}

        target_v ->
          with {:ok, source} <- Documents.read_version_source(doc, target_v),
               {:ok, assets} <- carried_assets(target_v) do
            prov = %{"notes" => "Restored from v#{target_v.version}"}

            attrs =
              case doc.kind do
                "html" -> %{"kind" => "html", "html" => source, "title" => target_v.title, "provenance" => prov}
                "markdown" -> %{"kind" => "markdown", "markdown" => source, "title" => target_v.title, "provenance" => prov}
                _ -> %{"kind" => "xml", "xml" => source, "provenance" => prov}
              end
              |> Map.put("assets", assets)

            case publish_version(user, doc, attrs) do
              {:ok, %{document: updated_doc, version: new_v}} = ok ->
                Notifications.notify_document_event(
                  updated_doc,
                  user,
                  "restored",
                  "Restored v#{target_v.version} as v#{new_v.version}",
                  nil,
                  href: "/documents/#{Documents.public_id(updated_doc)}"
                )

                ok

              err ->
                err
            end
          end
      end
    end
  end

  @doc """
  Duplicates / forks (or instantiates a template from) `source_doc` into a
  brand-new private document owned by `user`, recording `forked_from_id`.
  """
  def duplicate_document(%User{} = user, %Document{} = source_doc, opts \\ %{}) do
    if not Documents.can_read?(user, source_doc) do
      {:error, :forbidden}
    else
      case Documents.get_version(source_doc, "latest") do
        nil ->
          {:error, :not_found}

        v ->
          with {:ok, source} <- Documents.read_version_source(source_doc, v),
               {:ok, version_assets} <- carried_assets(v) do
            assets = version_assets ++ referenced_uploads(source_doc, v, version_assets)
            prov = %{"notes" => "Duplicated from #{Documents.public_id(source_doc)} v#{v.version}"}

            attrs =
              case source_doc.kind do
                "html" -> %{"kind" => "html", "html" => source, "visibility" => "private", "provenance" => prov}
                "markdown" -> %{"kind" => "markdown", "markdown" => source, "visibility" => "private", "provenance" => prov}
                _ -> %{"kind" => "xml", "xml" => source, "visibility" => "private", "provenance" => prov}
              end
              |> Map.put("assets", assets)

            case publish_new(user, attrs) do
              {:ok, %{document: new_doc} = result} ->
                folder = opts["folder"] || opts[:folder] || source_doc.folder

                updated =
                  new_doc
                  |> Ecto.Changeset.change(%{forked_from_id: source_doc.id, folder: folder})
                  |> Repo.update!()

                {:ok, %{result | document: updated}}

              err ->
                err
            end
          end
      end
    end
  end

  @doc """
  Publishes a brand-new document (creates version 1).
  Supports semantic XML (`kind: "xml"`, default), GitHub Flavored Markdown /
  CommonMark (`kind: "markdown"`), and self-contained interactive HTML reports
  (`kind: "html"`).
  """
  def publish_new(%User{} = user, attrs) when is_map(attrs) do
    kind = Map.get(attrs, "kind") || Map.get(attrs, :kind)
    html = Map.get(attrs, "html") || Map.get(attrs, :html)
    markdown = Map.get(attrs, "markdown") || Map.get(attrs, :markdown)

    cond do
      kind == "html" or (is_binary(html) and html != "") ->
        publish_new_html(user, attrs)

      kind == "markdown" or (is_binary(markdown) and markdown != "") ->
        publish_new_markdown(user, attrs)

      true ->
        publish_new_xml(user, attrs)
    end
  end

  @doc """
  Publishes a brand-new GitHub Flavored Markdown / CommonMark document (version 1).
  Parses Markdown into normalized Alexandria AST v1.0, renders through the
  controlled Svelte 5 SSR pipeline (zero author JS), and stores the original
  `source.md` alongside AST, manifest, and rendered HTML.
  """
  def publish_new_markdown(%User{} = user, attrs) when is_map(attrs) do
    markdown = Map.get(attrs, "markdown") || Map.get(attrs, :markdown)
    visibility = Map.get(attrs, "visibility") || Map.get(attrs, :visibility) || "private"
    explicit_slug = blank_to_nil(Map.get(attrs, "slug") || Map.get(attrs, :slug))
    raw_provenance = Map.get(attrs, "provenance") || Map.get(attrs, :provenance)
    raw_context = Map.get(attrs, "context") || Map.get(attrs, :context)
    raw_assets = Map.get(attrs, "assets") || Map.get(attrs, :assets) || []

    with {:ok, validated} <- Markdown.validate(markdown, attrs),
         :ok <- validate_visibility(visibility),
         {:ok, provenance} <- normalize_provenance(raw_provenance),
         {:ok, context} <- normalize_context(raw_context),
         {:ok, assets} <- normalize_assets(raw_assets) do
      doc_id = Ecto.UUID.generate()
      version_id = Ecto.UUID.generate()
      version_num = 1
      now = DateTime.utc_now()
      slug = explicit_slug || blank_to_nil(validated[:slug])

      with {:ok, artifacts} <-
             build_and_store_markdown_artifacts(
               doc_id,
               version_num,
               markdown,
               validated,
               visibility,
               provenance,
               context,
               assets,
               user,
               now
             ) do
        persist_new_document(doc_id, version_id, user, slug, "markdown", visibility, validated, artifacts, provenance, context, assets, now)
      end
    end
  end

  defp publish_new_xml(%User{} = user, attrs) do
    xml = Map.get(attrs, "xml") || Map.get(attrs, :xml)
    visibility = Map.get(attrs, "visibility") || Map.get(attrs, :visibility) || "private"
    slug = blank_to_nil(Map.get(attrs, "slug") || Map.get(attrs, :slug))
    raw_provenance = Map.get(attrs, "provenance") || Map.get(attrs, :provenance)
    raw_context = Map.get(attrs, "context") || Map.get(attrs, :context)
    raw_assets = Map.get(attrs, "assets") || Map.get(attrs, :assets) || []

    with {:ok, validated} <- Validator.validate(xml),
         :ok <- validate_visibility(visibility),
         {:ok, provenance} <- normalize_provenance(raw_provenance),
         {:ok, context} <- normalize_context(raw_context),
         {:ok, assets} <- normalize_assets(raw_assets) do
      doc_id = Ecto.UUID.generate()
      version_id = Ecto.UUID.generate()
      version_num = 1
      now = DateTime.utc_now()

      with {:ok, artifacts} <-
             build_and_store_artifacts(
               doc_id,
               version_num,
               xml,
               validated,
               visibility,
               provenance,
               context,
               assets,
               user,
               now
             ) do
        persist_new_document(doc_id, version_id, user, slug, "xml", visibility, validated, artifacts, provenance, context, assets, now)
      end
    end
  end

  @doc """
  Publishes a brand-new interactive self-contained HTML report (version 1).
  Rendered exclusively in an isolated sandbox origin with `sandbox="allow-scripts"`.
  """
  def publish_new_html(%User{} = user, attrs) when is_map(attrs) do
    html = Map.get(attrs, "html") || Map.get(attrs, :html)
    visibility = Map.get(attrs, "visibility") || Map.get(attrs, :visibility) || "private"
    slug = blank_to_nil(Map.get(attrs, "slug") || Map.get(attrs, :slug))
    raw_provenance = Map.get(attrs, "provenance") || Map.get(attrs, :provenance)
    raw_context = Map.get(attrs, "context") || Map.get(attrs, :context)

    with {:ok, html_bytes} <- validate_html_payload(html),
         :ok <- validate_visibility(visibility),
         {:ok, provenance} <- normalize_provenance(raw_provenance),
         {:ok, context} <- normalize_context(raw_context) do
      doc_id = Ecto.UUID.generate()
      version_id = Ecto.UUID.generate()
      version_num = 1
      now = DateTime.utc_now()
      validated = build_html_validated(doc_id, html_bytes, attrs, slug)

      with {:ok, artifacts} <-
             build_and_store_html_artifacts(
               doc_id,
               version_num,
               html_bytes,
               validated,
               visibility,
               provenance,
               context,
               user,
               now
             ) do
        persist_new_document(doc_id, version_id, user, slug, "html", visibility, validated, artifacts, provenance, context, [], now)
      end
    end
  end

  @doc """
  Publishes a new immutable version of an existing document.
  """
  def publish_version(%User{} = user, %Document{} = doc, attrs) when is_map(attrs) do
    user |> create_version(doc, attrs) |> announce()
  end

  # Tells open pages about a new version, so editors can compare their draft.
  defp announce({:ok, %{document: doc}} = result) do
    Phoenix.PubSub.broadcast(Alexandria.PubSub, YDoc.topic(doc), {:version_published, doc.id})
    result
  end

  defp announce(error), do: error

  defp create_version(user, doc, attrs) do
    if not Documents.can_edit?(user, doc) do
      {:error, :forbidden}
    else
      case doc.kind do
        "html" -> do_publish_html_version(user, doc, attrs)
        "markdown" -> do_publish_markdown_version(user, doc, attrs)
        _ -> do_publish_version(user, doc, attrs, [])
      end
    end
  end

  @doc """
  Incorporates eligible accepted/revised proposals (`definition`, `footnote`, `revision`)
  into the latest version XML, re-validates, renders a new immutable version `N+1`, and
  stamps `incorporated_version: N+1` on those proposals inside the version transaction.
  """
  def incorporate_proposals(%User{} = user, %Document{} = doc, opts \\ %{}) do
    opts = if is_map(opts), do: opts, else: %{}

    cond do
      not Documents.can_edit?(user, doc) ->
        {:error, :forbidden}

      doc.kind != "xml" ->
        {:error, :unsupported_kind}

      true ->
        annotation_ids = Map.get(opts, "annotation_ids") || Map.get(opts, :annotation_ids)
        extra_provenance = Map.get(opts, "provenance") || Map.get(opts, :provenance)

        proposals = Annotations.list_incorporatable(doc, annotation_ids)

        if proposals == [] do
          {:error, :no_proposals}
        else
          case Documents.get_version(doc, "latest") do
            nil ->
              {:error, :no_version}

            latest_version ->
              with {:ok, xml} <- Documents.read_artifact(latest_version.xml_key),
                   {:ok, updated_xml, applied} <- Incorporator.apply_proposals(xml, proposals),
                   {:ok, assets} <- carried_assets(latest_version) do
                if applied == [] do
                  {:error, :no_proposals}
                else
                  provenance =
                    case extra_provenance do
                      p when is_map(p) and map_size(p) > 0 -> p
                      _ -> %{"notes" => "Incorporated #{length(applied)} accepted proposal(s) from v#{latest_version.version}"}
                    end

                  proposal_context =
                    Enum.map(proposals, fn p ->
                      label_kind = String.capitalize(p.kind)
                      term_part = if p.resolution_term || p.term, do: ": #{p.resolution_term || p.term}", else: ""
                      body_text = p.resolution_body || p.body || ""

                      %{
                        "label" => "Incorporated #{label_kind}#{term_part} (anchor #{p.node_id})",
                        "kind" => "note",
                        "content" => String.slice(body_text, 0, 500)
                      }
                    end)

                  merged_context = (latest_version.context || []) ++ proposal_context

                  attrs = %{
                    "xml" => updated_xml,
                    "provenance" => provenance,
                    "context" => merged_context,
                    "assets" => assets
                  }

                  applied_ids = Enum.map(applied, & &1.proposal_id)

                  case user |> do_publish_version(doc, attrs, applied_ids) |> announce() do
                    {:ok, result} ->
                      {:ok, Map.put(result, :incorporated, applied)}

                    err ->
                      err
                  end
                end
              end
          end
        end
    end
  end

  @doc """
  Publishes the collaborative editor's draft, which is always submitted as
  semantic XML, as a new version in the document's own format. Assets of the
  current version are carried over because the editor does not resend them.

  Returns `{:error, :stale_draft}` if a version the draft does not contain was
  published in the meantime, unless `opts[:overwrite]` is true.
  """
  def publish_draft(%User{} = user, %Document{} = doc, xml, attrs \\ %{}, opts \\ []) do
    with true <- Documents.can_edit?(user, doc) || {:error, :forbidden},
         {:ok, draft} <- YDoc.draft_status(doc),
         true <- not draft.stale? or opts[:overwrite] == true or {:error, :stale_draft},
         {:ok, assets} <- latest_assets(doc),
         {:ok, source} <- draft_source(doc.kind, xml) do
      result = create_version(user, doc, attrs |> Map.merge(source) |> Map.put("assets", assets))

      with {:ok, %{version: version}} <- result do
        YDoc.mark_published(doc, version.version)
      end

      announce(result)
    end
  end

  defp latest_assets(doc) do
    case Documents.get_version(doc, "latest") do
      nil -> {:ok, []}
      version -> carried_assets(version)
    end
  end

  defp draft_source("xml", xml), do: {:ok, %{"xml" => xml}}

  defp draft_source("markdown", xml) do
    with {:ok, %{ast: ast}} <- Validator.validate(xml) do
      {:ok, %{"markdown" => Markdown.to_source(ast)}}
    end
  end

  defp draft_source(_kind, _xml), do: {:error, :unsupported_kind}

  defp do_publish_version(user, doc, attrs, incorporated_ids) do
    xml = Map.get(attrs, "xml") || Map.get(attrs, :xml)
    raw_provenance = Map.get(attrs, "provenance") || Map.get(attrs, :provenance)
    raw_context = Map.get(attrs, "context") || Map.get(attrs, :context)
    raw_assets = Map.get(attrs, "assets") || Map.get(attrs, :assets) || []

    with {:ok, validated} <- Validator.validate(xml),
         {:ok, provenance} <- normalize_provenance(raw_provenance),
         {:ok, context} <- normalize_context(raw_context),
         {:ok, assets} <- normalize_assets(raw_assets) do
      now = DateTime.utc_now()
      version_id = Ecto.UUID.generate()
      version_num = doc.latest_version + 1

      with {:ok, artifacts} <-
             build_and_store_artifacts(
               doc.id,
               version_num,
               xml,
               validated,
               doc.visibility,
               provenance,
               context,
               assets,
               user,
               now
             ) do
        persist_new_version(
          doc,
          version_id,
          version_num,
          user,
          validated,
          artifacts,
          provenance,
          context,
          assets,
          now,
          incorporated_ids
        )
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Artifact building, rendering & object storage
  # ---------------------------------------------------------------------------

  defp build_and_store_artifacts(doc_id, version_num, xml, validated, visibility, provenance, context, assets, user, now) do
    ast = validated.ast
    node_count = validated.node_count
    content_sha256 = validated.content_sha256
    summary_text = validated.summary_text
    meta = ast["meta"] || %{}
    status = meta["status"] || "published"
    tags = meta["tags"] || []
    authors = meta["authors"] || []
    created_iso = DateTime.to_iso8601(now)
    asset_base_url = "/api/v1/documents/#{doc_id}/versions/#{version_num}/assets/"

    asset_entries =
      Enum.map(assets, fn a ->
        %{
          "name" => a.name,
          "content_type" => a.content_type,
          "byte_size" => a.byte_size,
          "sha256" => a.sha256,
          "url" => asset_base_url <> a.name
        }
      end)

    base_manifest = %{
      "manifest_version" => "1.0",
      "schema_version" => "1.0",
      "document_id" => doc_id,
      "version" => version_num,
      "title" => ast["title"],
      "subtitle" => ast["subtitle"],
      "summary" => summary_text,
      "visibility" => visibility,
      "tags" => tags,
      "authors" => authors,
      "status" => status,
      "content_sha256" => content_sha256,
      "rendered_sha256" => nil,
      "node_count" => node_count,
      "created_at" => created_iso,
      "created_by" => user.email,
      "provenance" => provenance,
      "context" => context,
      "assets" => asset_entries
    }

    with {:ok, rendered_html} <-
           render_html(ast, base_manifest, asset_base_url: asset_base_url, interactive: false),
         rendered_sha256 = sha256_hex(rendered_html),
         manifest = Map.put(base_manifest, "rendered_sha256", rendered_sha256),
         {:ok, ast_json} <- Jason.encode(ast, pretty: true),
         {:ok, manifest_json} <- Jason.encode(manifest, pretty: true) do
      prefix = artifact_prefix(doc_id, version_num)
      xml_key = "#{prefix}/source.xml"
      ast_key = "#{prefix}/ast.json"
      manifest_key = "#{prefix}/manifest.json"
      rendered_key = "#{prefix}/rendered.html"

      with :ok <- Storage.put(xml_key, xml, content_type: "application/xml"),
           :ok <- Storage.put(ast_key, ast_json, content_type: "application/json"),
           :ok <- Storage.put(manifest_key, manifest_json, content_type: "application/json"),
           :ok <- Storage.put(rendered_key, rendered_html, content_type: "text/html"),
           {:ok, stored_assets} <- store_assets(prefix, assets) do
        {:ok,
         %{
           version: version_num,
           status: status,
           tags: tags,
           authors: authors,
           rendered_sha256: rendered_sha256,
           xml_key: xml_key,
           markdown_key: nil,
           ast_key: ast_key,
           manifest_key: manifest_key,
           rendered_key: rendered_key,
           manifest: manifest,
           stored_assets: stored_assets
         }}
      end
    end
  end

  defp do_publish_markdown_version(user, doc, attrs) do
    markdown = Map.get(attrs, "markdown") || Map.get(attrs, :markdown)
    raw_provenance = Map.get(attrs, "provenance") || Map.get(attrs, :provenance)
    raw_context = Map.get(attrs, "context") || Map.get(attrs, :context)
    raw_assets = Map.get(attrs, "assets") || Map.get(attrs, :assets) || []

    with {:ok, validated} <- Markdown.validate(markdown, attrs),
         {:ok, provenance} <- normalize_provenance(raw_provenance),
         {:ok, context} <- normalize_context(raw_context),
         {:ok, assets} <- normalize_assets(raw_assets) do
      now = DateTime.utc_now()
      version_id = Ecto.UUID.generate()
      version_num = doc.latest_version + 1

      with {:ok, artifacts} <-
             build_and_store_markdown_artifacts(
               doc.id,
               version_num,
               markdown,
               validated,
               doc.visibility,
               provenance,
               context,
               assets,
               user,
               now
             ) do
        persist_new_version(
          doc,
          version_id,
          version_num,
          user,
          validated,
          artifacts,
          provenance,
          context,
          assets,
          now,
          []
        )
      end
    end
  end

  defp build_and_store_markdown_artifacts(doc_id, version_num, markdown, validated, visibility, provenance, context, assets, user, now) do
    ast = validated.ast
    node_count = validated.node_count
    content_sha256 = validated.content_sha256
    summary_text = validated.summary_text
    meta = ast["meta"] || %{}
    status = meta["status"] || "published"
    tags = meta["tags"] || []
    authors = meta["authors"] || []
    created_iso = DateTime.to_iso8601(now)
    asset_base_url = "/api/v1/documents/#{doc_id}/versions/#{version_num}/assets/"

    asset_entries =
      Enum.map(assets, fn a ->
        %{
          "name" => a.name,
          "content_type" => a.content_type,
          "byte_size" => a.byte_size,
          "sha256" => a.sha256,
          "url" => asset_base_url <> a.name
        }
      end)

    base_manifest = %{
      "manifest_version" => "1.0",
      "schema_version" => "1.0",
      "format" => "markdown",
      "document_id" => doc_id,
      "version" => version_num,
      "title" => ast["title"],
      "subtitle" => ast["subtitle"],
      "summary" => summary_text,
      "visibility" => visibility,
      "tags" => tags,
      "authors" => authors,
      "status" => status,
      "content_sha256" => content_sha256,
      "rendered_sha256" => nil,
      "node_count" => node_count,
      "created_at" => created_iso,
      "created_by" => user.email,
      "provenance" => provenance,
      "context" => context,
      "assets" => asset_entries
    }

    with {:ok, rendered_html} <-
           render_html(ast, base_manifest, asset_base_url: asset_base_url, interactive: false),
         rendered_sha256 = sha256_hex(rendered_html),
         manifest = Map.put(base_manifest, "rendered_sha256", rendered_sha256),
         {:ok, ast_json} <- Jason.encode(ast, pretty: true),
         {:ok, manifest_json} <- Jason.encode(manifest, pretty: true) do
      prefix = artifact_prefix(doc_id, version_num)
      markdown_key = "#{prefix}/source.md"
      ast_key = "#{prefix}/ast.json"
      manifest_key = "#{prefix}/manifest.json"
      rendered_key = "#{prefix}/rendered.html"

      with :ok <- Storage.put(markdown_key, markdown, content_type: "text/markdown"),
           :ok <- Storage.put(ast_key, ast_json, content_type: "application/json"),
           :ok <- Storage.put(manifest_key, manifest_json, content_type: "application/json"),
           :ok <- Storage.put(rendered_key, rendered_html, content_type: "text/html"),
           {:ok, stored_assets} <- store_assets(prefix, assets) do
        {:ok,
         %{
           version: version_num,
           status: status,
           tags: tags,
           authors: authors,
           rendered_sha256: rendered_sha256,
           xml_key: nil,
           markdown_key: markdown_key,
           ast_key: ast_key,
           manifest_key: manifest_key,
           rendered_key: rendered_key,
           manifest: manifest,
           stored_assets: stored_assets
         }}
      end
    end
  end

  # Unique per attempt: two concurrent publishes pick the same version number, and
  # the one that loses must not overwrite the winner's immutable artifacts.
  defp artifact_prefix(doc_id, version_num) do
    attempt = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    "documents/#{doc_id}/v#{version_num}-#{attempt}"
  end

  # Removes artifacts written for a version that was never committed.
  defp discard_unless_persisted({:ok, _} = ok, _artifacts), do: ok

  defp discard_unless_persisted(error, artifacts) do
    artifacts.manifest_key |> Path.dirname() |> Storage.delete_prefix()
    error
  end

  # Loads the assets of an existing version so that a version derived from it keeps them.
  defp carried_assets(%DocumentVersion{assets: assets}) do
    Enum.reduce_while(assets, {:ok, []}, fn a, {:ok, acc} ->
      case Storage.get(a.storage_key) do
        {:ok, data} -> {:cont, {:ok, [%{name: a.name, content_type: a.content_type, data: data} | acc]}}
        {:error, reason} -> {:halt, {:error, {:asset_unavailable, a.name, reason}}}
      end
    end)
  end

  # Editor uploads live beside the document, not in a version, so a copy of the
  # document needs the ones it references as assets of its own.
  defp referenced_uploads(%Document{id: doc_id}, %DocumentVersion{ast_key: ast_key}, carried) do
    names = MapSet.new(carried, & &1.name)

    with {:ok, json} <- Storage.get(ast_key),
         {:ok, ast} <- Jason.decode(json) do
      ast["sections"]
      |> figure_sources()
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(names, &1))
      |> Enum.flat_map(fn name ->
        with true <- Validator.safe_asset_path?(name),
             {:ok, data} <- Storage.get("documents/#{doc_id}/assets/#{name}") do
          [%{name: name, content_type: guess_content_type(name), data: data}]
        else
          _ -> []
        end
      end)
    else
      _ -> []
    end
  end

  defp figure_sources(blocks) when is_list(blocks), do: Enum.flat_map(blocks, &figure_sources/1)
  defp figure_sources(%{"type" => "figure", "src" => src}) when is_binary(src), do: [src]
  defp figure_sources(%{"type" => "section", "children" => children}), do: figure_sources(children)
  defp figure_sources(_), do: []

  defp render_html(ast, manifest, opts) do
    case Renderer.render(ast, manifest, opts) do
      {:ok, html} when is_binary(html) -> {:ok, html}
      {:error, reason} -> {:error, {:render_failed, reason}}
    end
  end

  defp store_assets(prefix, assets) do
    Enum.reduce_while(assets, {:ok, []}, fn asset, {:ok, acc} ->
      key = "#{prefix}/assets/#{asset.name}"

      case Storage.put(key, asset.data, content_type: asset.content_type) do
        :ok ->
          {:cont, {:ok, [Map.put(asset, :storage_key, key) | acc]}}

        {:error, reason} ->
          {:halt, {:error, {:storage_failed, reason}}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp do_publish_html_version(user, doc, attrs) do
    html = Map.get(attrs, "html") || Map.get(attrs, :html)
    raw_provenance = Map.get(attrs, "provenance") || Map.get(attrs, :provenance)
    raw_context = Map.get(attrs, "context") || Map.get(attrs, :context)

    with {:ok, html_bytes} <- validate_html_payload(html),
         {:ok, provenance} <- normalize_provenance(raw_provenance),
         {:ok, context} <- normalize_context(raw_context) do
      now = DateTime.utc_now()
      version_id = Ecto.UUID.generate()
      version_num = doc.latest_version + 1
      fallback_attrs = Map.put_new(attrs, "title", doc.title)
      validated = build_html_validated(doc.id, html_bytes, fallback_attrs, doc.slug)

      with {:ok, artifacts} <-
             build_and_store_html_artifacts(
               doc.id,
               version_num,
               html_bytes,
               validated,
               doc.visibility,
               provenance,
               context,
               user,
               now
             ) do
        persist_new_version(
          doc,
          version_id,
          version_num,
          user,
          validated,
          artifacts,
          provenance,
          context,
          [],
          now,
          []
        )
      end
    end
  end

  defp validate_html_payload(html) when is_binary(html) do
    cond do
      byte_size(html) == 0 ->
        {:error, [%{code: "empty_html", message: "HTML payload cannot be empty", path: "html", line: nil}]}

      byte_size(html) > @max_html_bytes ->
        {:error, [%{code: "html_too_large", message: "HTML report exceeds 25 MiB limit", path: "html", line: nil}]}

      not String.valid?(html) ->
        {:error, [%{code: "invalid_encoding", message: "HTML report must be valid UTF-8", path: "html", line: nil}]}

      String.contains?(html, <<0>>) ->
        {:error, [%{code: "invalid_html", message: "HTML report contains null bytes", path: "html", line: nil}]}

      true ->
        {:ok, html}
    end
  end

  defp validate_html_payload(_),
    do: {:error, [%{code: "missing_html", message: "Provide an HTML document in the html field", path: "html", line: nil}]}

  defp build_html_validated(doc_id, html_bytes, attrs, slug) do
    extracted_title = extract_html_title(html_bytes)
    explicit_title = blank_to_nil(Map.get(attrs, "title") || Map.get(attrs, :title))
    title = explicit_title || extracted_title || slug || "Untitled Report"
    subtitle = blank_to_nil(Map.get(attrs, "subtitle") || Map.get(attrs, :subtitle))
    summary = blank_to_nil(Map.get(attrs, "summary") || Map.get(attrs, :summary))
    tags = normalize_string_list(Map.get(attrs, "tags") || Map.get(attrs, :tags))
    authors = normalize_string_list(Map.get(attrs, "authors") || Map.get(attrs, :authors))
    status = Map.get(attrs, "status") || Map.get(attrs, :status) || "published"
    status = if status in ["draft", "review", "published"], do: status, else: "published"
    sha = sha256_hex(html_bytes)

    ast = %{
      "version" => "1.0",
      "kind" => "html",
      "id" => slug || doc_id,
      "lang" => "en",
      "title" => title,
      "subtitle" => subtitle,
      "summary" => summary,
      "meta" => %{
        "status" => status,
        "tags" => tags,
        "authors" => authors
      },
      "sections" => [],
      "references" => []
    }

    %{
      ast: ast,
      node_count: 1,
      content_sha256: sha,
      summary_text: summary
    }
  end

  defp extract_html_title(html) do
    case Regex.run(~r/<title[^>]*>(.*?)<\/title>/is, html) do
      [_, raw_title] ->
        raw_title
        |> String.replace(~r/\s+/, " ")
        |> String.replace("&amp;", "&")
        |> String.replace("&lt;", "<")
        |> String.replace("&gt;", ">")
        |> String.replace("&quot;", "\"")
        |> String.replace("&#39;", "'")
        |> String.replace("&#x27;", "'")
        |> String.trim()
        |> blank_to_nil()
        |> case do
          nil -> nil
          t -> String.slice(t, 0, 200)
        end

      _ ->
        nil
    end
  end

  defp normalize_string_list(nil), do: []
  defp normalize_string_list(""), do: []

  defp normalize_string_list(str) when is_binary(str) do
    case Jason.decode(str) do
      {:ok, list} when is_list(list) ->
        normalize_string_list(list)

      _ ->
        str
        |> String.split(",")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
    end
  end

  defp normalize_string_list(list) when is_list(list) do
    list
    |> Enum.map(fn item -> item |> to_string() |> String.trim() end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp normalize_string_list(_), do: []

  defp build_and_store_html_artifacts(doc_id, version_num, html_bytes, validated, visibility, provenance, context, user, now) do
    ast = validated.ast
    meta = ast["meta"] || %{}
    status = meta["status"] || "published"
    tags = meta["tags"] || []
    authors = meta["authors"] || []
    sha = validated.content_sha256

    manifest = %{
      "manifest_version" => "1.0",
      "schema_version" => "1.0",
      "format" => "html",
      "interactive" => true,
      "document_id" => doc_id,
      "version" => version_num,
      "title" => ast["title"],
      "subtitle" => ast["subtitle"],
      "summary" => validated.summary_text,
      "visibility" => visibility,
      "tags" => tags,
      "authors" => authors,
      "status" => status,
      "content_sha256" => sha,
      "rendered_sha256" => sha,
      "node_count" => 1,
      "created_at" => DateTime.to_iso8601(now),
      "created_by" => user.email,
      "provenance" => provenance,
      "context" => context,
      "assets" => []
    }

    with {:ok, ast_json} <- Jason.encode(ast, pretty: true),
         {:ok, manifest_json} <- Jason.encode(manifest, pretty: true) do
      prefix = artifact_prefix(doc_id, version_num)
      ast_key = "#{prefix}/ast.json"
      manifest_key = "#{prefix}/manifest.json"
      rendered_key = "#{prefix}/rendered.html"

      with :ok <- Storage.put(ast_key, ast_json, content_type: "application/json"),
           :ok <- Storage.put(manifest_key, manifest_json, content_type: "application/json"),
           :ok <- Storage.put(rendered_key, html_bytes, content_type: "text/html") do
        {:ok,
         %{
           version: version_num,
           status: status,
           tags: tags,
           authors: authors,
           rendered_sha256: sha,
           xml_key: nil,
           markdown_key: nil,
           ast_key: ast_key,
           manifest_key: manifest_key,
           rendered_key: rendered_key,
           manifest: manifest,
           stored_assets: []
         }}
      end
    end
  end

  defp persist_new_document(doc_id, version_id, user, slug, kind, visibility, validated, artifacts, provenance, context, _assets, now) do
    ast = validated.ast
    resolved_slug = slug || generate_unique_slug(ast)

    Repo.transaction(fn ->
      doc_changeset =
        Document.create_changeset(%Document{}, %{
          id: doc_id,
          slug: resolved_slug,
          kind: kind,
          owner_id: user.id,
          title: ast["title"],
          subtitle: ast["subtitle"],
          summary: validated.summary_text,
          visibility: visibility,
          tags: artifacts.tags,
          latest_version: artifacts.version,
          status: artifacts.status
        })

      doc =
        case Repo.insert(doc_changeset) do
          {:ok, d} -> d
          {:error, cs} -> Repo.rollback(cs)
        end

      version =
        insert_version_and_assets!(doc.id, version_id, user, validated, artifacts, provenance, context, now)

      %{document: doc, version: version, manifest: artifacts.manifest}
    end)
    |> discard_unless_persisted(artifacts)
  end

  defp generate_unique_slug(ast) do
    raw_id = ast["id"]

    candidate =
      cond do
        is_binary(raw_id) and raw_id != "" and not String.starts_with?(raw_id, "doc-") ->
          Alexandria.Documents.slugify(raw_id)

        true ->
          Alexandria.Documents.slugify(ast["title"])
      end

    case candidate do
      nil -> nil
      base -> find_available_slug(base, 1)
    end
  end

  defp find_available_slug(base, 1) do
    if Repo.exists?(from d in Document, where: d.slug == ^base) do
      find_available_slug(base, 2)
    else
      base
    end
  end

  defp find_available_slug(base, n) do
    suffix = "-#{n}"
    trimmed = base |> String.slice(0, 80 - String.length(suffix)) |> String.trim("-")
    candidate = trimmed <> suffix

    if Repo.exists?(from d in Document, where: d.slug == ^candidate) do
      find_available_slug(base, n + 1)
    else
      candidate
    end
  end

  defp persist_new_version(doc, version_id, version_num, user, validated, artifacts, provenance, context, _assets, now, incorporated_ids) do
    ast = validated.ast

    Repo.transaction(fn ->
      locked =
        from(d in Document, where: d.id == ^doc.id, lock: "FOR UPDATE")
        |> Repo.one!()

      if locked.latest_version + 1 != version_num do
        Repo.rollback(:version_conflict)
      end

      version =
        insert_version_and_assets!(locked.id, version_id, user, validated, artifacts, provenance, context, now)

      updated_doc =
        locked
        |> Ecto.Changeset.change(%{
          title: ast["title"],
          subtitle: ast["subtitle"],
          summary: validated.summary_text,
          tags: artifacts.tags,
          status: artifacts.status,
          latest_version: version_num
        })
        |> Repo.update!()

      if incorporated_ids != [] do
        from(a in Annotation,
          where: a.document_id == ^locked.id and a.id in ^incorporated_ids and is_nil(a.incorporated_version)
        )
        |> Repo.update_all(set: [incorporated_version: version_num, updated_at: now])
      end

      %{document: updated_doc, version: version, manifest: artifacts.manifest}
    end)
    |> discard_unless_persisted(artifacts)
  end

  defp insert_version_and_assets!(doc_id, version_id, user, validated, artifacts, provenance, context, now) do
    ast = validated.ast

    version_changeset =
      DocumentVersion.changeset(%DocumentVersion{}, %{
        id: version_id,
        document_id: doc_id,
        version: artifacts.version,
        title: ast["title"],
        subtitle: ast["subtitle"],
        summary: validated.summary_text,
        status: artifacts.status,
        tags: artifacts.tags,
        authors: artifacts.authors,
        content_sha256: validated.content_sha256,
        rendered_sha256: artifacts.rendered_sha256,
        node_count: validated.node_count,
        xml_key: artifacts.xml_key,
        markdown_key: Map.get(artifacts, :markdown_key),
        ast_key: artifacts.ast_key,
        manifest_key: artifacts.manifest_key,
        rendered_key: artifacts.rendered_key,
        provenance: provenance,
        context: context,
        search_text: extract_search_text(ast),
        created_by_id: user.id,
        inserted_at: now
      })

    version =
      case Repo.insert(version_changeset) do
        {:ok, v} -> v
        {:error, cs} -> Repo.rollback(cs)
      end

    stored =
      Enum.map(artifacts.stored_assets, fn a ->
        %DocumentAsset{}
        |> DocumentAsset.changeset(%{
          version_id: version.id,
          name: a.name,
          content_type: a.content_type,
          byte_size: a.byte_size,
          sha256: a.sha256,
          storage_key: a.storage_key,
          inserted_at: now
        })
        |> Repo.insert!()
      end)

    %{version | assets: stored}
  end

  # ---------------------------------------------------------------------------
  # Input validation (visibility, provenance, context, assets)
  # ---------------------------------------------------------------------------

  defp validate_visibility(v) when v in ["private", "shared"], do: :ok
  defp validate_visibility(_), do: {:error, [%{code: "invalid_visibility", message: ~s(Visibility must be "private" or "shared"), path: "visibility", line: nil}]}

  defp normalize_provenance(nil), do: {:ok, %{}}
  defp normalize_provenance(""), do: {:ok, %{}}

  defp normalize_provenance(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, map} when is_map(map) -> normalize_provenance(map)
      _ -> {:error, [%{code: "invalid_provenance", message: "provenance must be a JSON object", path: "provenance", line: nil}]}
    end
  end

  defp normalize_provenance(map) when is_map(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
      key = to_string(k)

      cond do
        key not in @allowed_provenance_keys ->
          {:halt,
           {:error,
            [
              %{
                code: "invalid_provenance",
                message: "Unknown provenance field \"#{key}\"",
                path: "provenance.#{key}",
                line: nil
              }
            ]}}

        not is_binary(v) ->
          {:halt,
           {:error,
            [
              %{
                code: "invalid_provenance",
                message: "Provenance field \"#{key}\" must be a string",
                path: "provenance.#{key}",
                line: nil
              }
            ]}}

        true ->
          {:cont, {:ok, Map.put(acc, key, v)}}
      end
    end)
  end

  defp normalize_provenance(_),
    do: {:error, [%{code: "invalid_provenance", message: "provenance must be an object", path: "provenance", line: nil}]}

  defp normalize_context(nil), do: {:ok, []}
  defp normalize_context(""), do: {:ok, []}

  defp normalize_context(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, list} when is_list(list) -> normalize_context(list)
      _ -> {:error, [%{code: "invalid_context", message: "context must be a JSON array", path: "context", line: nil}]}
    end
  end

  defp normalize_context(list) when is_list(list) do
    list
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {item, idx}, {:ok, acc} ->
      case normalize_context_item(item, idx) do
        {:ok, clean} -> {:cont, {:ok, [clean | acc]}}
        {:error, err} -> {:halt, {:error, [err]}}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      err -> err
    end
  end

  defp normalize_context(_),
    do: {:error, [%{code: "invalid_context", message: "context must be an array", path: "context", line: nil}]}

  defp normalize_context_item(item, idx) when is_map(item) do
    str_map = Map.new(item, fn {k, v} -> {to_string(k), v} end)
    allowed = ~w(label kind content uri)
    unknown = Map.keys(str_map) -- allowed
    label = Map.get(str_map, "label")
    content = Map.get(str_map, "content")
    kind = Map.get(str_map, "kind")
    uri = Map.get(str_map, "uri")

    cond do
      unknown != [] ->
        {:error, %{code: "invalid_context", message: "Unknown context field #{hd(unknown)}", path: "context[#{idx}]", line: nil}}

      not (is_binary(label) and String.trim(label) != "") ->
        {:error, %{code: "invalid_context", message: "context item requires non-empty string label", path: "context[#{idx}].label", line: nil}}

      not is_binary(content) ->
        {:error, %{code: "invalid_context", message: "context item requires string content", path: "context[#{idx}].content", line: nil}}

      not is_nil(kind) and kind not in @allowed_context_kinds ->
        {:error, %{code: "invalid_context", message: "Invalid context kind \"#{kind}\"", path: "context[#{idx}].kind", line: nil}}

      not is_nil(uri) and not is_binary(uri) ->
        {:error, %{code: "invalid_context", message: "context uri must be a string", path: "context[#{idx}].uri", line: nil}}

      true ->
        clean =
          %{"label" => label, "content" => content}
          |> maybe_put("kind", kind)
          |> maybe_put("uri", uri)

        {:ok, clean}
    end
  end

  defp normalize_context_item(_, idx),
    do: {:error, %{code: "invalid_context", message: "context item must be an object", path: "context[#{idx}]", line: nil}}

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)

  defp normalize_assets(nil), do: {:ok, []}
  defp normalize_assets(%Plug.Upload{} = upload), do: normalize_assets([upload])

  defp normalize_assets(assets) when is_list(assets) do
    assets
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn item, {:ok, acc, seen} ->
      case extract_asset(item) do
        {:ok, asset} ->
          cond do
            MapSet.member?(seen, asset.name) ->
              {:halt, {:error, [%{code: "duplicate_asset", message: "Duplicate asset name \"#{asset.name}\"", path: "assets", line: nil}]}}

            true ->
              {:cont, {:ok, [asset | acc], MapSet.put(seen, asset.name)}}
          end

        {:error, err} ->
          {:halt, {:error, [err]}}
      end
    end)
    |> case do
      {:ok, list, _} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp normalize_assets(_),
    do: {:error, [%{code: "invalid_asset", message: "assets must be a list of uploads", path: "assets", line: nil}]}

  defp extract_asset(%Plug.Upload{path: path, filename: filename, content_type: content_type}) do
    with {:ok, data} <- File.read(path) do
      validate_asset_entry(filename, content_type || guess_content_type(filename), data)
    else
      _ -> {:error, %{code: "invalid_asset", message: "Failed to read uploaded asset \"#{filename}\"", path: "assets", line: nil}}
    end
  end

  defp extract_asset(%{name: name, content_type: content_type, data: data}) when is_binary(data) do
    validate_asset_entry(name, content_type, data)
  end

  defp extract_asset(_),
    do: {:error, %{code: "invalid_asset", message: "Invalid asset upload payload", path: "assets", line: nil}}

  defp validate_asset_entry(name, content_type, data) do
    clean_name = if is_binary(name), do: String.trim(name), else: ""
    base_ct = content_type |> to_string() |> String.split(";") |> hd() |> String.trim() |> String.downcase()
    effective_ct = if base_ct in ["", "application/octet-stream"], do: guess_content_type(clean_name), else: base_ct

    cond do
      not Validator.safe_asset_path?(clean_name) ->
        {:error, %{code: "unsafe_asset_path", message: "Unsafe asset filename \"#{clean_name}\"", path: "assets", line: nil}}

      byte_size(data) > @max_asset_bytes ->
        {:error, %{code: "asset_too_large", message: "Asset \"#{clean_name}\" exceeds 10 MiB limit", path: "assets", line: nil}}

      effective_ct not in @allowed_content_types ->
        {:error, %{code: "unsupported_asset_type", message: "Asset content type \"#{effective_ct}\" is not allowed", path: "assets", line: nil}}

      effective_ct == "image/svg+xml" ->
        case SvgSanitizer.sanitize_svg(data) do
          {:ok, clean_svg} ->
            {:ok,
             %{
               name: clean_name,
               content_type: effective_ct,
               byte_size: byte_size(clean_svg),
               sha256: sha256_hex(clean_svg),
               data: clean_svg
             }}

          {:error, reason} ->
            {:error, %{code: "unsafe_svg", message: "SVG \"#{clean_name}\" rejected: #{reason}", path: "assets", line: nil}}
        end

      true ->
        {:ok,
         %{
           name: clean_name,
           content_type: effective_ct,
           byte_size: byte_size(data),
           sha256: sha256_hex(data),
           data: data
         }}
    end
  end

  defp guess_content_type(filename) do
    case filename |> to_string() |> Path.extname() |> String.downcase() do
      ".png" -> "image/png"
      ".jpg" -> "image/jpeg"
      ".jpeg" -> "image/jpeg"
      ".webp" -> "image/webp"
      ".gif" -> "image/gif"
      ".svg" -> "image/svg+xml"
      ".txt" -> "text/plain"
      ".csv" -> "text/csv"
      ".md" -> "text/markdown"
      ".json" -> "application/json"
      ".pdf" -> "application/pdf"
      _ -> "application/octet-stream"
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(str) when is_binary(str) do
    case String.trim(str) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp sha256_hex(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)

  defp extract_search_text(ast) when is_map(ast) do
    chunks =
      [
        ast["title"],
        ast["subtitle"],
        flatten_search_inlines(ast["summary"]),
        flatten_search_blocks(ast["sections"] || []),
        Enum.map_join(ast["references"] || [], " ", fn r ->
          "#{r["title"]} #{r["authors"]} #{r["url"]} #{r["note"]}"
        end)
      ]
      |> Enum.filter(&(is_binary(&1) and &1 != ""))
      |> Enum.join(" ")
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    String.slice(chunks, 0, 200_000)
  end

  defp extract_search_text(_), do: ""

  defp flatten_search_blocks(blocks) when is_list(blocks) do
    Enum.map_join(blocks, " ", fn
      %{"type" => "section", "heading" => h, "children" => c} ->
        "#{h} #{flatten_search_blocks(c)}"

      %{"type" => "paragraph", "children" => c} ->
        flatten_search_inlines(c)

      %{"type" => "list", "items" => items} ->
        Enum.map_join(items, " ", &flatten_search_inlines/1)

      %{"type" => "callout", "title" => t, "paragraphs" => ps} ->
        "#{t} #{Enum.map_join(ps, " ", &flatten_search_inlines/1)}"

      %{"type" => "comparison", "label" => l, "plain" => p, "technical" => t} ->
        "#{l} #{flatten_search_inlines(p)} #{flatten_search_inlines(t)}"

      %{"type" => "definition", "term" => t, "meaning" => m} ->
        "#{t} #{flatten_search_inlines(m)}"

      %{"type" => "quote", "paragraphs" => ps, "attribution" => a} ->
        "#{Enum.map_join(ps, " ", &flatten_search_inlines/1)} #{a}"

      %{"type" => "code", "content" => c, "filename" => f, "caption" => cap} ->
        "#{f} #{cap} #{c}"

      %{"type" => "math", "content" => c, "caption" => cap} ->
        "#{cap} #{c}"

      %{"type" => "table", "caption" => cap, "columns" => cols, "rows" => rows} ->
        hdr = Enum.map_join(cols, " ", & &1["label"])
        body = Enum.map_join(rows, " ", fn r -> Enum.map_join(r, " ", &flatten_search_inlines/1) end)
        "#{cap} #{hdr} #{body}"

      %{"type" => "figure", "alt" => alt, "caption" => cap, "diagram" => diag} ->
        "#{alt} #{flatten_search_inlines(cap)} #{if is_map(diag), do: diag["content"], else: ""}"

      %{"type" => "chart", "title" => t, "caption" => cap} ->
        "#{t} #{cap}"

      _ ->
        ""
    end)
  end

  defp flatten_search_inlines(list) when is_list(list) do
    Enum.map_join(list, " ", fn
      %{"type" => "text", "text" => t} -> t
      %{"type" => "link", "text" => t, "href" => h} -> "#{t} #{h}"
      %{"type" => "code", "text" => t} -> t
      %{"type" => "math", "text" => t} -> t
      %{"type" => "cite", "text" => t} -> t
      %{"type" => "term", "text" => t} -> t
      %{"children" => c} -> flatten_search_inlines(c)
      _ -> ""
    end)
  end

  defp flatten_search_inlines(_), do: ""
end
