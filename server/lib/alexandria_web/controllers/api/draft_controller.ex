defmodule AlexandriaWeb.API.DraftController do
  use AlexandriaWeb, :controller

  alias Alexandria.{Documents, Publishing}
  alias AlexandriaWeb.API.Presenters

  def publish_xml(conn, %{"id" => id} = params) do
    case Documents.authorize_role(conn.assigns[:current_user], id, :edit) do
      {:ok, doc, role} ->
        xml = Map.get(params, "xml")

        if not is_binary(xml) or String.trim(xml) == "" do
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{
            error: "validation_failed",
            errors: [%{code: "missing_xml", message: "xml must be a non-empty string", path: "xml", line: nil}]
          })
        else
          attrs = %{
            "xml" => xml,
            "provenance" => Map.get(params, "provenance"),
            "context" => Map.get(params, "context"),
            "assets" => Map.get(params, "assets") || []
          }

          case Publishing.publish_version(conn.assigns[:current_user], doc, attrs) do
            {:ok, %{document: updated_doc, version: version, manifest: manifest}} ->
              conn
              |> put_status(:created)
              |> json(%{
                document: Presenters.document(updated_doc, role),
                version: Presenters.version(version),
                manifest: manifest
              })

            {:error, {:validation_failed, errors}} ->
              conn
              |> put_status(:unprocessable_entity)
              |> json(%{error: "validation_failed", errors: errors})

            {:error, errors} when is_list(errors) ->
              conn
              |> put_status(:unprocessable_entity)
              |> json(%{error: "validation_failed", errors: errors})

            {:error, :forbidden} ->
              conn |> put_status(:forbidden) |> json(%{error: "forbidden"})

            {:error, reason} ->
              conn |> put_status(:unprocessable_entity) |> json(%{error: inspect(reason)})
          end
        end

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden"})

      {:error, :unauthorized} ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthorized"})
    end
  end
end
