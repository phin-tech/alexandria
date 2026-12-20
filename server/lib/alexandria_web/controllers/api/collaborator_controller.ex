defmodule AlexandriaWeb.API.CollaboratorController do
  use AlexandriaWeb, :controller

  alias Alexandria.{Accounts, Documents}
  alias AlexandriaWeb.API.Presenters

  def index(conn, %{"id" => id}) do
    case Documents.authorize_role(conn.assigns[:current_user], id, :read) do
      {:ok, doc, role} ->
        owner = Accounts.get_user(doc.owner_id)
        collabs = Documents.list_collaborators(doc)

        json(conn, %{
          owner: if(owner, do: Map.put(Presenters.user(owner), :role, "author"), else: nil),
          collaborators: Enum.map(collabs, &Presenters.collaborator/1),
          my_role: Documents.role_name(role)
        })

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "not_found", message: "Document not found"})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden", message: "Access denied"})
    end
  end

  def create(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :manage) do
      {:ok, doc, _role} ->
        attrs = %{
          "email" => params["email"],
          "role" => params["role"]
        }

        case Documents.upsert_collaborator(user, doc, attrs) do
          {:ok, collab} ->
            conn
            |> put_status(:created)
            |> json(%{collaborator: Presenters.collaborator(collab)})

          {:error, :user_not_found} ->
            conn
            |> put_status(:not_found)
            |> json(%{error: "user_not_found", message: "No user found with that email"})

          {:error, :invalid_email} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "invalid_email", message: "Valid email is required"})

          {:error, :invalid_role} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "invalid_role", message: "Role must be author, editor, commenter, or viewer"})

          {:error, :cannot_modify_owner} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "cannot_modify_owner", message: "Document owner is always author and cannot be modified"})

          {:error, %Ecto.Changeset{} = cs} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(cs)})
        end

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "not_found", message: "Document not found"})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden", message: "Only the document author can manage collaborators"})

      {:error, :unauthorized} ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthorized", message: "Authentication required"})
    end
  end

  def delete(conn, %{"id" => id, "user_id" => target_user_id}) do
    user = conn.assigns.current_user

    case Documents.authorize_role(user, id, :manage) do
      {:ok, doc, _role} ->
        case Documents.remove_collaborator(user, doc, target_user_id) do
          {:ok, _} ->
            send_resp(conn, :no_content, "")

          {:error, :cannot_remove_owner} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "cannot_remove_owner", message: "Document owner cannot be removed"})

          {:error, :not_found} ->
            conn
            |> put_status(:not_found)
            |> json(%{error: "not_found", message: "Collaborator not found"})
        end

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "not_found", message: "Document not found"})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "forbidden", message: "Only the document author can manage collaborators"})

      {:error, :unauthorized} ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthorized", message: "Authentication required"})
    end
  end
end
