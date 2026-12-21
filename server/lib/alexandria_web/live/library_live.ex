defmodule AlexandriaWeb.LibraryLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.Documents

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns[:current_user]
    tags = Documents.list_all_tags(user)
    folders = Documents.list_folders(user)

    {:ok,
     socket
     |> assign(:page_title, "Library")
     |> assign(:q, "")
     |> assign(:visibility, "")
     |> assign(:status, "active")
     |> assign(:tag, "")
     |> assign(:folder, "")
     |> assign(:templates, "")
     |> assign(:available_tags, tags)
     |> assign(:available_folders, folders)
     |> assign(:documents, Documents.list_accessible(user, %{"status" => "active"}))}
  end

  @impl true
  def handle_event("filter", params, socket) do
    user = socket.assigns[:current_user]
    q = Map.get(params, "q", "")
    visibility = Map.get(params, "visibility", "")
    status = Map.get(params, "status", "active")
    tag = Map.get(params, "tag", "")
    folder = Map.get(params, "folder", "")
    templates = Map.get(params, "templates", "")

    docs =
      Documents.list_accessible(user, %{
        "q" => q,
        "visibility" => visibility,
        "status" => status,
        "tag" => tag,
        "folder" => folder,
        "templates" => templates
      })

    {:noreply,
     socket
     |> assign(:q, q)
     |> assign(:visibility, visibility)
     |> assign(:status, status)
     |> assign(:tag, tag)
     |> assign(:folder, folder)
     |> assign(:templates, templates)
     |> assign(:documents, docs)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Document Library</h1>
        <p class="page-subtitle">
          Collaborative documents, diagrams, and interactive reports.
        </p>
      </div>
      <%= if @current_user do %>
        <div class="button-row">
          <a href={~p"/documents/new?mode=html"} class="btn btn-sm">Upload HTML</a>
          <a href={~p"/documents/new?mode=markdown"} class="btn btn-sm">Import Markdown</a>
          <a href={~p"/documents/new?mode=xml"} class="btn btn-sm">Import XML</a>
          <a href={~p"/documents/new"} class="btn btn-primary">New document</a>
        </div>
      <% end %>
    </div>

    <form phx-change="filter" phx-submit="filter" class="filter-bar">
      <input
        type="search"
        name="q"
        value={@q}
        placeholder="Search titles, summaries, folders, and full document text..."
        class="input filter-search"
        phx-debounce="200"
      />
      <select name="folder" class="select filter-select" aria-label="Filter by folder">
        <option value="" selected={@folder == ""}>All folders</option>
        <%= for f <- @available_folders do %>
          <option value={f} selected={@folder == f}>📁 <%= f %></option>
        <% end %>
      </select>
      <select name="templates" class="select filter-select" aria-label="Filter templates">
        <option value="" selected={@templates == ""}>All items</option>
        <option value="only" selected={@templates == "only"}>Templates only</option>
        <option value="exclude" selected={@templates == "exclude"}>Docs only</option>
      </select>
      <select name="visibility" class="select filter-select" aria-label="Filter by visibility">
        <option value="" selected={@visibility == ""}>All visibility</option>
        <option value="shared" selected={@visibility == "shared"}>Shared</option>
        <%= if @current_user do %>
          <option value="private" selected={@visibility == "private"}>Private</option>
        <% end %>
      </select>
      <select name="status" class="select filter-select" aria-label="Filter by status">
        <option value="active" selected={@status == "active"}>Active</option>
        <option value="archived" selected={@status == "archived"}>Archived</option>
        <option value="all" selected={@status == "all"}>All</option>
      </select>
      <select name="tag" class="select filter-select" aria-label="Filter by tag">
        <option value="" selected={@tag == ""}>All tags</option>
        <%= for t <- @available_tags do %>
          <option value={t} selected={@tag == t}><%= t %></option>
        <% end %>
      </select>
    </form>

    <%= if @documents == [] do %>
      <div class="empty-state">
        <h3>No documents match yet</h3>
        <p>
          <%= if @current_user do %>
            Create your first document, import Markdown or XML, or upload an interactive HTML report.
          <% else %>
            Sign in to view your private documents or publish new ones.
          <% end %>
        </p>
      </div>
    <% else %>
      <div class="doc-list">
        <%= for doc <- @documents do %>
          <a href={~p"/documents/#{Documents.public_id(doc)}"} class="doc-row">
            <div class="doc-row-main">
              <div class="doc-row-heading">
                <h2 class="doc-row-title"><%= doc.title %></h2>
                <span :if={doc.kind == "html"} class="kind-badge-html">HTML</span>
                <span :if={doc.kind == "markdown"} class="kind-badge-md">MD</span>
                <span :if={doc.is_template} class="tag" style="background:rgba(124,58,237,0.12);color:#6d28d9;">Template</span>
                <span :if={doc.parent_document_id} class="tag">↳ Subpage</span>
                <span :if={doc.folder && doc.folder != ""} class="tag">📁 <%= doc.folder %></span>
                <span :if={doc.tags != []} class="doc-row-tags">
                  <%= for tag <- doc.tags do %>
                    <span class="tag"><%= tag %></span>
                  <% end %>
                </span>
              </div>
              <p :if={doc.subtitle || doc.summary} class="doc-row-subtitle">
                <%= doc.subtitle || doc.summary %>
              </p>
            </div>
            <div class="doc-row-meta">
              <.visibility_badge visibility={doc.visibility} />
              <.status_badge status={doc.status} />
              <span class="mono doc-row-ver">v<%= doc.latest_version %></span>
              <span class="doc-row-date"><%= format_timestamp(doc.updated_at) %></span>
            </div>
          </a>
        <% end %>
      </div>
    <% end %>
    """
  end
end
