defmodule AlexandriaWeb.API.GlossaryController do
  use AlexandriaWeb, :controller

  alias Alexandria.Glossary
  alias AlexandriaWeb.API.Presenters

  def index(conn, params) do
    terms =
      Glossary.list_terms(%{
        "status" => params["status"] || "approved",
        "q" => params["q"]
      })
      |> Enum.map(&Glossary.serialize_term/1)

    json(conn, %{terms: terms})
  end

  def create(conn, params) do
    user = conn.assigns.current_user
    status = if params["status"] == "proposed", do: "proposed", else: "approved"

    case Glossary.upsert_term(user, %{
           "term" => params["term"],
           "definition" => params["definition"],
           "status" => status,
           "source_document_id" => params["source_document_id"]
         }) do
      {:ok, term} ->
        conn
        |> put_status(:created)
        |> json(%{term: Glossary.serialize_term(term), approval_required: term.status == "proposed"})

      {:error, :forbidden} ->
        forbidden(conn)

      {:error, %Ecto.Changeset{} = cs} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(cs)})
    end
  end

  def update(conn, %{"id" => id} = params) do
    case Glossary.get_term(id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found", message: "Glossary term not found"})

      term ->
        attrs =
          %{}
          |> maybe_put("term", params["term"])
          |> maybe_put("definition", params["definition"])
          |> maybe_put("status", params["status"])

        case Glossary.update_term(conn.assigns.current_user, term, attrs) do
          {:ok, updated} ->
            json(conn, %{term: Glossary.serialize_term(updated)})

          {:error, :forbidden} ->
            forbidden(conn)

          {:error, %Ecto.Changeset{} = cs} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "validation_failed", errors: Presenters.changeset_errors(cs)})
        end
    end
  end

  def delete(conn, %{"id" => id}) do
    case Glossary.get_term(id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found", message: "Glossary term not found"})

      term ->
        case Glossary.delete_term(conn.assigns.current_user, term) do
          {:ok, _} -> send_resp(conn, :no_content, "")
          {:error, :forbidden} -> forbidden(conn)
        end
    end
  end

  defp forbidden(conn) do
    conn
    |> put_status(:forbidden)
    |> json(%{
      error: "forbidden",
      message: "Only an admin or an editor of the term's source document can do this"
    })
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
