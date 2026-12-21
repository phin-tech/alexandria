defmodule Alexandria.Glossary do
  @moduledoc """
  Shared global glossary definitions.

  - Anyone signed in may add, edit, promote, approve, or remove global terms.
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
  Defaults to `status: "approved"` for human callers; pass `"status" => "proposed"`
  for agent suggestions that should wait for one-click approval at `/glossary`.
  """
  def upsert_term(%User{} = user, attrs) when is_map(attrs) do
    raw_term = (Map.get(attrs, "term") || Map.get(attrs, :term) || "") |> to_string() |> String.trim()
    raw_def = (Map.get(attrs, "definition") || Map.get(attrs, :definition) || "") |> to_string() |> String.trim()
    raw_status = (Map.get(attrs, "status") || Map.get(attrs, :status) || "approved") |> to_string()
    source_doc_id = Map.get(attrs, "source_document_id") || Map.get(attrs, :source_document_id)

    case get_by_term(raw_term) do
      %Term{} = existing ->
        # Preserve approved status if already approved and an agent proposes again
        next_status =
          if existing.status == "approved" and raw_status == "proposed" do
            "approved"
          else
            raw_status
          end

        if existing.status == "approved" and raw_status == "proposed" do
          {:ok, Repo.preload(existing, [:created_by, :source_document])}
        else
          existing
          |> Term.changeset(%{
            term: raw_term,
            definition: raw_def,
            status: next_status,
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
          status: raw_status,
          source_document_id: source_doc_id,
          created_by_id: user.id
        })
        |> Repo.insert()
        |> broadcast_ok()
    end
  end

  def update_term(%Term{} = term, attrs) when is_map(attrs) do
    term
    |> Term.changeset(attrs)
    |> Repo.update()
    |> broadcast_ok()
  end

  def approve_term(%Term{} = term) do
    term
    |> Term.changeset(%{status: "approved"})
    |> Repo.update()
    |> broadcast_ok()
  end

  def delete_term(%Term{} = term) do
    case Repo.delete(term) do
      {:ok, deleted} ->
        broadcast()
        {:ok, deleted}

      err ->
        err
    end
  end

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
