defmodule Alexandria.Annotations do
  @moduledoc """
  Anchored annotations and collaborative proposals (`comment`, `definition`,
  `footnote`, `revision`) with role-checked creation, review, and deletion.
  """

  import Ecto.Query

  alias Alexandria.Accounts.User
  alias Alexandria.Documents
  alias Alexandria.AI
  alias Alexandria.Documents.{Annotation, Document}
  alias Alexandria.Notifications
  alias Alexandria.Repo

  def list(%Document{id: doc_id}, filters \\ %{}) do
    base =
      from a in Annotation,
        where: a.document_id == ^doc_id,
        preload: [:author, :reviewer],
        order_by: [asc: a.inserted_at]

    base
    |> filter_status(filters["status"] || filters[:status])
    |> filter_kind(filters["kind"] || filters[:kind])
    |> filter_node_id(filters["node_id"] || filters[:node_id])
    |> filter_version(filters["version"] || filters[:version])
    |> Repo.all()
  end

  @doc """
  Returns the open threads whose latest message came from a person rather than
  an agent, oldest first, as `%{root: annotation, messages: new_messages}`.

  `messages` holds everything people wrote since the last agent message. Once an
  agent replies, or the thread is reviewed, it is no longer returned.
  """
  def list_awaiting_agent(%Document{} = doc) do
    all = list(doc)
    replies = Enum.group_by(all, & &1.parent_id)

    for %Annotation{parent_id: nil, status: "open"} = root <- all,
        new = [root | Map.get(replies, root.id, [])] |> Enum.reverse() |> Enum.take_while(&(not from_agent?(&1))),
        new != [] do
      %{root: root, messages: Enum.reverse(new)}
    end
  end

  @doc """
  The name to show for whoever wrote an annotation, or `nil` if unknown.

  Agents post through a person's account, so they are shown as "Agent" rather
  than under that person's name. Which agent it was stays in `origin`.
  """
  def author_label(%Annotation{origin: %{"agent" => agent}}) when is_binary(agent), do: "Agent"
  def author_label(%Annotation{author: %User{name: name}}) when is_binary(name) and name != "", do: name
  def author_label(%Annotation{author: %User{email: email}}) when is_binary(email), do: email
  def author_label(%Annotation{}), do: nil

  defp from_agent?(%Annotation{origin: origin}), do: is_binary((origin || %{})["agent"])

  def get(%Document{id: doc_id}, annotation_id) when is_binary(annotation_id) do
    case Ecto.UUID.cast(annotation_id) do
      {:ok, uuid} ->
        from(a in Annotation,
          where: a.document_id == ^doc_id and a.id == ^uuid,
          preload: [:author, :reviewer]
        )
        |> Repo.one()

      :error ->
        nil
    end
  end

  def get(_, _), do: nil

  def count_open(%Document{id: doc_id}) do
    from(a in Annotation,
      where: a.document_id == ^doc_id and a.status == "open" and is_nil(a.parent_id),
      select: count(a.id)
    )
    |> Repo.one()
  end

  @doc """
  Returns un-incorporated proposals eligible to be written into the next version.
  """
  def list_incorporatable(%Document{id: doc_id}, annotation_ids \\ nil) do
    base =
      from a in Annotation,
        where:
          a.document_id == ^doc_id and
            is_nil(a.parent_id) and
            is_nil(a.incorporated_version) and
            a.status in ["accepted", "revised"] and
            a.kind in ["definition", "footnote", "revision"],
        order_by: [asc: a.inserted_at]

    case normalize_ids(annotation_ids) do
      nil ->
        Repo.all(base)

      [] ->
        []

      uuids ->
        from(a in base, where: a.id in ^uuids)
        |> Repo.all()
    end
  end

  def count_incorporatable(%Document{id: doc_id}) do
    from(a in Annotation,
      where:
        a.document_id == ^doc_id and
          is_nil(a.parent_id) and
          is_nil(a.incorporated_version) and
          a.status in ["accepted", "revised"] and
          a.kind in ["definition", "footnote", "revision"],
      select: count(a.id)
    )
    |> Repo.one()
  end

  def create(%User{} = user, %Document{} = doc, attrs) when is_map(attrs) do
    if not Documents.can_comment?(user, doc) do
      {:error, :forbidden}
    else
      parent_id = Map.get(attrs, "parent_id") || Map.get(attrs, :parent_id)

      with {:ok, validated_parent_id} <- validate_parent(doc, parent_id) do
        version_number =
          case Map.get(attrs, "version") || Map.get(attrs, :version) ||
                 Map.get(attrs, "version_number") || Map.get(attrs, :version_number) do
            nil -> doc.latest_version
            "" -> doc.latest_version
            v -> parse_positive_int(v)
          end

        params = %{
          document_id: doc.id,
          parent_id: validated_parent_id,
          author_id: user.id,
          version_number: version_number,
          node_id: Map.get(attrs, "node_id") || Map.get(attrs, :node_id),
          anchor_quote: Map.get(attrs, "anchor_quote") || Map.get(attrs, :anchor_quote),
          rel_start: Map.get(attrs, "rel_start") || Map.get(attrs, :rel_start),
          rel_end: Map.get(attrs, "rel_end") || Map.get(attrs, :rel_end),
          prefix: Map.get(attrs, "prefix") || Map.get(attrs, :prefix),
          suffix: Map.get(attrs, "suffix") || Map.get(attrs, :suffix),
          kind: Map.get(attrs, "kind") || Map.get(attrs, :kind) || "comment",
          term: Map.get(attrs, "term") || Map.get(attrs, :term),
          title: Map.get(attrs, "title") || Map.get(attrs, :title),
          body: Map.get(attrs, "body") || Map.get(attrs, :body),
          origin: Map.get(attrs, "origin") || Map.get(attrs, :origin) || %{}
        }

        %Annotation{}
        |> Annotation.create_changeset(params)
        |> Repo.insert()
        |> preload_parties()
        |> tap(fn
          {:ok, ann} ->
            body = ann.body || ""
            kind =
              cond do
                Notifications.agent_mention?(body) -> "agent_request"
                not is_nil(ann.parent_id) -> "reply"
                true -> "comment"
              end

            title =
              case kind do
                "agent_request" -> "@agent requested on \"#{doc.title}\""
                "reply" -> "New reply on \"#{doc.title}\""
                _ -> "New #{ann.kind} on \"#{doc.title}\""
              end

            Notifications.notify_document_event(
              doc,
              user,
              kind,
              title,
              body,
              href: "/documents/#{Documents.public_id(doc)}"
            )

            AI.maybe_dispatch_agent_reply(doc, user, ann)

          _ ->
            :ok
        end)
      end
    end
  end

  defp validate_parent(_doc, nil), do: {:ok, nil}
  defp validate_parent(_doc, ""), do: {:ok, nil}

  defp validate_parent(doc, parent_id) when is_binary(parent_id) do
    case get(doc, parent_id) do
      %Annotation{id: id} -> {:ok, id}
      nil -> invalid_parent()
    end
  end

  defp validate_parent(_doc, _), do: invalid_parent()

  # A changeset, so callers report it like any other invalid field.
  defp invalid_parent do
    {:error,
     %Annotation{}
     |> Ecto.Changeset.change()
     |> Ecto.Changeset.add_error(:parent_id, "is not an annotation on this document")}
  end

  def review(%User{} = reviewer, %Document{} = doc, %Annotation{} = annotation, attrs)
      when is_map(attrs) do
    cond do
      annotation.document_id != doc.id ->
        {:error, :not_found}

      not Documents.can_edit?(reviewer, doc) ->
        {:error, :forbidden}

      true ->
        params = %{
          status: Map.get(attrs, "status") || Map.get(attrs, :status),
          resolution_term: Map.get(attrs, "resolution_term") || Map.get(attrs, :resolution_term),
          resolution_title: Map.get(attrs, "resolution_title") || Map.get(attrs, :resolution_title),
          resolution_body: Map.get(attrs, "resolution_body") || Map.get(attrs, :resolution_body),
          reviewer_note: Map.get(attrs, "reviewer_note") || Map.get(attrs, :reviewer_note),
          reviewer_id: reviewer.id,
          reviewed_at: DateTime.utc_now()
        }

        annotation
        |> Annotation.review_changeset(params)
        |> Repo.update()
        |> preload_parties()
        |> tap(fn
          {:ok, ann} ->
            Notifications.notify_document_event(
              doc,
              reviewer,
              "review",
              "#{String.capitalize(ann.status)} #{ann.kind} on \"#{doc.title}\"",
              ann.reviewer_note || ann.body,
              href: "/documents/#{Documents.public_id(doc)}"
            )

          _ ->
            :ok
        end)
    end
  end

  def delete(%User{} = user, %Document{} = doc, %Annotation{} = annotation) do
    cond do
      annotation.document_id != doc.id ->
        {:error, :not_found}

      annotation.author_id == user.id or Documents.can_edit?(user, doc) ->
        Repo.delete(annotation)

      true ->
        {:error, :forbidden}
    end
  end

  @doc """
  Extracts `{id, label}` tuples from a normalized Document AST v1.0 so readers
  can pick stable anchor targets without hunting through XML.
  """
  def extract_node_ids(ast) when is_map(ast) do
    sections = Map.get(ast, "sections") || []
    extract_blocks(sections)
  end

  def extract_node_ids(_), do: []

  defp extract_blocks(blocks) when is_list(blocks) do
    Enum.flat_map(blocks, &extract_block/1)
  end

  defp extract_block(%{"type" => "section", "id" => id, "heading" => heading} = block)
       when is_binary(id) do
    children = Map.get(block, "children") || []
    [{id, "Section: #{truncate(heading, 52)}"} | extract_blocks(children)]
  end

  defp extract_block(%{"type" => type, "id" => id} = block) when is_binary(id) do
    label =
      case type do
        "paragraph" -> "Paragraph: #{truncate(inline_text(block["children"]), 48)}"
        "definition" -> "Definition: #{truncate(block["term"] || "", 48)}"
        "comparison" -> "Comparison: #{truncate(block["label"] || id, 48)}"
        "callout" -> "Callout (#{block["kind"]}): #{truncate(block["title"] || first_para_text(block["paragraphs"]), 40)}"
        "code" -> "Code: #{truncate(block["filename"] || block["caption"] || block["language"] || id, 44)}"
        "figure" -> "Figure: #{truncate(block["alt"] || id, 48)}"
        "table" -> "Table: #{truncate(block["caption"] || id, 48)}"
        "chart" -> "Chart: #{truncate(block["title"] || id, 48)}"
        "list" -> "List: #{truncate(first_para_text(block["items"]), 48)}"
        "quote" -> "Quote: #{truncate(block["attribution"] || first_para_text(block["paragraphs"]), 44)}"
        other -> "#{String.capitalize(to_string(other))}: #{id}"
      end

    [{id, label}]
  end

  defp extract_block(_), do: []

  defp first_para_text([first | _]), do: inline_text(first)
  defp first_para_text(_), do: ""

  defp inline_text(nodes) when is_list(nodes) do
    nodes
    |> Enum.map(fn
      %{"text" => t} when is_binary(t) -> t
      %{"children" => ch} when is_list(ch) -> inline_text(ch)
      _ -> ""
    end)
    |> Enum.join("")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp inline_text(_), do: ""

  defp truncate(str, max) when is_binary(str) do
    clean = str |> String.replace(~r/\s+/, " ") |> String.trim()

    if String.length(clean) > max do
      String.slice(clean, 0, max - 1) <> "…"
    else
      clean
    end
  end

  defp truncate(_, _), do: ""

  defp filter_status(q, s) when s in ["open", "accepted", "revised", "rejected"] do
    from a in q, where: a.status == ^s
  end

  defp filter_status(q, _), do: q

  defp filter_kind(q, k) when k in ["comment", "definition", "footnote", "revision"] do
    from a in q, where: a.kind == ^k
  end

  defp filter_kind(q, _), do: q

  defp filter_node_id(q, node_id) when is_binary(node_id) and node_id != "" do
    from a in q, where: a.node_id == ^String.trim(node_id)
  end

  defp filter_node_id(q, _), do: q

  defp filter_version(q, ver) when is_integer(ver) and ver > 0 do
    from a in q, where: a.version_number == ^ver
  end

  defp filter_version(q, ver) when is_binary(ver) and ver != "" do
    case Integer.parse(ver) do
      {num, ""} when num > 0 -> from a in q, where: a.version_number == ^num
      _ -> q
    end
  end

  defp filter_version(q, _), do: q

  defp parse_positive_int(v) when is_integer(v) and v > 0, do: v

  defp parse_positive_int(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {num, ""} when num > 0 -> num
      _ -> -1
    end
  end

  defp parse_positive_int(_), do: -1

  defp normalize_ids(nil), do: nil

  defp normalize_ids(ids) when is_list(ids) do
    Enum.flat_map(ids, fn id ->
      case Ecto.UUID.cast(to_string(id)) do
        {:ok, uuid} -> [uuid]
        :error -> []
      end
    end)
  end

  defp normalize_ids(_), do: []

  defp preload_parties({:ok, ann}), do: {:ok, Repo.preload(ann, [:author, :reviewer])}
  defp preload_parties(err), do: err
end
