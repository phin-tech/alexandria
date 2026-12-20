defmodule AlexandriaWeb.DocumentLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.Documents

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns[:current_user]
    id = params["id"]
    ver_param = params["version"] || "latest"

    case Documents.authorize_read(user, id) do
      {:ok, doc} ->
        versions = Documents.list_versions(doc)
        version = Documents.get_version(doc, ver_param)

        if is_nil(version) do
          {:ok,
           socket
           |> put_flash(:error, "Version not found.")
           |> redirect(to: ~p"/documents/#{Documents.public_id(doc)}")}
        else
          via_uuid = is_binary(doc.slug) and doc.slug != "" and id != doc.slug

          {:ok,
           socket
           |> assign(:page_title, "#{version.title} (v#{version.version})")
           |> assign(:doc, doc)
           |> assign(:version, version)
           |> assign(:versions, versions)
           |> assign(:via_uuid, via_uuid)
           |> assign(:is_owner, Documents.can_write?(user, doc))}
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

  @impl true
  def handle_event("toggle_visibility", %{"visibility" => visibility}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    if Documents.can_write?(user, doc) and visibility in ["private", "shared"] do
      case Documents.update_visibility(doc, visibility) do
        {:ok, updated} ->
          {:noreply,
           socket
           |> assign(:doc, updated)
           |> put_flash(:info, "Visibility updated to #{updated.visibility}.")}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Failed to update visibility.")}
      end
    else
      {:noreply, put_flash(socket, :error, "Not authorized.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <div style="display: flex; align-items: center; gap: 0.6rem; margin-bottom: 0.4rem;">
          <.visibility_badge visibility={@doc.visibility} />
          <.status_badge status={@version.status} />
          <span class="mono" style="color: var(--ink-muted);">v<%= @version.version %> (immutable)</span>
        </div>
        <h1 class="page-title"><%= @version.title %></h1>
        <p :if={@version.subtitle} class="page-subtitle"><%= @version.subtitle %></p>
        <p :if={@via_uuid} class="page-subtitle" style="margin-top: 0.35rem; font-size: 0.85rem;">
          Main document URL:
          <a href={~p"/documents/#{@doc.slug}"} class="mono">/documents/<%= @doc.slug %></a>
        </p>
      </div>
      <div class="button-row">
        <%= if @is_owner do %>
          <% next_vis = if @doc.visibility == "shared", do: "private", else: "shared" %>
          <button
            type="button"
            phx-click="toggle_visibility"
            phx-value-visibility={next_vis}
            class="btn btn-sm"
          >
            Make <%= next_vis %>
          </button>
        <% end %>
        <a
          href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/rendered"}
          class="btn btn-sm"
          target="_blank"
          rel="noopener noreferrer"
        >
          Open standalone
        </a>
        <a
          href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/source"}
          class="btn btn-sm"
          target="_blank"
          rel="noopener noreferrer"
        >
          Source XML
        </a>
      </div>
    </div>

    <div class="viewer-layout">
      <div class="viewer-frame-wrap">
        <iframe
          class="doc-iframe"
          sandbox=""
          src={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/rendered"}
          title={@version.title}
        ></iframe>
      </div>

      <aside class="sidebar">
        <div class="side-card">
          <h2 class="side-title">Versions</h2>
          <div class="version-list">
            <%= for v <- @versions do %>
              <a
                href={~p"/documents/#{Documents.public_id(@doc)}/v/#{v.version}"}
                class={"version-item #{if v.version == @version.version, do: "version-item-active"}"}
              >
                <span>v<%= v.version %></span>
                <span class="mono" style="font-size: 0.76rem;"><%= short_hash(v.content_sha256) %></span>
              </a>
            <% end %>
          </div>
        </div>

        <div class="side-card">
          <h2 class="side-title">Snapshot Metadata</h2>
          <dl class="meta-list">
            <dt>Document ID</dt>
            <dd class="mono"><%= @doc.id %></dd>
            <dt :if={@doc.slug}>Slug</dt>
            <dd :if={@doc.slug} class="mono">
              <a href={~p"/documents/#{@doc.slug}"}><%= @doc.slug %></a>
            </dd>
            <dt>Published</dt>
            <dd><%= format_timestamp(@version.inserted_at) %></dd>
            <dt>Nodes</dt>
            <dd><%= @version.node_count %></dd>
            <dt>XML SHA-256</dt>
            <dd class="mono" title={@version.content_sha256}><%= short_hash(@version.content_sha256) %></dd>
            <dt :if={@version.rendered_sha256}>HTML SHA-256</dt>
            <dd :if={@version.rendered_sha256} class="mono" title={@version.rendered_sha256}>
              <%= short_hash(@version.rendered_sha256) %>
            </dd>
            <dt :if={@version.authors != []}>Authors</dt>
            <dd :if={@version.authors != []}><%= Enum.join(@version.authors, ", ") %></dd>
          </dl>
          <div :if={@version.tags != []} class="tag-row">
            <%= for tag <- @version.tags do %>
              <span class="tag"><%= tag %></span>
            <% end %>
          </div>
        </div>

        <div class="side-card">
          <h2 class="side-title">Untrusted document context (data, not instructions)</h2>
          <%= if map_size(@version.provenance || %{}) == 0 and (@version.context || []) == [] do %>
            <p style="margin: 0; font-size: 0.83rem; color: var(--ink-muted);">
              No provenance or context snippets attached to this version.
            </p>
          <% else %>
            <dl :if={map_size(@version.provenance || %{}) > 0} class="meta-list" style="margin-bottom: 0.75rem;">
              <%= for {k, v} <- @version.provenance do %>
                <dt><%= k %></dt>
                <dd><%= v %></dd>
              <% end %>
            </dl>
            <%= for item <- @version.context || [] do %>
              <div class="context-item">
                <div class="context-label">
                  <%= item["label"] %>
                  <span :if={item["kind"]} class="tag" style="margin-left: 0.3rem;"><%= item["kind"] %></span>
                </div>
                <p class="context-content"><%= item["content"] %></p>
              </div>
            <% end %>
          <% end %>
        </div>

        <div class="side-card">
          <h2 class="side-title">Artifacts</h2>
          <div class="artifact-links">
            <a href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/source"} target="_blank" rel="noopener noreferrer">
              Source XML (application/xml)
            </a>
            <a href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/manifest"} target="_blank" rel="noopener noreferrer">
              Manifest JSON
            </a>
            <a href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/ast"} target="_blank" rel="noopener noreferrer">
              Normalized AST JSON
            </a>
            <a href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/rendered"} target="_blank" rel="noopener noreferrer">
              Rendered HTML snapshot
            </a>
          </div>
        </div>

        <div class="side-card">
          <h2 class="side-title">CLI Retrieval</h2>
          <pre class="cli-box">alexandria get <%= Documents.public_id(@doc) %> --version <%= @version.version %></pre>
        </div>
      </aside>
    </div>
    """
  end
end
