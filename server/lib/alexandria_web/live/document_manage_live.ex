defmodule AlexandriaWeb.DocumentManageLive do
  @moduledoc """
  Admin / Manage view for a document (`/documents/:id/manage`):
  version history, visibility toggle, RBAC collaborator management,
  Snapshot SHA-256 metadata, provenance/context, artifacts, and CLI snippet.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.{Accounts, Annotations, Documents, Publishing}

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns[:current_user]
    id = params["id"]
    ver_param = params["version"] || "latest"

    case Documents.authorize_read(user, id) do
      {:ok, doc} ->
        case Documents.get_version(doc, ver_param) do
          nil ->
            {:ok,
             socket
             |> put_flash(:error, "Version not found.")
             |> redirect(to: ~p"/documents/#{Documents.public_id(doc)}/manage")}

          version ->
            {:ok,
             socket
             |> assign(:via_uuid, is_binary(doc.slug) and doc.slug != "" and id != doc.slug)
             |> assign_document(doc, version, user)
             |> assign_author_data(doc, user)}
        end

      {:error, :forbidden} ->
        {:ok,
         socket
         |> put_flash(:error, "You do not have permission to access this document.")
         |> redirect(to: ~p"/")}

      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, "Document not found.")
         |> redirect(to: ~p"/")}
    end
  end

  defp assign_document(socket, doc, version, user) do
    role = Documents.role_for(user, doc)

    socket
    |> assign(:page_title, "Manage · #{version.title}")
    |> assign(:doc, doc)
    |> assign(:version, version)
    |> assign(:versions, Documents.list_versions(doc))
    |> assign(:role, role)
    |> assign(:role_name, Documents.role_name(role))
    |> assign(:can_manage, role == :author)
    |> assign(:can_edit, role in [:author, :editor])
    |> assign(:backlinks, Documents.find_backlinks(user, doc))
    |> assign(:subpages, Documents.list_subpages(user, doc))
    |> assign(:tabs, Documents.list_sibling_tabs(user, doc))
    |> assign(:open_count, Annotations.count_open(doc))
    |> assign(:incorporatable_count, Annotations.count_incorporatable(doc))
  end

  # Links, invites and possible parents are only loaded for the author.
  defp assign_author_data(socket, doc, user) do
    author? = socket.assigns.can_manage

    socket
    |> assign(:new_share_url, nil)
    |> assign(:new_invite_url, nil)
    |> assign(:collaborators, load_collaborators(doc, socket.assigns.role))
    |> assign(:share_links, if(author?, do: Documents.list_share_links(doc), else: []))
    |> assign(:pending_invites, if(author?, do: Documents.list_invites(doc), else: []))
    |> assign(:candidate_parents, if(author?, do: candidate_parents(doc, user), else: []))
  end

  defp candidate_parents(doc, user) do
    user
    |> Documents.list_accessible()
    |> Enum.reject(&(&1.id == doc.id or &1.parent_document_id == doc.id))
  end

  @impl true
  def handle_event("toggle_visibility", %{"visibility" => visibility}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    if Documents.can_manage?(user, doc) and visibility in ["private", "shared"] do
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
      {:noreply, put_flash(socket, :error, "Only the document author can change visibility.")}
    end
  end

  @impl true
  def handle_event("toggle_review_mode", %{"review-mode" => mode}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    if Documents.can_manage?(user, doc) and mode in ["direct", "review"] do
      case Documents.update_review_mode(doc, mode) do
        {:ok, updated} ->
          {:noreply,
           socket
           |> assign(:doc, updated)
           |> put_flash(:info, "Workflow updated to #{updated.review_mode} mode.")}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Failed to update review mode.")}
      end
    else
      {:noreply, put_flash(socket, :error, "Only the document author can change review mode.")}
    end
  end

  @impl true
  def handle_event("toggle_archive", _params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    if Documents.can_manage?(user, doc) do
      next_status = if doc.status == "archived", do: "published", else: "archived"

      case Documents.update_status(doc, next_status) do
        {:ok, updated} ->
          msg = if updated.status == "archived", do: "Document archived.", else: "Document restored."

          {:noreply,
           socket
           |> assign(:doc, updated)
           |> put_flash(:info, msg)}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Failed to update document status.")}
      end
    else
      {:noreply, put_flash(socket, :error, "Only the document author can archive or restore.")}
    end
  end

  @impl true
  def handle_event("delete_document", _params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.delete_document(user, doc) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted \"#{doc.title}\".")
         |> redirect(to: ~p"/")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the document author can delete this document.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to delete document.")}
    end
  end

  @impl true
  def handle_event("add_collaborator", %{"email" => email, "role" => role}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.create_invite(user, doc, %{"email" => email, "role" => role}) do
      {:ok, :collaborator, _collab} ->
        {:noreply,
         socket
         |> assign(:collaborators, load_collaborators(doc, socket.assigns.role))
         |> put_flash(:info, "Collaborator role saved.")}

      {:ok, :invite, _invite, raw_token} ->
        invite_url = AlexandriaWeb.Endpoint.url() <> "/invites/" <> raw_token

        {:noreply,
         socket
         |> assign(:pending_invites, Documents.list_invites(doc))
         |> assign(:new_invite_url, invite_url)
         |> put_flash(:info, "Created a 30-day invite link for #{email}. Send it to them to give them access.")}

      {:error, :cannot_modify_owner} ->
        {:noreply, put_flash(socket, :error, "The document owner is always author.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the author can manage collaborators.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not save collaborator or invite.")}
    end
  end

  @impl true
  def handle_event("revoke_invite", %{"id" => invite_id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    _ = Documents.revoke_invite(user, doc, invite_id)

    {:noreply,
     socket
     |> assign(:pending_invites, Documents.list_invites(doc))
     |> put_flash(:info, "Invitation revoked.")}
  end

  @impl true
  def handle_event("create_share_link", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.create_share_link(user, doc, params) do
      {:ok, _link, raw_token} ->
        url = AlexandriaWeb.Endpoint.url() <> "/s/" <> raw_token

        {:noreply,
         socket
         |> assign(:share_links, Documents.list_share_links(doc))
         |> assign(:new_share_url, url)
         |> put_flash(:info, "Unlisted share link created. Copy it now — it won't be shown again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not create share link.")}
    end
  end

  @impl true
  def handle_event("revoke_share_link", %{"id" => link_id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    _ = Documents.revoke_share_link(user, doc, link_id)

    {:noreply,
     socket
     |> assign(:share_links, Documents.list_share_links(doc))
     |> put_flash(:info, "Share link revoked.")}
  end

  @impl true
  def handle_event("restore_version", %{"version" => ver_s}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    pub_id = Documents.public_id(doc)

    case Integer.parse(ver_s) do
      {ver, ""} ->
        case Publishing.restore_version(user, doc, ver) do
          {:ok, %{document: updated, version: new_v}} ->
            {:noreply,
             socket
             |> assign(:doc, updated)
             |> assign(:version, new_v)
             |> assign(:versions, Documents.list_versions(updated))
             |> put_flash(:info, "Restored v#{ver} as immutable v#{new_v.version}.")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, "Only authors or editors can restore versions.")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Restore failed: #{inspect(reason)}")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Invalid version number for #{pub_id}.")}
    end
  end

  @impl true
  def handle_event("fork_document", _params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Publishing.duplicate_document(user, doc) do
      {:ok, %{document: new_doc}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Duplicated to a new private copy.")
         |> redirect(to: ~p"/documents/#{Documents.public_id(new_doc)}")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Sign in to duplicate this document.")}
    end
  end

  @impl true
  def handle_event("create_subpage", %{"title" => raw_title}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    title = String.trim(raw_title || "")

    cond do
      not Documents.can_edit?(user, doc) ->
        {:noreply, put_flash(socket, :error, "Only authors or editors can add subpages.")}

      title == "" ->
        {:noreply, put_flash(socket, :error, "Subpage title is required.")}

      true ->
        root_id = doc.parent_document_id || doc.id
        md = "# #{title}\n\nStart writing this tab here.\n"

        case Publishing.publish_new(user, %{
               "kind" => "markdown",
               "markdown" => md,
               "title" => title,
               "visibility" => doc.visibility,
               "provenance" => %{"notes" => "Subpage of #{Documents.public_id(doc)}"}
             }) do
          {:ok, %{document: child}} ->
            {:ok, _} = Documents.update_metadata(child, %{parent_document_id: root_id, folder: doc.folder})

            {:noreply,
             socket
             |> put_flash(:info, "Created tab \"#{title}\".")
             |> redirect(to: ~p"/documents/#{Documents.public_id(child)}")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Could not create subpage: #{inspect(reason)}")}
        end
    end
  end

  @impl true
  def handle_event("set_parent", %{"parent_id" => parent_id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.set_parent_document(user, doc, parent_id) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:doc, updated)
         |> assign(:tabs, Documents.list_sibling_tabs(user, updated))
         |> put_flash(:info, "Parent document updated.")}

      {:error, :cycle} ->
        {:noreply, put_flash(socket, :error, "Cannot create a circular parent/child relationship.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not update parent document.")}
    end
  end

  @impl true
  def handle_event("update_meta", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    if Documents.can_manage?(user, doc) do
      attrs = %{
        folder: params["folder"],
        webhook_url: params["webhook_url"],
        is_template: params["is_template"] == "true",
        use_global_glossary: params["use_global_glossary"] == "true"
      }

      case Documents.update_metadata(doc, attrs) do
        {:ok, updated} ->
          {:noreply, socket |> assign(:doc, updated) |> put_flash(:info, "Document settings saved.")}

        {:error, _cs} ->
          {:noreply, put_flash(socket, :error, "Invalid webhook URL (must start with https:// or http://localhost).")}
      end
    else
      {:noreply, put_flash(socket, :error, "Only the author can edit settings.")}
    end
  end

  @impl true
  def handle_event("remove_collaborator", %{"user-id" => user_id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.remove_collaborator(user, doc, user_id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:collaborators, load_collaborators(doc, socket.assigns.role))
         |> put_flash(:info, "Collaborator removed.")}

      {:error, :cannot_remove_owner} ->
        {:noreply, put_flash(socket, :error, "The document owner cannot be removed.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not remove collaborator.")}
    end
  end

  defp load_collaborators(doc, role) do
    if role == :author do
      %{
        owner: Accounts.get_user(doc.owner_id),
        collaborators: Documents.list_collaborators(doc)
      }
    else
      %{owner: nil, collaborators: []}
    end
  end

  @impl true
  def render(assigns) do
    pub_id = Documents.public_id(assigns.doc)
    assigns = assign(assigns, :pub_id, pub_id)

    ~H"""
    <div class="page-header">
      <div>
        <div style="display: flex; align-items: center; gap: 0.55rem; margin-bottom: 0.4rem;">
          <.visibility_badge visibility={@doc.visibility} />
          <.status_badge status={@version.status} />
          <.role_badge :if={@role_name} role={@role_name} />
          <span class="mono" style="color: var(--ink-muted);">v<%= @version.version %> · Admin</span>
        </div>
        <h1 class="page-title"><%= @version.title %></h1>
        <p :if={@version.subtitle} class="page-subtitle"><%= @version.subtitle %></p>
        <p :if={@via_uuid} class="page-subtitle" style="margin-top: 0.35rem; font-size: 0.85rem;">
          Main URL: <a href={~p"/documents/#{@doc.slug}"} class="mono">/documents/<%= @doc.slug %></a>
        </p>
      </div>
      <div class="button-row">
        <a href={~p"/documents/#{@pub_id}"} class="btn btn-primary btn-sm">← Back to document</a>
        <a :if={@doc.kind != "html"} href={~p"/documents/#{@pub_id}/present?version=#{@version.version}"} class="btn btn-sm">Slides</a>
        <a :if={length(@versions) >= 2} href={~p"/documents/#{@pub_id}/diff"} class="btn btn-sm">Diff</a>
        <button :if={@current_user} type="button" phx-click="fork_document" class="btn btn-sm">
          <%= if @doc.is_template, do: "Use template", else: "Duplicate" %>
        </button>
        <%= if @can_manage do %>
          <%= if @doc.kind != "html" do %>
            <% next_mode = if @doc.review_mode == "review", do: "direct", else: "review" %>
            <button
              type="button"
              phx-click="toggle_review_mode"
              phx-value-review-mode={next_mode}
              class="btn btn-sm"
              title="Direct mode auto-accepts author/editor definitions & revisions; Review mode requires explicit Accept/Revise/Reject."
            >
              Mode: <%= String.capitalize(@doc.review_mode || "direct") %> → <%= String.capitalize(next_mode) %>
            </button>
          <% end %>
          <% next_vis = if @doc.visibility == "shared", do: "private", else: "shared" %>
          <button type="button" phx-click="toggle_visibility" phx-value-visibility={next_vis} class="btn btn-sm">
            Make <%= next_vis %>
          </button>
          <button type="button" phx-click="toggle_archive" class="btn btn-sm">
            <%= if @doc.status == "archived", do: "Restore", else: "Archive" %>
          </button>
          <button
            type="button"
            phx-click="delete_document"
            data-confirm={"Permanently delete \"#{@doc.title}\" and all its versions? This cannot be undone."}
            class="btn btn-sm"
            style="color: var(--err-ink); border-color: var(--err-border);"
          >
            Delete
          </button>
        <% end %>
      </div>
    </div>

    <div class="manage-grid">
      <div class="side-card">
        <h2 class="side-title">Versions (<%= length(@versions) %>)</h2>
        <div class="version-list">
          <%= for v <- @versions do %>
            <div class={"version-item #{if v.version == @version.version, do: "version-item-active"}"} style="display:flex;align-items:center;justify-content:space-between;gap:0.5rem;">
              <a href={~p"/documents/#{@pub_id}/v/#{v.version}"} style="text-decoration:none;color:inherit;flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">
                v<%= v.version %> · <%= v.title %>
              </a>
              <span style="display:flex;align-items:center;gap:0.35rem;flex-shrink:0;">
                <a :if={v.version != @doc.latest_version} href={~p"/documents/#{@pub_id}/diff?from=#{v.version}&to=#{@doc.latest_version}"} class="btn btn-sm" style="padding:0.12rem 0.4rem;font-size:0.72rem;">Diff</a>
                <button
                  :if={@can_edit and v.version != @doc.latest_version}
                  type="button"
                  phx-click="restore_version"
                  phx-value-version={v.version}
                  data-confirm={"Restore v#{v.version} as immutable v#{@doc.latest_version + 1}?"}
                  class="btn btn-sm"
                  style="padding:0.12rem 0.4rem;font-size:0.72rem;"
                >Restore</button>
                <span class="mono" style="font-size: 0.72rem;"><%= short_hash(v.content_sha256) %></span>
              </span>
            </div>
          <% end %>
        </div>
      </div>

      <div class="side-card">
        <h2 class="side-title">Snapshot Metadata</h2>
        <dl class="meta-list">
          <dt>Document ID</dt>
          <dd class="mono"><%= @doc.id %></dd>
          <dt :if={@doc.slug}>Slug</dt>
          <dd :if={@doc.slug} class="mono"><a href={~p"/documents/#{@doc.slug}"}><%= @doc.slug %></a></dd>
          <dt>Published</dt>
          <dd><%= format_timestamp(@version.inserted_at) %></dd>
          <dt>Nodes</dt>
          <dd><%= @version.node_count %></dd>
          <dt>Open annotations</dt>
          <dd><%= @open_count %></dd>
          <dt>Ready to incorporate</dt>
          <dd><%= @incorporatable_count %></dd>
          <dt>Format</dt>
          <dd class="mono"><%= case @doc.kind do
            "html" -> "interactive HTML (sandboxed)"
            "markdown" -> "GitHub Flavored Markdown"
            _ -> "semantic XML"
          end %></dd>
          <dt><%= case @doc.kind do
            "html" -> "Report SHA-256"
            "markdown" -> "Markdown SHA-256"
            _ -> "XML SHA-256"
          end %></dt>
          <dd class="mono" title={@version.content_sha256}><%= short_hash(@version.content_sha256) %></dd>
          <dt :if={@version.rendered_sha256}>HTML SHA-256</dt>
          <dd :if={@version.rendered_sha256} class="mono" title={@version.rendered_sha256}>
            <%= short_hash(@version.rendered_sha256) %>
          </dd>
          <dt :if={@version.authors != []}>Authors</dt>
          <dd :if={@version.authors != []}><%= Enum.join(@version.authors, ", ") %></dd>
        </dl>
      </div>

      <div :if={@can_manage} class="side-card">
        <h2 class="side-title">Collaborators (RBAC)</h2>
        <p style="margin: 0 0 0.75rem; font-size: 0.82rem; color: var(--ink-muted);">
          Roles: <strong>author</strong> (full), <strong>editor</strong> (publish/review),
          <strong>commenter</strong> (annotate/propose), <strong>viewer</strong> (read-only).
        </p>
        <div class="collab-list">
          <div :if={@collaborators.owner} class="collab-row">
            <div>
              <div class="collab-name"><%= @collaborators.owner.name || @collaborators.owner.email %></div>
              <div class="collab-email"><%= @collaborators.owner.email %></div>
            </div>
            <.role_badge role="author" />
          </div>
          <div :for={c <- @collaborators.collaborators} class="collab-row">
            <div>
              <div class="collab-name"><%= c.user.name || c.user.email %></div>
              <div class="collab-email"><%= c.user.email %></div>
            </div>
            <div class="collab-actions">
              <.role_badge role={c.role} />
              <button type="button" phx-click="remove_collaborator" phx-value-user-id={c.user_id} class="btn btn-sm">
                Remove
              </button>
            </div>
          </div>
        </div>
        <form phx-submit="add_collaborator" class="collab-form">
          <input type="email" name="email" placeholder="teammate@example.com" class="input" required />
          <div class="button-row">
            <select name="role" class="select">
              <option value="viewer">viewer</option>
              <option value="commenter" selected>commenter</option>
              <option value="editor">editor</option>
              <option value="author">author</option>
            </select>
            <button type="submit" class="btn btn-primary btn-sm">Add / update</button>
          </div>
          <div :if={@pending_invites != []} style="margin-top:0.75rem;border-top:1px solid var(--border);padding-top:0.6rem;">
            <div style="font-size:0.76rem;color:var(--ink-muted);margin-bottom:0.35rem;">Pending email invites (30-day)</div>
            <div :for={inv <- @pending_invites} class="collab-row">
              <div>
                <div class="collab-email"><%= inv.email %></div>
              </div>
              <div class="collab-actions">
                <.role_badge role={inv.role} />
                <button type="button" phx-click="revoke_invite" phx-value-id={inv.id} class="btn btn-sm">Revoke</button>
              </div>
            </div>
          </div>
          <div :if={@new_invite_url} class="cli-box" style="margin-top:0.65rem;word-break:break-all;">
            Invite link: <%= @new_invite_url %>
          </div>
        </form>
      </div>

      <div :if={@can_manage} class="side-card">
        <h2 class="side-title">Unlisted Share Links &amp; Embeds</h2>
        <p style="margin: 0 0 0.65rem; font-size: 0.82rem; color: var(--ink-muted);">
          Share read-only access without requiring an account or listing in the library.
        </p>
        <div :if={@share_links != []} class="collab-list" style="margin-bottom:0.65rem;">
          <div :for={l <- @share_links} class="collab-row">
            <div>
              <div class="collab-name"><%= l.label || "Share link" %></div>
              <div class="collab-email">
                <%= if l.expires_at, do: "Expires #{format_timestamp(l.expires_at)}", else: "No expiration" %>
              </div>
            </div>
            <button type="button" phx-click="revoke_share_link" phx-value-id={l.id} class="btn btn-sm">Revoke</button>
          </div>
        </div>
        <div :if={@new_share_url} class="cli-box" style="margin-bottom:0.65rem;word-break:break-all;">
          Link: <%= @new_share_url %>
        </div>
        <form phx-submit="create_share_link" class="collab-form">
          <input type="text" name="label" placeholder="Label (e.g. Board review)" class="input" />
          <div class="button-row">
            <select name="expires_in_days" class="select">
              <option value="7">Expires in 7 days</option>
              <option value="30" selected>Expires in 30 days</option>
              <option value="90">Expires in 90 days</option>
              <option value="">Never expires</option>
            </select>
            <button type="submit" class="btn btn-primary btn-sm">Create link</button>
          </div>
        </form>
        <div :if={@doc.visibility == "shared"} style="margin-top:0.85rem;">
          <div style="font-size:0.76rem;color:var(--ink-muted);margin-bottom:0.3rem;">Iframe embed snippet</div>
          <pre class="cli-box" style="margin:0;white-space:pre-wrap;word-break:break-all;">&lt;iframe src="<%= AlexandriaWeb.Endpoint.url() %>/embed/<%= @pub_id %>" width="100%" height="600" frameborder="0"&gt;&lt;/iframe&gt;</pre>
        </div>
      </div>

      <div :if={@can_manage} class="side-card">
        <h2 class="side-title">Organization &amp; Webhooks</h2>
        <form phx-submit="update_meta" class="collab-form">
          <label style="font-size:0.8rem;color:var(--ink-muted);">Folder / collection</label>
          <input type="text" name="folder" value={@doc.folder || ""} placeholder="e.g. Architecture RFCs" class="input" />
          <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">Webhook URL (comments, @agent, reviews)</label>
          <input type="url" name="webhook_url" value={@doc.webhook_url || ""} placeholder="https://example.com/webhooks/alexandria" class="input" />
          <label style="display:flex;align-items:center;gap:0.45rem;font-size:0.84rem;margin-top:0.35rem;">
            <input type="checkbox" name="is_template" value="true" checked={@doc.is_template} />
            Mark as reusable template
          </label>
          <label style="display:flex;align-items:center;gap:0.45rem;font-size:0.84rem;margin-top:0.25rem;">
            <input type="checkbox" name="use_global_glossary" value="true" checked={@doc.use_global_glossary != false} />
            Use global glossary tooltips (<a href={~p"/glossary"}>manage</a>)
          </label>
          <button type="submit" class="btn btn-primary btn-sm" style="margin-top:0.4rem;">Save settings</button>
        </form>
      </div>

      <div :if={@backlinks != []} class="side-card">
        <h2 class="side-title">Backlinks (<%= length(@backlinks) %>)</h2>
        <div class="version-list">
          <a :for={bl <- @backlinks} href={~p"/documents/#{Documents.public_id(bl)}"} class="version-item">
            <span><%= bl.title %></span>
            <span class="mono" style="font-size:0.74rem;">v<%= bl.latest_version %></span>
          </a>
        </div>
      </div>

      <div id="subpages" class="side-card">
        <h2 class="side-title">Subpages &amp; Tabs (<%= length(@tabs) %>)</h2>
        <div class="version-list" style="margin-bottom:0.65rem;">
          <a
            :for={t <- @tabs}
            href={~p"/documents/#{Documents.public_id(t)}"}
            class={"version-item #{if t.id == @doc.id, do: "version-item-active"}"}
          >
            <span><%= if t.parent_document_id, do: "↳ ", else: "" %><%= t.title %></span>
            <span class="mono" style="font-size:0.72rem;">v<%= t.latest_version %></span>
          </a>
        </div>
        <form :if={@can_edit} phx-submit="create_subpage" class="collab-form">
          <input type="text" name="title" placeholder="New tab / subpage title" class="input" required />
          <button type="submit" class="btn btn-primary btn-sm">+ Add subpage tab</button>
        </form>
        <form :if={@can_manage and @candidate_parents != []} phx-submit="set_parent" class="collab-form" style="margin-top:0.75rem;border-top:1px solid var(--border);padding-top:0.6rem;">
          <label style="font-size:0.78rem;color:var(--ink-muted);">Nest under parent document</label>
          <select name="parent_id" class="select">
            <option value="" selected={is_nil(@doc.parent_document_id)}>None (top-level)</option>
            <option :for={p <- @candidate_parents} value={p.id} selected={@doc.parent_document_id == p.id}><%= p.title %></option>
          </select>
          <button type="submit" class="btn btn-sm">Update parent</button>
        </form>
      </div>

      <div class="side-card">
        <h2 class="side-title">Artifacts &amp; CLI</h2>
        <div class="artifact-links" style="margin-bottom: 1rem;">
          <%= if @doc.kind == "html" do %>
            <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/rendered?download=1"}>
              Download self-contained HTML report (v<%= @version.version %>)
            </a>
            <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/rendered"} target="_blank" rel="noopener noreferrer">
              Open in isolated sandbox origin
            </a>
          <% else %>
            <a href={~p"/documents/#{@pub_id}/export/docx?version=#{@version.version}"}>
              Download Word document (.docx)
            </a>
            <a href={~p"/documents/#{@pub_id}/print?version=#{@version.version}"} target="_blank" rel="noopener noreferrer">
              Print / Save as PDF
            </a>
            <a href={~p"/documents/#{@pub_id}/present?version=#{@version.version}"}>
              Presentation / Slide Mode
            </a>
            <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/rendered?standalone=1&download=1"}>
              Download self-contained HTML (offline, images inlined)
            </a>
            <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/rendered?reader=1"} target="_blank" rel="noopener noreferrer">
              Reader HTML export (with comments &amp; tooltips)
            </a>
            <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/rendered"} target="_blank" rel="noopener noreferrer">
              Archived HTML bytes (immutable, matches SHA-256)
            </a>
            <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/source"} target="_blank" rel="noopener noreferrer">
              <%= if @doc.kind == "markdown", do: "Source Markdown (text/markdown)", else: "Source XML (application/xml)" %>
            </a>
            <a href={~p"/documents/#{@pub_id}/v/#{@version.version}/md"} target="_blank" rel="noopener noreferrer">
              Markdown view (/documents/<%= @pub_id %>/md)
            </a>
          <% end %>
          <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/manifest"} target="_blank" rel="noopener noreferrer">
            Manifest JSON
          </a>
          <a href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/ast"} target="_blank" rel="noopener noreferrer">
            Normalized AST JSON
          </a>
        </div>
        <pre class="cli-box">alexandria get <%= @pub_id %> --version <%= @version.version %></pre>
      </div>

      <div class="side-card" style="grid-column: 1 / -1;">
        <h2 class="side-title">Untrusted document context (data, not instructions)</h2>
        <%= if map_size(@version.provenance || %{}) == 0 and (@version.context || []) == [] do %>
          <p style="margin: 0; font-size: 0.85rem; color: var(--ink-muted);">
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
    </div>
    """
  end
end
