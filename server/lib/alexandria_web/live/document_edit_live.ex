defmodule AlexandriaWeb.DocumentEditLive do
  @moduledoc """
  V3 Collaborative Authorship Editor (`/documents/:id/edit`).

  Backed by a supervised per-document `Grove.Tree` CRDT room (`Alexandria.Collaboration`),
  broadcasting real-time changes over `Phoenix.PubSub` and tracking active human
  and agent collaborators via `Phoenix.Presence`.
  """

  use Phoenix.LiveView, layout: {AlexandriaWeb.Layouts, :reader}

  import AlexandriaWeb.CoreComponents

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
         |> assign(:page_title, "Edit · #{draft.root["title"] || doc.title}")
         |> assign(:doc, doc)
         |> assign(:pub_id, Documents.public_id(doc))
         |> assign(:topic, topic)
         |> assign(:role, role)
         |> assign(:role_name, Documents.role_name(role))
         |> assign(:draft, draft)
         |> assign(:presence, Collaboration.list_presence(doc))
         |> assign(:editing_node, nil)
         |> assign(:new_block_type, "paragraph")
         |> assign(:new_block_parent, default_section_id(draft.outline))}

      {:error, :unauthorized} ->
        {:ok,
         socket
         |> put_flash(:error, "Sign in with author or editor role to edit collaboratively.")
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
    {:noreply, assign(socket, :draft, draft)}
  end

  @impl true
  def handle_info({:draft_published, _doc_id, new_ver}, socket) do
    doc = Documents.get_document(socket.assigns.doc.id)

    {:noreply,
     socket
     |> assign(:doc, doc)
     |> put_flash(:info, "Published immutable version v#{new_ver}.")}
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    {:noreply, assign(socket, :presence, Collaboration.list_presence(socket.assigns.doc))}
  end

  @impl true
  def handle_event("save_root", %{"title" => title, "subtitle" => subtitle, "status" => status}, socket) do
    apply_op(socket, %{
      "op" => "update_props",
      "node_id" => "__document__",
      "props" => %{"title" => title, "subtitle" => subtitle, "status" => status}
    })
  end

  @impl true
  def handle_event("edit_node", %{"node-id" => node_id}, socket) do
    if connected?(socket) do
      Presence.update(self(), socket.assigns.topic, "user:#{socket.assigns.current_user.id}:#{socket.id}", fn meta ->
        Map.put(meta, :focused_node, node_id)
      end)
    end

    {:noreply, assign(socket, :editing_node, node_id)}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, :editing_node, nil)}
  end

  @impl true
  def handle_event("save_node", %{"node_id" => node_id, "text" => text} = params, socket) do
    socket =
      case params["term"] || params["title"] || params["language"] || params["kind"] || params["plain"] do
        nil ->
          socket

        _ ->
          extra =
            params
            |> Map.take(~w(term title language filename caption kind attribution label plain technical alt diagram_format))
            |> Enum.reject(fn {_k, v} -> is_nil(v) end)
            |> Map.new()

          if map_size(extra) > 0 do
            case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, %{
                   "op" => "update_props",
                   "node_id" => node_id,
                   "props" => extra
                 }) do
              {:ok, draft} -> assign(socket, :draft, draft)
              _ -> socket
            end
          else
            socket
          end
      end

    case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, %{
           "op" => "update_text",
           "node_id" => node_id,
           "text" => text
         }) do
      {:ok, draft} ->
        {:noreply, socket |> assign(:draft, draft) |> assign(:editing_node, nil)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Update failed: #{inspect(reason)}")}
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
  def handle_event("change_insert_type", %{"block_type" => t}, socket) do
    {:noreply, assign(socket, :new_block_type, t)}
  end

  @impl true
  def handle_event("insert_block", params, socket) do
    op = %{
      "op" => "insert_block",
      "block_type" => params["block_type"] || "paragraph",
      "parent_id" => params["parent_id"],
      "text" => params["text"],
      "props" =>
        case params["block_type"] do
          "definition" -> %{"term" => params["term"] || "New Term"}
          "callout" -> %{"kind" => params["kind"] || "note", "title" => params["title"] || ""}
          "code" -> %{"language" => params["language"] || "text"}
          "figure" -> %{"diagram_format" => "mermaid", "alt" => params["title"] || "Diagram"}
          _ -> %{}
        end
    }

    case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, op) do
      {:ok, draft} ->
        {:noreply,
         socket
         |> assign(:draft, draft)
         |> assign(:new_block_parent, default_section_id(draft.outline))
         |> put_flash(:info, "Inserted #{op["block_type"]}.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Insert failed: #{inspect(reason)}")}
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
  def handle_event("reset_draft", _params, socket) do
    case Collaboration.reset_from_latest(socket.assigns.current_user, socket.assigns.doc) do
      {:ok, draft} ->
        {:noreply,
         socket
         |> assign(:draft, Map.put(draft, :presence, Collaboration.list_presence(socket.assigns.doc)))
         |> assign(:editing_node, nil)
         |> put_flash(:info, "Draft reset to latest published version.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Reset failed: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("publish_draft", _params, socket) do
    case Collaboration.publish_draft(socket.assigns.current_user, socket.assigns.doc) do
      {:ok, %{document: updated_doc, version: new_ver}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Published immutable v#{new_ver.version} from collaborative draft.")
         |> redirect(to: ~p"/documents/#{Documents.public_id(updated_doc)}/v/#{new_ver.version}")}

      {:error, {:validation_failed, errors}} ->
        msg = Enum.map_join(errors, "; ", & &1.message)
        {:noreply, put_flash(socket, :error, "Schema validation failed: #{msg}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Publish failed: #{inspect(reason)}")}
    end
  end

  defp apply_op(socket, op) do
    case Collaboration.apply_op(socket.assigns.current_user, socket.assigns.doc, op) do
      {:ok, draft} -> {:noreply, assign(socket, :draft, draft)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Operation failed: #{inspect(reason)}")}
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

  defp node_preview(%{type: "section", attrs: a}), do: a["heading"] || ""
  defp node_preview(%{type: "paragraph", attrs: a}), do: a["text"] || ""
  defp node_preview(%{type: "code", attrs: a}), do: a["content"] || ""
  defp node_preview(%{type: "definition", attrs: a}), do: "#{a["term"]}: #{a["meaning"]}"
  defp node_preview(%{type: "callout", attrs: a}), do: a["body"] || ""
  defp node_preview(%{type: "quote", attrs: a}), do: a["body"] || ""
  defp node_preview(%{type: "figure", attrs: a}), do: a["diagram_content"] || a["alt"] || ""
  defp node_preview(%{type: "comparison", attrs: a}), do: "#{a["plain"]} / #{a["technical"]}"
  defp node_preview(%{type: "list", attrs: a}), do: Enum.join(List.wrap(a["items"]), " · ")
  defp node_preview(%{attrs: a}), do: a["caption"] || a["title"] || ""

  defp primary_text_value(%{type: "section", attrs: a}), do: a["heading"] || ""
  defp primary_text_value(%{type: "code", attrs: a}), do: a["content"] || ""
  defp primary_text_value(%{type: "definition", attrs: a}), do: a["meaning"] || ""
  defp primary_text_value(%{type: "callout", attrs: a}), do: a["body"] || ""
  defp primary_text_value(%{type: "quote", attrs: a}), do: a["body"] || ""
  defp primary_text_value(%{type: "figure", attrs: a}), do: a["diagram_content"] || ""
  defp primary_text_value(%{attrs: a}), do: a["text"] || ""

  @impl true
  def render(assigns) do
    sections = Enum.filter(assigns.draft.outline, &(&1.type == "section"))
    assigns = assign(assigns, :sections, sections)

    ~H"""
    <nav class="r-topbar" aria-label="Collaborative editor bar">
      <div class="r-topbar-inner">
        <div class="r-topbar-left">
          <a href={~p"/documents/#{@pub_id}"} class="r-back-link">← Reader</a>
          <span class="r-topbar-sep"></span>
          <span class="r-topbar-title">Editing · <%= @draft.root["title"] || @doc.title %></span>
          <span class="r-topbar-ver">rev <%= @draft.revision %> · base v<%= @draft.base_version %></span>
          <.role_badge :if={@role_name} role={@role_name} />
          <span class={"ed-valid-pill #{if @draft.valid, do: "ed-valid-ok", else: "ed-valid-err"}"}>
            <%= if @draft.valid, do: "Valid XML v1.0", else: "#{length(@draft.validation_errors)} schema error(s)" %>
          </span>
        </div>
        <div class="r-topbar-right">
          <div class="ed-presence" title="Live collaborators">
            <span :for={p <- @presence} class="ed-presence-chip">
              <span class="ed-presence-dot"></span>
              <%= p["name"] %>
            </span>
          </div>
          <button type="button" phx-click="undo" disabled={not @draft.can_undo} class="btn btn-sm">Undo</button>
          <button type="button" phx-click="redo" disabled={not @draft.can_redo} class="btn btn-sm">Redo</button>
          <button type="button" phx-click="publish_draft" disabled={not @draft.valid} class="btn btn-primary btn-sm">
            Publish v<%= @doc.latest_version + 1 %>
          </button>
        </div>
      </div>
    </nav>

    <div class="ed-canvas">
      <div class="ed-main">
        <form phx-submit="save_root" class="ed-card">
          <div class="ed-card-head">
            <span class="ed-type-badge">document</span>
            <span class="mono ed-id">Grove CRDT working draft</span>
          </div>
          <input type="text" name="title" value={@draft.root["title"]} class="r-input ed-title-input" placeholder="Document title" required />
          <input type="text" name="subtitle" value={@draft.root["subtitle"]} class="r-input" placeholder="Subtitle (optional)" />
          <div class="ed-row">
            <select name="status" class="r-input" style="max-width: 180px;">
              <option value="draft" selected={@draft.root["status"] == "draft"}>draft</option>
              <option value="review" selected={@draft.root["status"] == "review"}>review</option>
              <option value="published" selected={@draft.root["status"] == "published"}>published</option>
              <option value="archived" selected={@draft.root["status"] == "archived"}>archived</option>
            </select>
            <button type="submit" class="btn btn-sm">Save metadata</button>
            <button type="button" phx-click="reset_draft" class="btn btn-sm" style="margin-left: auto;">Reset to v<%= @doc.latest_version %></button>
          </div>
        </form>

        <div :if={not @draft.valid} class="ed-errors" role="alert">
          <strong>Schema validation errors (fix before publishing):</strong>
          <ul>
            <li :for={err <- @draft.validation_errors}><%= err.message %></li>
          </ul>
        </div>

        <div class="ed-blocks">
          <%= for node <- @draft.outline do %>
            <div class={"ed-block ed-depth-#{min(node.depth, 3)} #{if node.type == "section", do: "ed-block-section"}"}>
              <div class="ed-block-head">
                <span class={"ed-type-badge ed-type-#{node.type}"}><%= node.type %></span>
                <span class="mono ed-id"><%= node.id %></span>
                <div class="ed-block-actions">
                  <button type="button" phx-click="move_node" phx-value-node-id={node.id} phx-value-direction="up" class="ed-icon-btn" title="Move up">↑</button>
                  <button type="button" phx-click="move_node" phx-value-node-id={node.id} phx-value-direction="down" class="ed-icon-btn" title="Move down">↓</button>
                  <button type="button" phx-click="edit_node" phx-value-node-id={node.id} class="btn btn-sm">Edit</button>
                  <button type="button" phx-click="delete_node" phx-value-node-id={node.id} class="ed-icon-btn ed-icon-del" title="Delete (undoable)">×</button>
                </div>
              </div>

              <%= if @editing_node == node.id do %>
                <form phx-submit="save_node" class="ed-edit-form">
                  <input type="hidden" name="node_id" value={node.id} />
                  <input :if={node.type == "definition"} type="text" name="term" value={node.attrs["term"]} class="r-input" placeholder="Term" required />
                  <input :if={node.type == "callout"} type="text" name="title" value={node.attrs["title"]} class="r-input" placeholder="Callout title" />
                  <input :if={node.type == "code"} type="text" name="language" value={node.attrs["language"]} class="r-input" placeholder="Language (e.g. yaml, elixir)" />
                  <textarea
                    name="text"
                    rows={if node.type in ["code", "figure"], do: 6, else: 3}
                    class="r-input ed-textarea"
                  ><%= primary_text_value(node) %></textarea>
                  <div class="ed-row">
                    <button type="submit" class="btn btn-primary btn-sm">Apply CRDT op</button>
                    <button type="button" phx-click="cancel_edit" class="btn btn-sm">Cancel</button>
                  </div>
                </form>
              <% else %>
                <div class="ed-preview" phx-click="edit_node" phx-value-node-id={node.id}>
                  <%= node_preview(node) %>
                </div>
              <% end %>
            </div>
          <% end %>
        </div>

        <form phx-submit="insert_block" class="ed-card ed-insert">
          <div class="ed-card-head">
            <strong>Insert block</strong>
            <span class="ed-id">Added directly to Grove Tree CRDT</span>
          </div>
          <div class="ed-row">
            <select name="block_type" phx-change="change_insert_type" class="r-input" style="max-width: 170px;">
              <option value="paragraph" selected={@new_block_type == "paragraph"}>paragraph</option>
              <option value="section" selected={@new_block_type == "section"}>section</option>
              <option value="code" selected={@new_block_type == "code"}>code</option>
              <option value="callout" selected={@new_block_type == "callout"}>callout</option>
              <option value="definition" selected={@new_block_type == "definition"}>definition</option>
              <option value="quote" selected={@new_block_type == "quote"}>quote</option>
              <option value="figure" selected={@new_block_type == "figure"}>figure (mermaid)</option>
              <option value="comparison" selected={@new_block_type == "comparison"}>comparison</option>
            </select>
            <select name="parent_id" class="r-input" style="max-width: 240px;">
              <option :if={@new_block_type == "section"} value="__document__">Top level (document)</option>
              <option :for={sec <- @sections} value={sec.id} selected={@new_block_parent == sec.id}>
                Under: <%= sec.attrs["heading"] %>
              </option>
            </select>
          </div>
          <input :if={@new_block_type == "definition"} type="text" name="term" class="r-input" placeholder="Term (e.g. Eg-walker)" />
          <input :if={@new_block_type in ["callout", "figure"]} type="text" name="title" class="r-input" placeholder={if @new_block_type == "figure", do: "Diagram alt text", else: "Callout title"} />
          <input :if={@new_block_type == "code"} type="text" name="language" class="r-input" placeholder="Language (e.g. yaml)" />
          <textarea
            name="text"
            rows="3"
            class="r-input"
            placeholder={if @new_block_type == "figure", do: "flowchart LR\n  A[Start] --> B[End]", else: "Content..."}
          ></textarea>
          <div class="ed-row">
            <button type="submit" class="btn btn-primary btn-sm">+ Insert <%= @new_block_type %></button>
          </div>
        </form>
      </div>
    </div>
    """
  end
end
