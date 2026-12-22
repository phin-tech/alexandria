defmodule AlexandriaWeb.DocumentEditLive do
  @moduledoc """
  Collaborative Notion/Google Docs-style editor (`/documents/:id/edit`).

  Mounts the TipTap v3 + Svelte 5 + Yjs editor bundle (`window.AlexandriaEditor`)
  synced over `/collab` (`AlexandriaWeb.CollabChannel` + `y_ex`).

  - Authors and editors can edit content live, drag-reorder blocks, use `/`
    commands, edit Mermaid diagrams with live preview, and publish XSD-validated
    snapshots via `POST /api/v1/documents/:id/draft/publish_xml`.
  - Commenters can open the editor in read-only Y.Doc mode with full
    `Y.RelativePosition`-anchored inline comments and replies.
  """

  use Phoenix.LiveView, layout: {AlexandriaWeb.Layouts, :editor}

  use Phoenix.VerifiedRoutes,
    endpoint: AlexandriaWeb.Endpoint,
    router: AlexandriaWeb.Router,
    statics: AlexandriaWeb.static_paths()

  alias Alexandria.{Annotations, Documents, Glossary, YDoc}
  alias AlexandriaWeb.ReportComponents

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns[:current_user]
    required = if(socket.assigns[:live_action] == :edit, do: :comment, else: :read)

    case Documents.authorize_role(user, id, required) do
      {:ok, doc, role} ->
        version = Documents.get_version(doc, "latest")
        topic = YDoc.topic(doc)

        if connected?(socket) do
          Phoenix.PubSub.subscribe(Alexandria.PubSub, topic)
          Glossary.subscribe()
        end

        if doc.kind == "html" and not is_nil(version) do
          versions = Documents.list_versions(doc)
          {:ok, ReportComponents.assign_report(socket, doc, version, versions, role)}
        else
          ast = load_ast(doc, version)
          pub_id = Documents.public_id(doc)
          annotations = serialized_annotations(doc, user)
          global_glossary = Glossary.approved_for_document(doc) |> Glossary.to_editor_entries()

          user_payload =
            if user do
              %{id: user.id, name: user.name || user.email}
            else
              %{id: "anon", name: "Viewer"}
            end

          config = %{
            docId: doc.id,
            pubId: pub_id,
            role: Documents.role_name(role),
            user: user_payload,
            socketUrl: "/collab",
            version: if(version, do: version.version, else: doc.latest_version),
            initialAst: ast,
            annotations: annotations,
            globalGlossary: global_glossary,
            useGlobalGlossary: doc.use_global_glossary != false,
            backUrl: ~p"/",
            manageUrl: ~p"/documents/#{pub_id}/manage",
            draft: draft_payload(doc)
          }

          {:ok,
           socket
           |> assign(:load_editor, true)
           |> assign(:html_report?, false)
           |> assign(:page_title, doc.title)
           |> assign(:doc, doc)
           |> assign(:pub_id, pub_id)
           |> assign(:topic, topic)
           |> assign(:version, version)
           |> assign(:role, role)
           |> assign(:role_name, Documents.role_name(role))
           |> assign(:tabs, Documents.list_sibling_tabs(user, doc))
           |> assign(:editor_config_json, Jason.encode!(config))}
        end

      {:error, :unauthorized} ->
        {:ok,
         socket
         |> put_flash(:error, "Sign in to open the collaborative editor.")
         |> redirect(to: ~p"/login")}

      {:error, :forbidden} ->
        {:ok,
         socket
         |> put_flash(:error, if(required == :comment, do: "You need commenter role or higher to open the editor.", else: "You do not have permission to view this private document."))
         |> redirect(to: if(required == :comment, do: ~p"/documents/#{id}", else: ~p"/"))}

      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, "Document not found.")
         |> redirect(to: ~p"/")}
    end
  end

  # ---------------------------------------------------------------------------
  # Live PubSub Sync for Annotations
  # ---------------------------------------------------------------------------

  @impl true
  def handle_info({:annotations_updated, doc_id}, socket) do
    if doc_id == socket.assigns.doc.id do
      if socket.assigns[:html_report?] do
        {:noreply, assign(socket, :report_comments, ReportComponents.list_document_comments(socket.assigns.doc, socket.assigns[:current_user]))}
      else
        {:noreply,
         push_event(socket, "annotations_updated", %{
           annotations: serialized_annotations(socket.assigns.doc, socket.assigns[:current_user])
         })}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:glossary_updated, socket) do
    doc = Documents.get_document(socket.assigns.doc.id) || socket.assigns.doc

    if socket.assigns[:html_report?] do
      {:noreply, assign(socket, :doc, doc)}
    else
      entries = Glossary.approved_for_document(doc) |> Glossary.to_editor_entries()
      {:noreply, push_event(socket, "global_glossary_updated", %{globalGlossary: entries})}
    end
  end

  @impl true
  def handle_info({:version_published, _doc_id}, %{assigns: %{html_report?: false}} = socket) do
    case Documents.get_document(socket.assigns.doc.id) do
      nil ->
        {:noreply, socket}

      doc ->
        draft = draft_payload(doc)
        # Comments keep pointing at the version whose content is on screen.
        version = if draft.stale, do: socket.assigns.version, else: Documents.get_version(doc, "latest")

        {:noreply,
         socket
         |> assign(doc: doc, version: version)
         |> push_event("version_published", %{version: doc.latest_version, draft: draft})}
    end
  end

  @impl true
  def handle_info({:draft_reset, _doc_id}, socket), do: {:noreply, push_event(socket, "draft_reset", %{})}

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  # ---------------------------------------------------------------------------
  # Annotation Callbacks from TipTapEditor Hook
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("editor_create_annotation", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    ver_num = if(socket.assigns.version, do: socket.assigns.version.version, else: doc.latest_version)

    attrs = %{
      "node_id" => params["node_id"],
      "kind" => params["kind"] || "comment",
      "body" => params["body"],
      "title" => params["title"],
      "term" => params["term"],
      "anchor_quote" => params["anchor_quote"],
      "prefix" => params["prefix"],
      "suffix" => params["suffix"],
      "rel_start" => params["rel_start"],
      "rel_end" => params["rel_end"],
      "version" => ver_num
    }

    case Annotations.create(user, doc, attrs) do
      {:ok, ann} ->
        # Re-read doc.review_mode so toggles in Manage take effect immediately
        fresh_doc = Documents.get_document(doc.id) || doc

        ann =
          if fresh_doc.review_mode != "review" and socket.assigns.role in [:author, :editor] and
               ann.kind in ["definition", "revision"] do
            case Annotations.review(user, fresh_doc, ann, %{"status" => "accepted"}) do
              {:ok, accepted} -> accepted
              _ -> ann
            end
          else
            ann
          end

        if params["save_global"] == true and ann.kind == "definition" and
             ann.status in ["accepted", "revised"] and
             socket.assigns.role in [:author, :editor] do
          _ = Glossary.promote_annotation(user, fresh_doc, ann)
        end

        ann = Alexandria.Repo.preload(ann, [:author, :reviewer])
        broadcast_annotations(socket.assigns.topic, doc.id)
        {:reply, %{ok: true, annotation: serialize_annotation(ann)}, assign(socket, :doc, fresh_doc)}

      {:error, :forbidden} ->
        {:reply, %{ok: false, error: "Not authorized to comment."}, socket}

      {:error, %Ecto.Changeset{} = cs} ->
        {:reply, %{ok: false, error: format_changeset_error(cs)}, socket}
    end
  end

  @impl true
  def handle_event("editor_reply_annotation", %{"parent_id" => parent_id, "node_id" => node_id, "body" => body}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    ver_num = if(socket.assigns.version, do: socket.assigns.version.version, else: doc.latest_version)

    attrs = %{
      "parent_id" => parent_id,
      "node_id" => node_id,
      "kind" => "comment",
      "body" => body,
      "version" => ver_num
    }

    case Annotations.create(user, doc, attrs) do
      {:ok, reply} ->
        reply = Alexandria.Repo.preload(reply, [:author, :reviewer])
        broadcast_annotations(socket.assigns.topic, doc.id)
        {:reply, %{ok: true, annotation: serialize_annotation(reply)}, socket}

      {:error, :forbidden} ->
        {:reply, %{ok: false, error: "Not authorized to reply."}, socket}

      {:error, %Ecto.Changeset{} = cs} ->
        {:reply, %{ok: false, error: format_changeset_error(cs)}, socket}
    end
  end

  @impl true
  def handle_event("editor_review_annotation", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Annotations.get(doc, params["id"]) do
      nil ->
        {:reply, %{ok: false, error: "Annotation not found."}, socket}

      ann ->
        attrs = %{
          "status" => params["status"],
          "resolution_term" => params["resolution_term"],
          "resolution_title" => params["resolution_title"],
          "resolution_body" => params["resolution_body"],
          "reviewer_note" => params["reviewer_note"]
        }

        case Annotations.review(user, doc, ann, attrs) do
          {:ok, updated} ->
            if params["promote_global"] == true and updated.kind == "definition" and
                 updated.status in ["accepted", "revised"] do
              _ = Glossary.promote_annotation(user, doc, updated)
            end

            updated = Alexandria.Repo.preload(updated, [:author, :reviewer])
            broadcast_annotations(socket.assigns.topic, doc.id)
            {:reply, %{ok: true, annotation: serialize_annotation(updated)}, socket}

          {:error, :forbidden} ->
            {:reply, %{ok: false, error: "Only authors and editors can review annotations."}, socket}

          {:error, %Ecto.Changeset{} = cs} ->
            {:reply, %{ok: false, error: format_changeset_error(cs)}, socket}
        end
    end
  end

  @impl true
  def handle_event("editor_delete_annotation", %{"id" => id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Annotations.get(doc, id) do
      nil ->
        {:reply, %{ok: false, error: "Annotation not found."}, socket}

      ann ->
        case Annotations.delete(user, doc, ann) do
          {:ok, _} ->
            broadcast_annotations(socket.assigns.topic, doc.id)
            {:reply, %{ok: true}, socket}

          {:error, :forbidden} ->
            {:reply, %{ok: false, error: "Not authorized to delete."}, socket}
        end
    end
  end

  @impl true
  def handle_event("editor_reset_draft", %{"revision" => revision}, socket) when is_integer(revision) do
    doc = Documents.get_document(socket.assigns.doc.id)

    if doc && Documents.can_edit?(socket.assigns[:current_user], doc) do
      case YDoc.reset_draft(doc, revision) do
        # Every open page, this one included, is told to reload.
        :ok -> {:reply, %{ok: true}, socket}
        {:error, :stale_draft} -> {:reply, %{ok: true}, push_event(socket, "draft_reset", %{})}
      end
    else
      {:reply, %{ok: false, error: "Only editors can discard the draft."}, socket}
    end
  end

  @impl true
  def handle_event("editor_promote_global", %{"id" => id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    cond do
      is_nil(user) ->
        {:reply, %{ok: false, error: "Sign in to promote global definitions."}, socket}

      true ->
        case Annotations.get(doc, id) do
          nil ->
            {:reply, %{ok: false, error: "Definition not found."}, socket}

          ann ->
            case Glossary.promote_annotation(user, doc, ann) do
              {:ok, term} ->
                {:reply, %{ok: true, term: Glossary.serialize_term(term)}, socket}

              {:error, :forbidden} ->
                {:reply, %{ok: false, error: "This term is already approved. Only an admin or an editor of its source document can change it."}, socket}

              {:error, :not_a_definition} ->
                {:reply, %{ok: false, error: "Only definition annotations can be promoted."}, socket}

              {:error, :invalid_definition} ->
                {:reply, %{ok: false, error: "Definition needs a term and text."}, socket}

              {:error, %Ecto.Changeset{} = cs} ->
                {:reply, %{ok: false, error: format_changeset_error(cs)}, socket}
            end
        end
    end
  end

  @impl true
  def handle_event("report_" <> _ = event, params, socket) do
    ReportComponents.handle_report_event(event, params, socket)
  end

  # ---------------------------------------------------------------------------
  # Rendering
  # ---------------------------------------------------------------------------

  @impl true
  def render(%{html_report?: true} = assigns) do
    ~H"""
    <ReportComponents.html_report_viewer
      doc={@doc}
      pub_id={@pub_id}
      version={@version}
      versions={@versions}
      sandbox_url={@sandbox_url}
      role_name={@role_name}
      can_comment={@can_comment}
      current_user={@current_user}
      comments={@report_comments}
      comments_open={@comments_open}
      replying_id={@report_replying_id}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <nav :if={length(@tabs) > 1} class="ax-tab-bar" aria-label="Document tabs" style="display:flex;align-items:center;gap:0.25rem;padding:0.4rem 1rem;border-bottom:1px solid var(--border,#e2e8f0);background:var(--surface,#fff);overflow-x:auto;">
      <a
        :for={tab <- @tabs}
        href={~p"/documents/#{Documents.public_id(tab)}"}
        style={"padding:0.3rem 0.75rem;border-radius:6px;font-size:0.84rem;text-decoration:none;white-space:nowrap;#{if tab.id == @doc.id, do: "background:var(--accent-bg,#eff6ff);color:var(--accent,#1d4ed8);font-weight:600;", else: "color:var(--ink-muted,#64748b);"}"}
      >
        <%= tab.title %>
      </a>
      <a :if={@role in [:author, :editor]} href={~p"/documents/#{@pub_id}/manage#subpages"} style="padding:0.3rem 0.6rem;font-size:0.8rem;color:var(--ink-muted,#64748b);text-decoration:none;white-space:nowrap;">+ Tab</a>
    </nav>
    <div id="tiptap-editor-config" data-config={@editor_config_json} hidden></div>
    <div
      id={"tiptap-editor-#{@doc.id}"}
      phx-hook="TipTapEditor"
      phx-update="ignore"
      data-config-id="tiptap-editor-config"
    >
      <div class="ax-editor-loading">Loading collaborative editor…</div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp load_ast(doc, nil) do
    %{
      "version" => "1.0",
      "id" => Documents.public_id(doc),
      "lang" => "en",
      "title" => doc.title || "Untitled Document",
      "subtitle" => doc.subtitle,
      "meta" => %{"status" => doc.status || "draft", "tags" => doc.tags || []},
      "sections" => [],
      "references" => []
    }
  end

  defp load_ast(doc, version) do
    with {:ok, raw} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(raw) do
      ast
    else
      _ -> load_ast(doc, nil)
    end
  end

  # `base_ast` lets the editor tell whether an outdated draft has edits of its own.
  defp draft_payload(doc) do
    case YDoc.draft_status(doc) do
      {:ok, %{stale?: true} = draft} ->
        base = Documents.get_version(doc, draft.base_version)
        %{revision: draft.revision, stale: true, base_ast: base && load_ast(doc, base)}

      {:ok, draft} ->
        %{revision: draft.revision, stale: false}

      {:error, _} ->
        %{revision: 0, stale: false}
    end
  end

  defp serialized_annotations(doc, viewer) do
    viewer
    |> Documents.redact_for(Annotations.list(doc, %{}))
    |> Enum.reject(&(&1.status == "rejected"))
    |> Enum.map(&serialize_annotation/1)
  end

  defp serialize_annotation(a) do
    origin_label =
      case a.origin do
        %{"agent" => agent} when is_binary(agent) and agent != "" -> agent
        %{"client" => client} when is_binary(client) and client != "" -> client
        _ -> nil
      end

    %{
      id: a.id,
      node_id: a.node_id,
      kind: a.kind,
      status: a.status,
      anchor_quote: a.anchor_quote,
      prefix: a.prefix,
      suffix: a.suffix,
      rel_start: a.rel_start,
      rel_end: a.rel_end,
      term: a.term,
      title: a.title,
      body: a.body,
      resolution_body: a.resolution_body,
      author_label: Annotations.author_label(a),
      origin_label: origin_label,
      parent_id: a.parent_id,
      created_at: if(a.inserted_at, do: DateTime.to_iso8601(a.inserted_at), else: nil)
    }
  end

  defp broadcast_annotations(topic, doc_id) do
    Phoenix.PubSub.broadcast(Alexandria.PubSub, topic, {:annotations_updated, doc_id})
  end

  defp format_changeset_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end
end
