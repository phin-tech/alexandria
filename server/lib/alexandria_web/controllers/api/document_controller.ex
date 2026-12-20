defmodule AlexandriaWeb.API.DocumentController do
  use AlexandriaWeb, :controller

  alias Alexandria.Documents
  alias Alexandria.Publishing
  alias Alexandria.XML.Validator
  alias AlexandriaWeb.API.Presenters

  @rendered_csp "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' https: http:; frame-ancestors 'self'"

  def index(conn, params) do
    docs = Documents.list_accessible(conn.assigns[:current_user], params)
    json(conn, %{documents: Enum.map(docs, &Presenters.document/1)})
  end

  def create(conn, params) do
    user = conn.assigns.current_user
    attrs = normalize_publish_params(params)

    case Publishing.publish_new(user, attrs) do
      {:ok, %{document: doc, version: version, manifest: manifest}} ->
        conn
        |> put_status(:created)
        |> json(%{
          document: Presenters.document(doc),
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
    with_readable_document(conn, id, fn doc ->
      latest = Documents.get_version(doc, "latest")

      json(conn, %{
        document: Presenters.document(doc),
        latest_version: if(latest, do: Presenters.version(latest), else: nil)
      })
    end)
  end

  def update(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_write(user, id) do
      {:ok, doc} ->
        case params["visibility"] do
          nil ->
            json(conn, %{document: Presenters.document(doc)})

          visibility ->
            case Documents.update_visibility(doc, visibility) do
              {:ok, updated} ->
                json(conn, %{document: Presenters.document(updated)})

              {:error, cs} ->
                conn
                |> put_status(:unprocessable_entity)
                |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(cs)})
            end
        end

      {:error, :not_found} ->
        not_found(conn, "Document not found")

      {:error, :forbidden} ->
        forbidden(conn)

      {:error, :unauthorized} ->
        unauthorized(conn)
    end
  end

  def list_versions(conn, %{"id" => id}) do
    with_readable_document(conn, id, fn doc ->
      versions = Documents.list_versions(doc)
      json(conn, %{versions: Enum.map(versions, &Presenters.version/1)})
    end)
  end

  def create_version(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_write(user, id) do
      {:ok, doc} ->
        attrs = normalize_publish_params(params)

        case Publishing.publish_version(user, doc, attrs) do
          {:ok, %{document: updated_doc, version: version, manifest: manifest}} ->
            conn
            |> put_status(:created)
            |> json(%{
              document: Presenters.document(updated_doc),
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
      json(conn, %{version: Presenters.version(version)})
    end)
  end

  def source(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      serve_artifact(conn, version.xml_key, "application/xml; charset=utf-8", [
        {"x-content-type-options", "nosniff"}
      ])
    end)
  end

  def rendered(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      serve_artifact(conn, version.rendered_key, "text/html; charset=utf-8", [
        {"content-security-policy", @rendered_csp},
        {"x-content-type-options", "nosniff"},
        {"referrer-policy", "no-referrer"}
      ])
    end)
  end

  def manifest(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      serve_artifact(conn, version.manifest_key, "application/json; charset=utf-8", [
        {"x-content-type-options", "nosniff"}
      ])
    end)
  end

  def ast(conn, %{"id" => id, "version" => ver}) do
    with_readable_version(conn, id, ver, fn _doc, version ->
      serve_artifact(conn, version.ast_key, "application/json; charset=utf-8", [
        {"x-content-type-options", "nosniff"}
      ])
    end)
  end

  def asset(conn, %{"id" => id, "version" => ver, "name" => name_parts}) do
    asset_name = name_parts |> List.wrap() |> Enum.join("/")

    if not Validator.safe_asset_path?(asset_name) do
      conn
      |> put_status(:bad_request)
      |> json(%{error: "invalid_asset_path", message: "Invalid asset path"})
    else
      with_readable_version(conn, id, ver, fn _doc, version ->
        case Documents.get_asset(version, asset_name) do
          nil ->
            not_found(conn, "Asset not found")

          asset ->
            serve_artifact(conn, asset.storage_key, asset.content_type, [
              {"x-content-type-options", "nosniff"}
            ])
        end
      end)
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

    assets =
      case params["assets"] do
        %Plug.Upload{} = u -> [u]
        list when is_list(list) -> list
        nil -> []
        _ -> params["assets"]
      end

    %{
      "xml" => xml,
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
