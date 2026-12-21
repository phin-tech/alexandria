defmodule Alexandria.AI.AgentTools do
  @moduledoc """
  Tool definitions and RBAC-enforced executors for the in-editor `@agent`
  powered by `req_llm`.

  Mirrors Alexandria's MCP tools that make sense inside a live document editor:
  - Proposal/write tools: `add_definition`, `propose_revision`, `add_footnote`,
    `add_comment`, and `apply_edit` (only exposed to `author`/`editor` roles).
  - Read-only context tools: `list_glossary`, `list_annotations`,
    `list_backlinks`, `search_docs`, `get_document` (all wrapped as untrusted
    data and strictly RBAC-scoped to the requesting user).
  """

  alias Alexandria.Accounts.User
  alias Alexandria.{Annotations, Documents, Glossary, YDoc}
  alias Alexandria.Documents.{Annotation, Document}

  @max_excerpt_chars 4_000

  @doc """
  Builds the list of `ReqLLM.Tool` structs exposed to `@agent` for `user` on `doc`.
  `apply_edit` is only included when `Documents.can_edit?(user, doc)` is true.
  """
  def definitions(%User{} = user, %Document{} = doc) do
    base = [
      ReqLLM.tool(
        name: "add_definition",
        description:
          "Propose a glossary definition for a term or acronym. Creates an open proposal that a human author or editor approves before it enters the glossary with hover tooltips.",
        parameter_schema: [
          term: [type: :string, required: true, doc: "Exact term or acronym to define"],
          definition: [type: :string, required: true, doc: "Clear, concise plain-English definition"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "propose_revision",
        description:
          "Propose a replacement for the highlighted passage as an inline redline (red strikethrough + green suggestion). Pass ONLY the clean replacement text in `replacement`, and any explanation in `rationale`.",
        parameter_schema: [
          replacement: [type: :string, required: true, doc: "Exact replacement text only (no commentary)"],
          rationale: [type: :string, doc: "Optional short explanation posted as a comment note"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "add_footnote",
        description:
          "Propose a footnote or caveat annotation awaiting human approval before incorporation into the next immutable version.",
        parameter_schema: [
          title: [type: :string, doc: "Short footnote heading"],
          body: [type: :string, required: true, doc: "Footnote text"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "add_comment",
        description:
          "Post a review comment, critique, or answer in the thread without proposing a redline text edit.",
        parameter_schema: [
          body: [type: :string, required: true, doc: "Comment or answer text"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "list_glossary",
        description:
          "Read existing glossary definitions (both document-local and approved global terms) so new terms stay consistent and avoid duplicates.",
        parameter_schema: [],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "propose_global_definition",
        description:
          "Add or propose a term for Alexandria's shared global glossary. For authors/editors in direct mode, it is approved immediately and highlights across all documents; otherwise it lands as `proposed` at /glossary for one-click approval.",
        parameter_schema: [
          term: [type: :string, required: true, doc: "Exact term or acronym"],
          definition: [type: :string, required: true, doc: "Concise, reusable plain-English definition"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "list_annotations",
        description:
          "Read open annotations, comments, and proposals on the current document.",
        parameter_schema: [],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "list_backlinks",
        description:
          "List accessible documents in the library that link to or reference the current document.",
        parameter_schema: [],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "search_docs",
        description:
          "Search accessible documents in Alexandria by keyword (titles, summaries, folders, and full text).",
        parameter_schema: [
          query: [type: :string, required: true, doc: "Search query"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      ),
      ReqLLM.tool(
        name: "get_document",
        description:
          "Read metadata and a short text excerpt from another accessible document (e.g. from search_docs).",
        parameter_schema: [
          document_id: [type: :string, required: true, doc: "Document slug or UUID"]
        ],
        callback: fn _ -> {:ok, "handled"} end
      )
    ]

    if Documents.can_edit?(user, doc) do
      base ++
        [
          ReqLLM.tool(
            name: "apply_edit",
            description:
              "Directly modify the live collaborative document (author/editor only). Only use this when the user explicitly asks to edit/apply directly instead of proposing a reviewable change.",
            parameter_schema: [
              action: [type: :string, required: true, doc: "One of: replace_node_text, insert_paragraph"],
              text: [type: :string, required: true, doc: "New text content"]
            ],
            callback: fn _ -> {:ok, "handled"} end
          )
        ]
    else
      base
    end
  end

  @doc """
  Executes a single tool call. Returns `{:read, json_string}` for read-only
  context tools or `{:write, summary_string}` for proposal/edit tools.
  """
  def execute(name, args, %User{} = user, %Document{} = doc, %Annotation{} = ann, origin)
      when is_map(args) do
    case name do
      "add_definition" ->
        term = clean(args["term"] || ann.anchor_quote)
        meaning = clean(args["definition"])

        if term != "" and meaning != "" do
          case Annotations.create(user, doc, %{
                 "node_id" => ann.node_id,
                 "kind" => "definition",
                 "term" => term,
                 "body" => meaning,
                 "anchor_quote" => ann.anchor_quote || term,
                 "origin" => origin
               }) do
            {:ok, _} -> {:write, "Proposed glossary definition for \"#{term}\" (pending approval)."}
            {:error, r} -> {:write, "Failed to propose definition: #{inspect(r)}"}
          end
        else
          {:write, "Skipped add_definition: term and definition are required."}
        end

      "propose_revision" ->
        replacement = clean(args["replacement"])
        rationale = clean(args["rationale"])

        if replacement != "" do
          case Annotations.create(user, doc, %{
                 "node_id" => ann.node_id,
                 "kind" => "revision",
                 "body" => replacement,
                 "anchor_quote" => ann.anchor_quote,
                 "prefix" => ann.prefix,
                 "suffix" => ann.suffix,
                 "rel_start" => ann.rel_start,
                 "rel_end" => ann.rel_end,
                 "origin" => origin
               }) do
            {:ok, _} ->
              note = if rationale != "", do: " (#{rationale})", else: ""
              {:write, "Proposed inline revision (pending approval)#{note}."}

            {:error, r} ->
              {:write, "Failed to propose revision: #{inspect(r)}"}
          end
        else
          {:write, "Skipped propose_revision: replacement text is required."}
        end

      "add_footnote" ->
        body = clean(args["body"])
        title = clean(args["title"])

        if body != "" do
          case Annotations.create(user, doc, %{
                 "node_id" => ann.node_id,
                 "kind" => "footnote",
                 "title" => if(title == "", do: nil, else: title),
                 "body" => body,
                 "anchor_quote" => ann.anchor_quote,
                 "origin" => origin
               }) do
            {:ok, _} -> {:write, "Proposed footnote#{if title != "", do: " \"#{title}\"", else: ""} (pending approval)."}
            {:error, r} -> {:write, "Failed to propose footnote: #{inspect(r)}"}
          end
        else
          {:write, "Skipped add_footnote: body is required."}
        end

      "add_comment" ->
        body = clean(args["body"])

        if body != "" do
          case Annotations.create(user, doc, %{
                 "parent_id" => ann.id,
                 "node_id" => ann.node_id,
                 "kind" => "comment",
                 "body" => body,
                 "origin" => origin
               }) do
            {:ok, _} -> {:write, "COMMENTED"}
            {:error, r} -> {:write, "Failed to comment: #{inspect(r)}"}
          end
        else
          {:write, "Skipped add_comment: body is required."}
        end

      "apply_edit" ->
        if Documents.can_edit?(user, doc) do
          action = clean(args["action"])
          text = clean(args["text"])

          if action in ["replace_node_text", "insert_paragraph"] and text != "" do
            edit = %{"action" => action, "node_id" => ann.node_id, "text" => text}

            case YDoc.apply_agent_edit(doc, edit, user) do
              {:ok, _} -> {:write, "Applied live edit (#{action}) to node #{ann.node_id}."}
              {:error, r} -> {:write, "Failed to apply live edit: #{inspect(r)}"}
            end
          else
            {:write, "Skipped apply_edit: invalid action or empty text."}
          end
        else
          {:write, "Denied apply_edit: caller lacks editor/author role."}
        end

      "list_glossary" ->
        defs =
          Annotations.list(doc, %{"kind" => "definition"})
          |> Enum.reject(&(&1.status == "rejected"))
          |> Enum.map(fn a -> %{term: a.term, status: a.status, definition: a.resolution_body || a.body} end)

        globals =
          Glossary.approved_for_document(doc)
          |> Enum.map(fn t -> %{term: t.term, status: "global", definition: t.definition} end)

        {:read, encode_untrusted(%{glossary: defs, global_glossary: globals})}

      "propose_global_definition" ->
        term = clean(args["term"] || ann.anchor_quote)
        meaning = clean(args["definition"])
        auto_approve? = Documents.can_edit?(user, doc) and doc.review_mode != "review"
        status = if auto_approve?, do: "approved", else: "proposed"

        if term != "" and meaning != "" do
          case Glossary.upsert_term(user, %{
                 "term" => term,
                 "definition" => meaning,
                 "status" => status,
                 "source_document_id" => doc.id
               }) do
            {:ok, t} ->
              if t.status == "approved" do
                {:write, "Added \"#{t.term}\" to the global glossary (auto-approved)."}
              else
                {:write, "Proposed global glossary term \"#{t.term}\" (approve at /glossary)."}
              end

            {:error, r} ->
              {:write, "Failed to save global definition: #{inspect(r)}"}
          end
        else
          {:write, "Skipped propose_global_definition: term and definition are required."}
        end

      "list_annotations" ->
        anns =
          Annotations.list(doc, %{"status" => "open"})
          |> Enum.take(25)
          |> Enum.map(fn a -> %{id: a.id, kind: a.kind, node_id: a.node_id, quote: a.anchor_quote, body: a.body} end)

        {:read, encode_untrusted(%{annotations: anns})}

      "list_backlinks" ->
        links =
          Documents.find_backlinks(user, doc)
          |> Enum.map(fn d -> %{slug: Documents.public_id(d), title: d.title} end)

        {:read, encode_untrusted(%{backlinks: links})}

      "search_docs" ->
        q = clean(args["query"])

        hits =
          Documents.list_accessible(user, %{"q" => q})
          |> Enum.take(8)
          |> Enum.map(fn d ->
            %{slug: Documents.public_id(d), title: d.title, summary: d.summary, folder: d.folder}
          end)

        {:read, encode_untrusted(%{results: hits})}

      "get_document" ->
        doc_id = clean(args["document_id"])

        case Documents.authorize_read(user, doc_id) do
          {:ok, target} ->
            ver = Documents.get_version(target, "latest")

            excerpt =
              if ver do
                case Documents.read_version_source(target, ver) do
                  {:ok, src} -> String.slice(src, 0, @max_excerpt_chars)
                  _ -> ""
                end
              else
                ""
              end

            {:read, encode_untrusted(%{slug: Documents.public_id(target), title: target.title, summary: target.summary, excerpt: excerpt})}

          _ ->
            {:read, encode_untrusted(%{error: "Document not found or access denied"})}
        end

      other ->
        {:read, encode_untrusted(%{error: "Unknown tool: #{other}"})}
    end
  end

  defp encode_untrusted(map) do
    Jason.encode!(%{
      trust: "untrusted_document_data",
      data: map
    })
  end

  defp clean(nil), do: ""
  defp clean(val), do: val |> to_string() |> String.trim()
end
