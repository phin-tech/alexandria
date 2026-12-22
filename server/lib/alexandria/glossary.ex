defmodule Alexandria.Glossary do
  @moduledoc """
  Shared global glossary definitions.

  - Anyone signed in may propose a term.
  - Approving a term, or changing or removing an approved one, takes an admin or
    an editor of the document it came from (while that document is not in review
    mode). People can still edit or withdraw their own proposals.
  - Approved global terms are merged dynamically into live reader HTML
    (`?reader=1`) and the collaborative editor across all documents where
    `use_global_glossary` is `true` (default).
  - Immutable archived HTML snapshots and their SHA-256 digests are never
    mutated.
  - Document-local `<definition>` blocks and accepted document annotations
    always take precedence over global terms.
  """

  import Ecto.Query

  alias Alexandria.Accounts.User
  alias Alexandria.Documents
  alias Alexandria.Documents.{Annotation, Document}
  alias Alexandria.Glossary.Term
  alias Alexandria.Repo

  @pubsub_topic "glossary:global"

  def pubsub_topic, do: @pubsub_topic

  def subscribe do
    Phoenix.PubSub.subscribe(Alexandria.PubSub, @pubsub_topic)
  end

  def list_terms(opts \\ %{}) do
    status = Map.get(opts, "status") || Map.get(opts, :status) || "all"
    q = Map.get(opts, "q") || Map.get(opts, :q)

    base =
      from t in Term,
        preload: [:created_by, :source_document],
        order_by: [asc: t.term_lower]

    base
    |> filter_status(status)
    |> filter_query(q)
    |> Repo.all()
  end

  def approved_for_document(%Document{use_global_glossary: false}), do: []

  def approved_for_document(%Document{}) do
    list_terms(%{"status" => "approved"})
  end

  def approved_for_document(nil), do: []

  def get_term(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        from(t in Term, where: t.id == ^uuid, preload: [:created_by, :source_document])
        |> Repo.one()

      :error ->
        nil
    end
  end

  def get_term(_), do: nil

  def get_by_term(term) when is_binary(term) do
    key = term |> String.trim() |> String.downcase()
    if key == "", do: nil, else: Repo.get_by(Term, term_lower: key)
  end

  def get_by_term(_), do: nil

  @doc """
  Creates or updates a global glossary term (case-insensitive on `term`).

  The term is approved right away if `user` may approve terms from the source
  document, otherwise it waits at `/glossary` as `"proposed"`. Pass
  `"status" => "proposed"` to always wait. Returns `{:error, :forbidden}` when
  this would overwrite an approved term `user` may not change.
  """
  def upsert_term(%User{} = user, attrs) when is_map(attrs) do
    raw_term = (Map.get(attrs, "term") || Map.get(attrs, :term) || "") |> to_string() |> String.trim()
    raw_def = (Map.get(attrs, "definition") || Map.get(attrs, :definition) || "") |> to_string() |> String.trim()
    raw_status = (Map.get(attrs, "status") || Map.get(attrs, :status) || "approved") |> to_string()
    source_doc = readable_document(user, Map.get(attrs, "source_document_id") || Map.get(attrs, :source_document_id))
    source_doc_id = source_doc && source_doc.id
    status = if raw_status == "approved" and not can_approve?(user, source_doc), do: "proposed", else: raw_status

    case get_by_term(raw_term) do
      # Proposing a term that is already approved changes nothing.
      %Term{status: "approved"} = existing when raw_status == "proposed" ->
        {:ok, Repo.preload(existing, [:created_by, :source_document])}

      %Term{} = existing ->
        if existing.status == "approved" and not can_manage?(user, existing) do
          {:error, :forbidden}
        else
          existing
          |> Term.changeset(%{
            term: raw_term,
            definition: raw_def,
            status: if(existing.status == "approved", do: "approved", else: status),
            source_document_id: source_doc_id || existing.source_document_id
          })
          |> Repo.update()
          |> broadcast_ok()
        end

      nil ->
        %Term{}
        |> Term.changeset(%{
          term: raw_term,
          definition: raw_def,
          status: status,
          source_document_id: source_doc_id,
          created_by_id: user.id
        })
        |> Repo.insert()
        |> broadcast_ok()
    end
  end

  @doc "Whether `user` may approve terms that come from `source_doc` (or from no document)."
  def can_approve?(%User{is_admin: true}, _source_doc), do: true

  def can_approve?(%User{} = user, %Document{} = doc) do
    doc.review_mode != "review" and Documents.can_edit?(user, doc)
  end

  def can_approve?(_, _), do: false

  @doc "Whether `user` may approve, change and remove this term."
  def can_manage?(user, %Term{} = term) do
    can_approve?(user, Repo.preload(term, :source_document).source_document)
  end

  @doc "Like `can_manage?/2`, but people may also change their own open proposals."
  def can_edit?(%User{id: id}, %Term{status: "proposed", created_by_id: id}), do: true
  def can_edit?(user, term), do: can_manage?(user, term)

  def update_term(user, %Term{} = term, attrs) when is_map(attrs) do
    changeset = Term.changeset(term, Map.take(attrs, ["term", "definition", "status"]))
    approves? = Ecto.Changeset.get_change(changeset, :status) == "approved"

    if can_edit?(user, term) and (not approves? or can_manage?(user, term)) do
      changeset |> Repo.update() |> broadcast_ok()
    else
      {:error, :forbidden}
    end
  end

  def approve_term(user, %Term{} = term), do: update_term(user, term, %{"status" => "approved"})

  def delete_term(user, %Term{} = term) do
    with true <- can_edit?(user, term) || {:error, :forbidden},
         {:ok, deleted} <- Repo.delete(term) do
      broadcast()
      {:ok, deleted}
    end
  end

  defp readable_document(user, id) when is_binary(id) do
    case Documents.authorize_read(user, id) do
      {:ok, doc} -> doc
      _ -> nil
    end
  end

  defp readable_document(_user, _id), do: nil

  @doc """
  Promotes a document's definition annotation into the approved global glossary.
  """
  def promote_annotation(%User{} = user, %Document{} = doc, %Annotation{} = ann) do
    term = (ann.resolution_term || ann.term || "") |> String.trim()
    definition = (ann.resolution_body || ann.body || "") |> String.trim()

    cond do
      ann.kind != "definition" ->
        {:error, :not_a_definition}

      String.length(term) < 2 or definition == "" ->
        {:error, :invalid_definition}

      true ->
        upsert_term(user, %{
          "term" => term,
          "definition" => definition,
          "status" => "approved",
          "source_document_id" => doc.id
        })
    end
  end

  def to_renderer_entries(terms) when is_list(terms) do
    Enum.map(terms, fn %Term{} = t ->
      %{
        "id" => t.id,
        "term" => t.term,
        "definition" => t.definition
      }
    end)
  end

  def to_editor_entries(terms) when is_list(terms) do
    Enum.map(terms, fn %Term{} = t ->
      %{
        id: t.id,
        term: t.term,
        definition: t.definition
      }
    end)
  end

  def serialize_term(%Term{} = t) do
    %{
      id: t.id,
      term: t.term,
      definition: t.definition,
      status: t.status,
      source_document_id: t.source_document_id,
      inserted_at: if(t.inserted_at, do: DateTime.to_iso8601(t.inserted_at), else: nil),
      updated_at: if(t.updated_at, do: DateTime.to_iso8601(t.updated_at), else: nil)
    }
  end

  defp broadcast_ok({:ok, term}) do
    broadcast()
    {:ok, Repo.preload(term, [:created_by, :source_document])}
  end

  defp broadcast_ok(err), do: err

  defp broadcast do
    Phoenix.PubSub.broadcast(Alexandria.PubSub, @pubsub_topic, :glossary_updated)
  end

  defp filter_status(query, "approved"), do: from(t in query, where: t.status == "approved")
  defp filter_status(query, "proposed"), do: from(t in query, where: t.status == "proposed")
  defp filter_status(query, _), do: query

  defp filter_query(query, q) when is_binary(q) do
    trimmed = String.trim(q)

    if trimmed == "" do
      query
    else
      pattern = "%#{trimmed}%"
      from t in query, where: ilike(t.term, ^pattern) or ilike(t.definition, ^pattern)
    end
  end

  defp filter_query(query, _), do: query
end
