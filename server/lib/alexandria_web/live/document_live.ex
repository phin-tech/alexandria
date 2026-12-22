defmodule AlexandriaWeb.DocumentLive do
  @moduledoc """
  Primary interactive Reader Mode (`/documents/:id` and `/documents/:id/v/:version`).

  Renders normalized Document AST v1.0 via controlled HEEx components (zero `raw/1`)
  with Mermaid SVGs served as isolated `<img>` documents, glossary and
  accepted-definition hover tooltips (on both `<term>` tags and plain strings),
  and Notion/Google Docs-style inline margin annotation bubbles with threaded
  replies, proposal review (accept/revise/reject), and one-click incorporation.

  Admin controls (version history, RBAC collaborators, visibility toggle,
  SHA-256 metadata, artifacts, CLI snippets) live at `/documents/:id/manage`.
  """

  use Phoenix.LiveView, layout: {AlexandriaWeb.Layouts, :reader}

  import AlexandriaWeb.CoreComponents
  import AlexandriaWeb.ReaderComponents

  use Phoenix.VerifiedRoutes,
    endpoint: AlexandriaWeb.Endpoint,
    router: AlexandriaWeb.Router,
    statics: AlexandriaWeb.static_paths()

  alias Alexandria.{Annotations, Documents, Publishing, YDoc}
  alias AlexandriaWeb.ReportComponents

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns[:current_user]
    id = params["id"]
    ver_param = params["version"] || "latest"

    case Documents.authorize_read(user, id) do
      {:ok, doc} ->
        versions = Documents.list_versions(doc)
        version = Documents.get_version(doc, ver_param)

        cond do
          is_nil(version) ->
            {:ok,
             socket
             |> put_flash(:error, "Version not found.")
             |> redirect(to: ~p"/documents/#{Documents.public_id(doc)}")}

          doc.kind == "html" ->
            role = Documents.role_for(user, doc)
            topic = YDoc.topic(doc)
            if connected?(socket), do: Phoenix.PubSub.subscribe(Alexandria.PubSub, topic)
            {:ok, ReportComponents.assign_report(socket, doc, version, versions, role), layout: {AlexandriaWeb.Layouts, :editor}}

          true ->
            role = Documents.role_for(user, doc)
            ast = load_ast(version)

            {:ok,
             socket
             |> assign(:html_report?, false)
             |> assign(:page_title, "#{version.title} (v#{version.version})")
             |> assign(:doc, doc)
             |> assign(:pub_id, Documents.public_id(doc))
             |> assign(:version, version)
             |> assign(:versions, versions)
             |> assign(:ast, ast)
             |> assign(:role, role)
             |> assign(:role_name, Documents.role_name(role))
             |> assign(:can_comment, role in [:author, :editor, :commenter])
             |> assign(:can_edit, role in [:author, :editor])
             |> assign(:via_uuid, is_binary(doc.slug) and doc.slug != "" and id != doc.slug)
             |> assign(:active_node, nil)
             |> assign(:composer_node, nil)
             |> assign(:composer_kind, "comment")
             |> assign(:composer_quote, nil)
             |> assign(:revising_id, nil)
             |> assign(:replying_id, nil)
             |> assign_annotations(doc, ast)}
        end

      {:error, :forbidden} ->
        {:ok,
         socket
         |> put_flash(:error, "You do not have permission to view this private document.")
         |> redirect(to: ~p"/")}

      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, "Document not found.")
         |> redirect(to: ~p"/")}
    end
  end

  defp load_ast(version) do
    with {:ok, raw} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(raw) do
      ast
    else
      _ -> %{"id" => "doc", "title" => version.title, "sections" => [], "references" => []}
    end
  end

  defp assign_annotations(socket, doc, ast) do
    all =
      doc
      |> Annotations.list(%{})
      |> Enum.reject(&(&1.status == "rejected"))
      |> then(&Documents.redact_for(socket.assigns[:current_user], &1))

    threads = group_threads(all)
    threads_by_node = Enum.group_by(threads, & &1.root.node_id)
    node_ids = ast |> Annotations.extract_node_ids() |> Enum.map(&elem(&1, 0)) |> MapSet.new()
    orphan_threads = Enum.reject(threads, fn t -> MapSet.member?(node_ids, t.root.node_id) end)

    socket
    |> assign(:annotations, all)
    |> assign(:threads_by_node, threads_by_node)
    |> assign(:orphan_threads, orphan_threads)
    |> assign(:open_count, Annotations.count_open(doc))
    |> assign(:incorporatable_count, Annotations.count_incorporatable(doc))
    |> assign(:glossary, build_glossary(ast, all))
  end

  # ---------------------------------------------------------------------------
  # Inline Bubble & Popover Events
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("report_" <> _ = event, params, socket) do
    ReportComponents.handle_report_event(event, params, socket)
  end

  @impl true
  def handle_event("toggle_node", %{"node-id" => node_id}, socket) do
    next = if socket.assigns.active_node == node_id, do: nil, else: node_id

    {:noreply,
     socket
     |> assign(:active_node, next)
     |> assign(:composer_node, nil)
     |> assign(:revising_id, nil)
     |> assign(:replying_id, nil)}
  end

  @impl true
  def handle_event("open_composer", %{"node-id" => node_id}, socket) do
    if socket.assigns.can_comment do
      {:noreply,
       socket
       |> assign(:active_node, node_id)
       |> assign(:composer_node, node_id)
       |> assign(:composer_kind, "comment")
       |> assign(:composer_quote, nil)
       |> assign(:revising_id, nil)
       |> assign(:replying_id, nil)}
    else
      {:noreply, put_flash(socket, :error, "Sign in with commenter role or higher to annotate.")}
    end
  end

  @impl true
  def handle_event("open_selection_composer", %{"node_id" => node_id, "quote" => quote_text}, socket) do
    if socket.assigns.can_comment do
      clean_quote = quote_text |> to_string() |> String.trim() |> String.slice(0, 1000)

      {:noreply,
       socket
       |> assign(:active_node, node_id)
       |> assign(:composer_node, node_id)
       |> assign(:composer_kind, "comment")
       |> assign(:composer_quote, if(clean_quote == "", do: nil, else: clean_quote))
       |> assign(:revising_id, nil)
       |> assign(:replying_id, nil)}
    else
      {:noreply, put_flash(socket, :error, "Sign in with commenter role or higher to annotate.")}
    end
  end

  @impl true
  def handle_event("change_composer_kind", %{"kind" => kind}, socket) do
    {:noreply, assign(socket, :composer_kind, kind)}
  end

  @impl true
  def handle_event("close_composer", _params, socket) do
    {:noreply, socket |> assign(:composer_node, nil) |> assign(:composer_quote, nil)}
  end

  @impl true
  def handle_event("close_popover", _params, socket) do
    {:noreply,
     socket
     |> assign(:active_node, nil)
     |> assign(:composer_node, nil)
     |> assign(:composer_quote, nil)
     |> assign(:revising_id, nil)
     |> assign(:replying_id, nil)}
  end

  @impl true
  def handle_event("open_revise", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:revising_id, id) |> assign(:replying_id, nil)}
  end

  @impl true
  def handle_event("open_reply", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:replying_id, id) |> assign(:revising_id, nil)}
  end

  @impl true
  def handle_event("cancel_inline", _params, socket) do
    {:noreply, socket |> assign(:revising_id, nil) |> assign(:replying_id, nil)}
  end

  # ---------------------------------------------------------------------------
  # Annotation CRUD & Review Events
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("create_annotation", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    attrs = %{
      "node_id" => params["node_id"],
      "anchor_quote" => params["anchor_quote"],
      "kind" => params["kind"] || "comment",
      "term" => params["term"],
      "title" => params["title"],
      "body" => params["body"],
      "version" => socket.assigns.version.version
    }

    case Annotations.create(user, doc, attrs) do
      {:ok, ann} ->
        {:noreply,
         socket
         |> assign(:composer_node, nil)
         |> assign(:composer_quote, nil)
         |> assign(:active_node, ann.node_id)
         |> assign_annotations(doc, socket.assigns.ast)
         |> put_flash(:info, "Added #{ann.kind}.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Not authorized to annotate.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "Check required fields (definitions require a term).")}
    end
  end

  @impl true
  def handle_event("submit_reply", %{"parent_id" => parent_id, "node_id" => node_id, "body" => body}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    attrs = %{
      "parent_id" => parent_id,
      "node_id" => node_id,
      "kind" => "comment",
      "body" => body,
      "version" => socket.assigns.version.version
    }

    case Annotations.create(user, doc, attrs) do
      {:ok, _reply} ->
        {:noreply,
         socket
         |> assign(:replying_id, nil)
         |> assign_annotations(doc, socket.assigns.ast)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not post reply.")}
    end
  end

  @impl true
  def handle_event("review_annotation", %{"id" => id, "status" => status}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Annotations.get(doc, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Annotation not found.")}

      ann ->
        case Annotations.review(user, doc, ann, %{"status" => status}) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> assign(:revising_id, nil)
             |> assign_annotations(doc, socket.assigns.ast)
             |> put_flash(:info, "Marked #{status}.")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, "Only authors and editors can review proposals.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not update proposal.")}
        end
    end
  end

  @impl true
  def handle_event("submit_revise", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Annotations.get(doc, params["annotation_id"]) do
      nil ->
        {:noreply, put_flash(socket, :error, "Annotation not found.")}

      ann ->
        attrs = %{
          "status" => "revised",
          "resolution_term" => params["resolution_term"],
          "resolution_title" => params["resolution_title"],
          "resolution_body" => params["resolution_body"],
          "reviewer_note" => params["reviewer_note"]
        }

        case Annotations.review(user, doc, ann, attrs) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> assign(:revising_id, nil)
             |> assign_annotations(doc, socket.assigns.ast)
             |> put_flash(:info, "Saved revised proposal.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not save revision.")}
        end
    end
  end

  @impl true
  def handle_event("delete_annotation", %{"id" => id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Annotations.get(doc, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Annotation not found.")}

      ann ->
        case Annotations.delete(user, doc, ann) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign_annotations(doc, socket.assigns.ast)
             |> put_flash(:info, "Annotation deleted.")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, "Not authorized to delete.")}
        end
    end
  end

  @impl true
  def handle_event("incorporate", _params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Publishing.incorporate_proposals(user, doc) do
      {:ok, %{document: updated_doc, version: new_ver, incorporated_count: count}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Incorporated #{count} proposal(s) into v#{new_ver.version}.")
         |> redirect(to: ~p"/documents/#{Documents.public_id(updated_doc)}/v/#{new_ver.version}")}

      {:error, :no_eligible_proposals} ->
        {:noreply, put_flash(socket, :error, "No accepted or revised proposals to incorporate.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only authors and editors can incorporate proposals.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Incorporation failed: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_info({:annotations_updated, doc_id}, socket) do
    if socket.assigns[:html_report?] and doc_id == socket.assigns.doc.id do
      {:noreply, assign(socket, :report_comments, ReportComponents.list_document_comments(socket.assigns.doc, socket.assigns[:current_user]))}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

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
    <nav class="r-topbar" aria-label="Document reader bar">
      <div class="r-topbar-inner">
        <div class="r-topbar-left">
          <a href={~p"/"} class="r-back-link">← Library</a>
          <span class="r-topbar-sep"></span>
          <span class="r-topbar-title"><%= @version.title %></span>
          <span class="r-topbar-ver">v<%= @version.version %></span>
          <.visibility_badge visibility={@doc.visibility} />
          <.role_badge :if={@role_name} role={@role_name} />
        </div>
        <div class="r-topbar-right">
          <span :if={@via_uuid} class="r-canonical-hint">
            <a href={~p"/documents/#{@doc.slug}"}>/<%= @doc.slug %></a>
          </span>
          <button
            :if={@can_edit and @incorporatable_count > 0}
            type="button"
            phx-click="incorporate"
            class="btn btn-primary btn-sm"
          >
            Incorporate <%= @incorporatable_count %> into v<%= @doc.latest_version + 1 %>
          </button>
          <span :if={@open_count > 0} class="r-open-pill" title="Open annotations">
            <%= @open_count %> open
          </span>
          <a :if={@can_edit} href={~p"/documents/#{@pub_id}/edit"} class="btn btn-sm">
            Edit
          </a>
          <a href={~p"/documents/#{@pub_id}/manage"} class="btn btn-sm">
            Manage →
          </a>
          <button type="button" class="theme-toggle" data-theme-toggle title="Theme: System" aria-label="Switch theme">◐</button>
        </div>
      </div>
    </nav>

    <div
      class="r-canvas"
      id="reader-canvas"
      phx-hook="SelectionAnnotate"
      data-can-comment={to_string(@can_comment)}
    >
      <.reader_document
        ast={@ast}
        pub_id={@pub_id}
        doc_id={@doc.id}
        version_num={@version.version}
        glossary={@glossary}
        threads_by_node={@threads_by_node}
        active_node={@active_node}
        composer_node={@composer_node}
        composer_kind={@composer_kind}
        composer_quote={@composer_quote}
        revising_id={@revising_id}
        replying_id={@replying_id}
        can_comment={@can_comment}
        can_edit={@can_edit}
        current_user={@current_user}
        orphan_threads={@orphan_threads}
      />
    </div>
    """
  end
end
