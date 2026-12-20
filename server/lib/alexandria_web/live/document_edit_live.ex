defmodule AlexandriaWeb.DocumentEditLive do
  @moduledoc """
  V3 Notion / Google Docs-style Live Document Editor (`/documents/:id/edit`).

  Looks identical to Reader Mode — click any title, heading, paragraph,
  comparison, definition, callout, quote, or code block to type directly.
  Changes auto-save silently to the supervised `Grove.Tree` CRDT room on blur
  and pause, sync across tabs via `Phoenix.PubSub`, and track live collaborators
  with `Phoenix.Presence`.
  """

  use Phoenix.LiveView, layout: {AlexandriaWeb.Layouts, :reader}

  use Phoenix.VerifiedRoutes,
    endpoint: AlexandriaWeb.Endpoint,
    router: AlexandriaWeb.Router,
    statics: AlexandriaWeb.static_paths()

  alias Alexandria.{Collaboration, Documents}
  alias AlexandriaWeb.Presence

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns[:current_user]

    case Documents.authorize_role(user, id, :edit) do
      {:ok, doc, role} ->
        topic = Collaboration.topic(doc)

        if connected?(socket) do
          Phoenix.PubSub.subscribe(Alexandria.PubSub, topic)

          Presence.track(self(), topic, "user:#{user.id}:#{socket.id}", %{
            name: user.name || user.email,
            kind: "human",
            role: Documents.role_name(role),
            focused_node: nil
          })
        end

        {:ok, draft} = Collaboration.get_draft(user, doc)

        {:ok,
         socket
         |> assign(:page_title, "#{draft.root["title"] || doc.title}")
         |> assign(:doc, doc)
         |> assign(:pub_id, Documents.public_id(doc))
         |> assign(:topic, topic)
         |> assign(:role, role)
         |> assign(:role_name, Documents.role_name(role))
         |> assign(:draft, draft)
         |> assign(:presence, Collaboration.list_presence(doc))
         |> assign(:save_state, :saved)
         |> assign(:editing_diagram, nil)
         |> assign(:insert_menu_open, false)
         |> assign(:insert_parent, default_section_id(draft.outline))}

      {:error, :unauthorized} ->
        {:ok,
         socket
         |> put_flash(:error, "Sign in with author or editor role to edit.")
         |> redirect(to: ~p"/login")}

      {:error, :forbidden} ->
        {:ok,
         socket
         |> put_flash(:error, "Only authors and editors can edit this document.")
         |> redirect(to: ~p"/documents/#{id}")}

      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, "Document not found.")
         |> redirect(to: ~p"/")}
    end
  end

  @impl true
  def handle_info({:draft_updated, _doc_id, snapshot}, socket) do
    draft = Map.put(snapshot, :presence, Collaboration.list_presence(socket.assigns.doc))
    {:noreply, socket |> assign(:draft, draft) |> assign(:save_state, :saved)}
  end

  @impl true
  def handle_info({:draft_published, _doc_id, new_ver}, socket) do
    doc = Documents.get_document(socket.assigns.doc.id)

    {:noreply,
     socket
     |> assign(:doc, doc)
     |> put_flash(:info, "Published version #{new_ver}.")}
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    {:noreply, assign(socket, :presence, Collaboration.list_presence(socket.assigns.doc))}
  end

  # Inline auto-save from DocEditable hook (zero Submit buttons needed!)
  @impl true
  def handle_event("inline_edit", %{"node_id" => "__document__", "field" => field, "value" => value}, socket)
      when field in ["title", "subtitle", "summary_text"] do
    apply_op(socket, %{
      "op" => "update_props",
      "node_id" => "__document__",
      "props" => %{field => value}
    })
  end

  @impl true
  def handle_event("inline_edit", %{"node_id" => node_id, "field" => field, "value" => value}, socket)
      when field in ["heading", "text", "content", "plain", "technical", "label", "term", "meaning", "title", "body", "attribution", "filename", "language", "caption", "alt", "diagram_content"] do
    op =
      if field in ["plain", "technical", "label", "term", "title", "attribution", "filename", "language", "caption", "alt"] do
        %{"op" => "update_props", "node_id" => node_id, "props" => %{field => value}}
      else
        %{"op" => "update_text", "node_id" => node_id, "text" => value}
      end

    apply_op(socket, op)
  end

  @impl true
  def handle_event("change_status", %{"status" => status}, socket) do
    apply_op(socket, %{
      "op" => "update_props",
      "node_id" => "__document__",
      "props" => %{"status" => status}
    })
  end

  @impl true
  def handle_event("node_focus", %{"node_id" => node_id}, socket) do
    if connected?(socket) do
      Presence.update(self(), socket.assigns.topic, "user:#{socket.assigns.current_user.id}:#{socket.id}", fn meta ->
        Map.put(meta, :focused_node, node_id)
      end)
    end

    {:noreply, socket}
  end

  @impl true
  def handle_event("toggle_diagram_edit", %{"node-id" => node_id}, socket) do
    next = if socket.assigns.editing_diagram == node_id, do: nil, else: node_id
    {:noreply, assign(socket, :editing_diagram, next)}
  end

  @impl true
  def handle_event("save_diagram", %{"node_id" => node_id, "text" => text}, socket) do
    case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, %{
           "op" => "update_text",
           "node_id" => node_id,
           "text" => text
         }) do
      {:ok, draft} ->
        {:noreply, socket |> assign(:draft, draft) |> assign(:editing_diagram, nil) |> assign(:save_state, :saved)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not update diagram: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("move_node", %{"node-id" => node_id, "direction" => dir}, socket) do
    apply_op(socket, %{"op" => "move_node", "node_id" => node_id, "direction" => dir})
  end

  @impl true
  def handle_event("delete_node", %{"node-id" => node_id}, socket) do
    apply_op(socket, %{"op" => "delete_node", "node_id" => node_id})
  end

  @impl true
  def handle_event("toggle_insert_menu", _params, socket) do
    {:noreply, assign(socket, :insert_menu_open, not socket.assigns.insert_menu_open)}
  end

  @impl true
  def handle_event("quick_insert", %{"type" => type} = params, socket) do
    parent_id = params["parent-id"] || default_section_id(socket.assigns.draft.outline)

    {text, props} =
      case type do
        "section" -> {"New section", %{}}
        "paragraph" -> {"Start typing…", %{}}
        "code" -> {"# code here", %{"language" => "yaml", "filename" => ""}}
        "callout" -> {"Write an important note here.", %{"kind" => "note", "title" => "Note"}}
        "definition" -> {"Plain-English explanation of this term.", %{"term" => "New term"}}
        "quote" -> {"Quoted text.", %{"attribution" => ""}}
        "comparison" -> {"", %{"label" => "Comparison", "plain" => "Plain-English view.", "technical" => "Technical details."}}
        "figure" -> {"flowchart LR\n  A[Start] --> B[End]", %{"diagram_format" => "mermaid", "alt" => "Diagram"}}
        _ -> {"Start typing…", %{}}
      end

    op = %{
      "op" => "insert_block",
      "block_type" => type,
      "parent_id" => if(type == "section", do: "__document__", else: parent_id),
      "text" => text,
      "props" => props
    }

    case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, op) do
      {:ok, draft} ->
        {:noreply,
         socket
         |> assign(:draft, draft)
         |> assign(:insert_menu_open, false)
         |> assign(:save_state, :saved)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not add block: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("undo", _params, socket) do
    apply_op(socket, %{"op" => "undo"})
  end

  @impl true
  def handle_event("redo", _params, socket) do
    apply_op(socket, %{"op" => "redo"})
  end

  @impl true
  def handle_event("publish_draft", _params, socket) do
    case Collaboration.publish_draft(socket.assigns.current_user, socket.assigns.doc) do
      {:ok, %{document: updated_doc, version: new_ver}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Published version #{new_ver.version}.")
         |> redirect(to: ~p"/documents/#{Documents.public_id(updated_doc)}/v/#{new_ver.version}")}

      {:error, {:validation_failed, errors}} ->
        msg = Enum.map_join(errors, "; ", & &1.message)
        {:noreply, put_flash(socket, :error, "Fix before publishing: #{msg}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Publish failed: #{inspect(reason)}")}
    end
  end

  defp apply_op(socket, op) do
    case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, op) do
      {:ok, draft} ->
        {:noreply, socket |> assign(:draft, draft) |> assign(:save_state, :saved)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not save: #{inspect(reason)}")}
    end
  end

  defp default_section_id(outline) do
    outline
    |> Enum.filter(&(&1.type == "section"))
    |> List.last()
    |> case do
      %{id: id} -> id
      _ -> "__document__"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <nav class="r-topbar" aria-label="Document editor bar">
      <div class="r-topbar-inner">
        <div class="r-topbar-left">
          <a href={~p"/documents/#{@pub_id}"} class="r-back-link">← Done</a>
          <span class="r-topbar-sep"></span>
          <span class="nd-save-state">
            <%= if @draft.valid, do: "Saved", else: "#{length(@draft.validation_errors)} issue(s)" %>
          </span>
          <span :for={p <- @presence} class="ed-presence-chip" title="Editing now">
            <span class="ed-presence-dot"></span>
            <%= p["name"] %>
          </span>
        </div>
        <div class="r-topbar-right">
          <button type="button" phx-click="undo" disabled={not @draft.can_undo} class="nd-icon-btn" title="Undo">↩</button>
          <button type="button" phx-click="redo" disabled={not @draft.can_redo} class="nd-icon-btn" title="Redo">↪</button>
          <button type="button" phx-click="publish_draft" disabled={not @draft.valid} class="btn btn-primary btn-sm">
            Publish v<%= @doc.latest_version + 1 %>
          </button>
        </div>
      </div>
    </nav>

    <div class="r-canvas">
      <article class="r-document nd-document" id={"nd-doc-#{@doc.id}"}>
        <header class="r-header">
          <div class="r-eyebrow">
            <form phx-change="change_status" style="display:inline;">
              <select name="status" class="nd-status-select" aria-label="Document status">
                <option value="draft" selected={@draft.root["status"] == "draft"}>draft</option>
                <option value="review" selected={@draft.root["status"] == "review"}>review</option>
                <option value="published" selected={@draft.root["status"] == "published"}>published</option>
                <option value="archived" selected={@draft.root["status"] == "archived"}>archived</option>
              </select>
            </form>
            <span class="r-id-chip"><%= @pub_id %></span>
          </div>

          <h1
            id="nd-root-title"
            class="r-title nd-editable"
            contenteditable="plaintext-only"
            phx-hook="DocEditable"
            data-node-id="__document__"
            data-field="title"
            data-placeholder="Untitled document"
          ><%= @draft.root["title"] %></h1>

          <p
            id="nd-root-subtitle"
            class="r-subtitle nd-editable"
            contenteditable="plaintext-only"
            phx-hook="DocEditable"
            data-node-id="__document__"
            data-field="subtitle"
            data-placeholder="Add a subtitle…"
          ><%= @draft.root["subtitle"] %></p>

          <div
            :if={(@draft.root["summary_text"] || "") != ""}
            id="nd-root-summary"
            class="r-summary nd-editable"
            contenteditable="plaintext-only"
            phx-hook="DocEditable"
            data-node-id="__document__"
            data-field="summary_text"
            data-placeholder="Add a summary…"
          ><%= @draft.root["summary_text"] %></div>
        </header>

        <div :if={not @draft.valid} class="ed-errors" style="margin-bottom: 1.5rem;" role="alert">
          <strong>Fix before publishing:</strong>
          <ul>
            <li :for={err <- @draft.validation_errors}><%= err.message %></li>
          </ul>
        </div>

        <main class="r-body nd-body">
          <%= for node <- @draft.outline do %>
            <div class={"nd-row #{if node.type == "section", do: "nd-row-section"}"}>
              <div class="nd-gutter" aria-label="Block controls">
                <button type="button" phx-click="move_node" phx-value-node-id={node.id} phx-value-direction="up" title="Move up">↑</button>
                <button type="button" phx-click="move_node" phx-value-node-id={node.id} phx-value-direction="down" title="Move down">↓</button>
                <button type="button" phx-click="delete_node" phx-value-node-id={node.id} class="nd-gutter-del" title="Delete (undoable)">×</button>
              </div>

              <div class="nd-content">
                <%= case node.type do %>
                  <% "section" -> %>
                    <h2
                      id={"nd-#{node.id}-heading"}
                      class="r-heading nd-heading nd-editable"
                      contenteditable="plaintext-only"
                      phx-hook="DocEditable"
                      data-node-id={node.id}
                      data-field="heading"
                      data-placeholder="Section heading…"
                    ><%= node.attrs["heading"] %></h2>

                  <% "paragraph" -> %>
                    <p
                      id={"nd-#{node.id}-text"}
                      class="r-paragraph nd-editable"
                      contenteditable="plaintext-only"
                      phx-hook="DocEditable"
                      data-node-id={node.id}
                      data-field="text"
                      data-placeholder="Type something…"
                    ><%= node.attrs["text"] %></p>

                  <% "comparison" -> %>
                    <div class="r-comparison">
                      <div
                        id={"nd-#{node.id}-label"}
                        class="r-comparison-label nd-editable"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="label"
                        data-placeholder="Comparison label"
                      ><%= node.attrs["label"] %></div>
                      <div class="r-comparison-grid">
                        <div class="r-comparison-card r-comparison-plain">
                          <div class="r-comparison-head">Plain English</div>
                          <p
                            id={"nd-#{node.id}-plain"}
                            class="nd-editable"
                            contenteditable="plaintext-only"
                            phx-hook="DocEditable"
                            data-node-id={node.id}
                            data-field="plain"
                            data-placeholder="Explain plainly…"
                          ><%= node.attrs["plain"] %></p>
                        </div>
                        <div class="r-comparison-card r-comparison-tech">
                          <div class="r-comparison-head">Technical</div>
                          <p
                            id={"nd-#{node.id}-technical"}
                            class="nd-editable"
                            contenteditable="plaintext-only"
                            phx-hook="DocEditable"
                            data-node-id={node.id}
                            data-field="technical"
                            data-placeholder="Technical details…"
                          ><%= node.attrs["technical"] %></p>
                        </div>
                      </div>
                    </div>

                  <% "definition" -> %>
                    <dl class="r-definition">
                      <dt
                        id={"nd-#{node.id}-term"}
                        class="r-definition-term nd-editable"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="term"
                        data-placeholder="Term"
                      ><%= node.attrs["term"] %></dt>
                      <dd
                        id={"nd-#{node.id}-meaning"}
                        class="r-definition-meaning nd-editable"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="meaning"
                        data-placeholder="Meaning…"
                      ><%= node.attrs["meaning"] %></dd>
                    </dl>

                  <% "callout" -> %>
                    <aside class={"r-callout r-callout-#{node.attrs["kind"] || "note"}"}>
                      <div class="r-callout-head">
                        <span class="r-callout-kind"><%= node.attrs["kind"] || "note" %></span>
                        <span
                          id={"nd-#{node.id}-title"}
                          class="r-callout-title nd-editable"
                          contenteditable="plaintext-only"
                          phx-hook="DocEditable"
                          data-node-id={node.id}
                          data-field="title"
                          data-placeholder="Title…"
                        ><%= node.attrs["title"] %></span>
                      </div>
                      <p
                        id={"nd-#{node.id}-body"}
                        class="nd-editable"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="body"
                        data-placeholder="Note text…"
                      ><%= node.attrs["body"] %></p>
                    </aside>

                  <% "quote" -> %>
                    <figure class="r-quote">
                      <blockquote>
                        <p
                          id={"nd-#{node.id}-body"}
                          class="nd-editable"
                          contenteditable="plaintext-only"
                          phx-hook="DocEditable"
                          data-node-id={node.id}
                          data-field="body"
                          data-placeholder="Quote…"
                        ><%= node.attrs["body"] %></p>
                      </blockquote>
                      <figcaption
                        id={"nd-#{node.id}-attr"}
                        class="r-quote-attr nd-editable"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="attribution"
                        data-placeholder="— Attribution"
                      ><%= node.attrs["attribution"] %></figcaption>
                    </figure>

                  <% "code" -> %>
                    <figure class="r-code-block">
                      <div class="r-code-header">
                        <span
                          id={"nd-#{node.id}-filename"}
                          class="r-code-filename nd-editable"
                          contenteditable="plaintext-only"
                          phx-hook="DocEditable"
                          data-node-id={node.id}
                          data-field="filename"
                          data-placeholder="filename"
                        ><%= node.attrs["filename"] %></span>
                        <span
                          id={"nd-#{node.id}-lang"}
                          class="r-code-lang nd-editable"
                          contenteditable="plaintext-only"
                          phx-hook="DocEditable"
                          data-node-id={node.id}
                          data-field="language"
                          data-placeholder="lang"
                        ><%= node.attrs["language"] %></span>
                      </div>
                      <pre><code
                        id={"nd-#{node.id}-content"}
                        class="nd-editable nd-code-edit"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="content"
                        spellcheck="false"
                      ><%= node.attrs["content"] %></code></pre>
                    </figure>

                  <% "figure" -> %>
                    <figure class="r-figure">
                      <%= if node.attrs["diagram_format"] == "mermaid" do %>
                        <div class="r-mermaid-wrap">
                          <img
                            src={"/api/v1/documents/#{@pub_id}/versions/#{@doc.latest_version}/diagrams/#{node.id}"}
                            alt={node.attrs["alt"] || "Diagram"}
                            class="r-mermaid-img"
                          />
                          <button
                            type="button"
                            phx-click="toggle_diagram_edit"
                            phx-value-node-id={node.id}
                            class="r-diagram-comment-btn"
                            style="opacity: 1;"
                          >
                            <%= if @editing_diagram == node.id, do: "Close", else: "Edit diagram" %>
                          </button>
                        </div>
                        <form :if={@editing_diagram == node.id} phx-submit="save_diagram" style="margin-top: 0.5rem;">
                          <input type="hidden" name="node_id" value={node.id} />
                          <textarea name="text" rows="5" class="r-input ed-textarea"><%= node.attrs["diagram_content"] %></textarea>
                          <div class="ed-row" style="margin-top: 0.4rem;">
                            <button type="submit" class="btn btn-primary btn-sm">Update diagram</button>
                          </div>
                        </form>
                      <% else %>
                        <pre class="r-diagram-pre"><%= node.attrs["diagram_content"] %></pre>
                      <% end %>
                      <figcaption
                        id={"nd-#{node.id}-caption"}
                        class="r-figure-caption nd-editable"
                        contenteditable="plaintext-only"
                        phx-hook="DocEditable"
                        data-node-id={node.id}
                        data-field="caption"
                        data-placeholder="Add caption…"
                      ><%= node.attrs["caption"] %></figcaption>
                    </figure>

                  <% "table" -> %>
                    <div class="r-table-wrap">
                      <div class="r-table-scroll">
                        <table class="r-table">
                          <caption :if={node.attrs["caption"]}><%= node.attrs["caption"] %></caption>
                          <thead>
                            <tr>
                              <th :for={col <- node.attrs["columns"] || []}><%= col["label"] %></th>
                            </tr>
                          </thead>
                          <tbody>
                            <tr :for={row <- node.attrs["rows"] || []}>
                              <td :for={cell <- row}><%= cell %></td>
                            </tr>
                          </tbody>
                        </table>
                      </div>
                    </div>

                  <% "list" -> %>
                    <ul class="r-list">
                      <li :for={item <- node.attrs["items"] || []}><%= item %></li>
                    </ul>

                  <% "chart" -> %>
                    <figure class="r-chart">
                      <div :if={node.attrs["title"]} class="r-chart-title"><%= node.attrs["title"] %></div>
                      <figcaption class="r-figure-caption">Chart (edit via source XML or CLI)</figcaption>
                    </figure>

                  <% _ -> %>
                    <p class="r-paragraph"><%= inspect(node.attrs) %></p>
                <% end %>
              </div>
            </div>
          <% end %>

          <div class="nd-add-bar">
            <button type="button" phx-click="toggle_insert_menu" class="nd-add-trigger">
              + Add block
            </button>
            <div :if={@insert_menu_open} class="nd-insert-menu">
              <button type="button" phx-click="quick_insert" phx-value-type="paragraph">Text</button>
              <button type="button" phx-click="quick_insert" phx-value-type="section">Heading / Section</button>
              <button type="button" phx-click="quick_insert" phx-value-type="callout">Callout</button>
              <button type="button" phx-click="quick_insert" phx-value-type="definition">Definition</button>
              <button type="button" phx-click="quick_insert" phx-value-type="comparison">Comparison</button>
              <button type="button" phx-click="quick_insert" phx-value-type="code">Code</button>
              <button type="button" phx-click="quick_insert" phx-value-type="figure">Mermaid diagram</button>
              <button type="button" phx-click="quick_insert" phx-value-type="quote">Quote</button>
            </div>
          </div>
        </main>
      </article>
    </div>
    """
  end
end
