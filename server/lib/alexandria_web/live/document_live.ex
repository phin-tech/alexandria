defmodule AlexandriaWeb.DocumentLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.{Accounts, Annotations, Documents, Publishing}

  @filter_statuses ~w(all open accepted revised rejected)
  @collab_roles ~w(author editor commenter viewer)

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns[:current_user]
    id = params["id"]
    ver_param = params["version"] || "latest"

    case Documents.authorize_role(user, id, :read) do
      {:ok, doc, role} ->
        versions = Documents.list_versions(doc)
        version = Documents.get_version(doc, ver_param)

        if is_nil(version) do
          {:ok,
           socket
           |> put_flash(:error, "Version not found.")
           |> redirect(to: ~p"/documents/#{Documents.public_id(doc)}")}
        else
          via_uuid = is_binary(doc.slug) and doc.slug != "" and id != doc.slug
          owner = Accounts.get_user(doc.owner_id)
          node_options = load_node_options(version)
          default_node_id = case node_options do
            [{first_id, _} | _] -> first_id
            [] -> ""
          end

          socket =
            socket
            |> assign(:page_title, "#{version.title} (v#{version.version})")
            |> assign(:doc, doc)
            |> assign(:version, version)
            |> assign(:versions, versions)
            |> assign(:via_uuid, via_uuid)
            |> assign(:my_role, role)
            |> assign(:can_manage, Documents.can_manage?(user, doc))
            |> assign(:can_edit, Documents.can_edit?(user, doc))
            |> assign(:can_comment, Documents.can_comment?(user, doc))
            |> assign(:owner, owner)
            |> assign(:collab_roles, @collab_roles)
            |> assign(:collab_email, "")
            |> assign(:collab_role, "commenter")
            |> assign(:node_options, node_options)
            |> assign(:ann_filter, "all")
            |> assign(:filter_statuses, @filter_statuses)
            |> assign(:ann_node_id, default_node_id)
            |> assign(:ann_kind, "comment")
            |> assign(:ann_term, "")
            |> assign(:ann_title, "")
            |> assign(:ann_quote, "")
            |> assign(:ann_body, "")
            |> assign(:revising_id, nil)
            |> assign(:review_term, "")
            |> assign(:review_title, "")
            |> assign(:review_body, "")
            |> assign(:review_note, "")
            |> load_collaborators()
            |> load_annotations()

          {:ok, socket}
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

  def handle_event("collab_form_change", params, socket) do
    {:noreply,
     socket
     |> assign(:collab_email, params["email"] || socket.assigns.collab_email)
     |> assign(:collab_role, params["role"] || socket.assigns.collab_role)}
  end

  def handle_event("add_collaborator", %{"email" => email, "role" => role}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    if not Documents.can_manage?(user, doc) do
      {:noreply, put_flash(socket, :error, "Only the document author can manage collaborators.")}
    else
      case Documents.upsert_collaborator(user, doc, %{"email" => email, "role" => role}) do
        {:ok, collab} ->
          {:noreply,
           socket
           |> assign(:collab_email, "")
           |> load_collaborators()
           |> put_flash(:info, "Saved #{collab.user.email} as #{collab.role}.")}

        {:error, :user_not_found} ->
          {:noreply, put_flash(socket, :error, "No Alexandria user found with email #{email}.")}

        {:error, :cannot_modify_owner} ->
          {:noreply, put_flash(socket, :error, "The document owner is always author.")}

        {:error, :invalid_role} ->
          {:noreply, put_flash(socket, :error, "Invalid collaborator role.")}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Could not add collaborator.")}
      end
    end
  end

  def handle_event("change_collaborator_role", %{"email" => email, "role" => role}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.upsert_collaborator(user, doc, %{"email" => email, "role" => role}) do
      {:ok, collab} ->
        {:noreply,
         socket
         |> load_collaborators()
         |> put_flash(:info, "Updated #{collab.user.email} to #{collab.role}.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not update collaborator role.")}
    end
  end

  def handle_event("remove_collaborator", %{"user_id" => target_id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Documents.remove_collaborator(user, doc, target_id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> load_collaborators()
         |> put_flash(:info, "Collaborator removed.")}

      {:error, :cannot_remove_owner} ->
        {:noreply, put_flash(socket, :error, "Document owner cannot be removed.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not remove collaborator.")}
    end
  end

  def handle_event("filter_annotations", %{"status" => status}, socket) do
    filter = if status in @filter_statuses, do: status, else: "all"

    {:noreply,
     socket
     |> assign(:ann_filter, filter)
     |> load_annotations()}
  end

  def handle_event("annotation_form_change", params, socket) do
    {:noreply,
     socket
     |> assign(:ann_node_id, params["node_id"] || socket.assigns.ann_node_id)
     |> assign(:ann_kind, params["kind"] || socket.assigns.ann_kind)
     |> assign(:ann_term, params["term"] || socket.assigns.ann_term)
     |> assign(:ann_title, params["title"] || socket.assigns.ann_title)
     |> assign(:ann_quote, params["anchor_quote"] || socket.assigns.ann_quote)
     |> assign(:ann_body, params["body"] || socket.assigns.ann_body)}
  end

  def handle_event("create_annotation", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    version = socket.assigns.version

    if not Documents.can_comment?(user, doc) do
      {:noreply, put_flash(socket, :error, "You do not have permission to annotate this document.")}
    else
      attrs = %{
        "node_id" => params["node_id"],
        "kind" => params["kind"],
        "term" => params["term"],
        "title" => params["title"],
        "anchor_quote" => params["anchor_quote"],
        "body" => params["body"],
        "version" => version.version
      }

      case Annotations.create(user, doc, attrs) do
        {:ok, _ann} ->
          {:noreply,
           socket
           |> assign(:ann_term, "")
           |> assign(:ann_title, "")
           |> assign(:ann_quote, "")
           |> assign(:ann_body, "")
           |> load_annotations()
           |> put_flash(:info, "Annotation saved.")}

        {:error, %Ecto.Changeset{} = cs} ->
          msg =
            cs
            |> Ecto.Changeset.traverse_errors(fn {m, _} -> m end)
            |> Enum.map(fn {k, vs} -> "#{k}: #{Enum.join(vs, ", ")}" end)
            |> Enum.join(" · ")

          {:noreply, put_flash(socket, :error, "Could not save annotation — #{msg}")}

        {:error, :forbidden} ->
          {:noreply, put_flash(socket, :error, "Viewer role cannot create annotations.")}
      end
    end
  end

  def handle_event("review_annotation", %{"id" => ann_id, "status" => status}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    with true <- Documents.can_edit?(user, doc),
         %{} = ann <- Annotations.get(doc, ann_id),
         {:ok, _updated} <- Annotations.review(user, doc, ann, %{"status" => status}) do
      {:noreply,
       socket
       |> assign(:revising_id, nil)
       |> load_annotations()
       |> put_flash(:info, "Proposal marked #{status}.")}
    else
      false -> {:noreply, put_flash(socket, :error, "Only author or editor can review proposals.")}
      nil -> {:noreply, put_flash(socket, :error, "Annotation not found.")}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Could not update proposal status.")}
    end
  end

  def handle_event("start_revise", %{"id" => ann_id}, socket) do
    doc = socket.assigns.doc

    case Annotations.get(doc, ann_id) do
      nil ->
        {:noreply, socket}

      ann ->
        {:noreply,
         socket
         |> assign(:revising_id, ann.id)
         |> assign(:review_term, ann.resolution_term || ann.term || "")
         |> assign(:review_title, ann.resolution_title || ann.title || "")
         |> assign(:review_body, ann.resolution_body || ann.body || "")
         |> assign(:review_note, ann.reviewer_note || "")}
    end
  end

  def handle_event("cancel_revise", _params, socket) do
    {:noreply, assign(socket, :revising_id, nil)}
  end

  def handle_event("submit_revise", %{"annotation_id" => ann_id} = params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    with true <- Documents.can_edit?(user, doc),
         %{} = ann <- Annotations.get(doc, ann_id),
         {:ok, _updated} <-
           Annotations.review(user, doc, ann, %{
             "status" => "revised",
             "resolution_term" => params["resolution_term"],
             "resolution_title" => params["resolution_title"],
             "resolution_body" => params["resolution_body"],
             "reviewer_note" => params["reviewer_note"]
           }) do
      {:noreply,
       socket
       |> assign(:revising_id, nil)
       |> load_annotations()
       |> put_flash(:info, "Proposal revised and marked ready to incorporate.")}
    else
      false -> {:noreply, put_flash(socket, :error, "Only author or editor can review proposals.")}
      nil -> {:noreply, put_flash(socket, :error, "Annotation not found.")}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Could not save revision.")}
    end
  end

  def handle_event("delete_annotation", %{"id" => ann_id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    with %{} = ann <- Annotations.get(doc, ann_id),
         {:ok, _} <- Annotations.delete(user, doc, ann) do
      {:noreply,
       socket
       |> load_annotations()
       |> put_flash(:info, "Annotation deleted.")}
    else
      nil -> {:noreply, put_flash(socket, :error, "Annotation not found.")}
      {:error, :forbidden} -> {:noreply, put_flash(socket, :error, "Not authorized to delete this annotation.")}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Could not delete annotation.")}
    end
  end

  def handle_event("incorporate_proposals", _params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    case Publishing.incorporate_proposals(user, doc) do
      {:ok, %{document: updated_doc, version: new_version, incorporated: applied}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Incorporated #{length(applied)} proposal(s) into immutable v#{new_version.version}.")
         |> push_navigate(to: ~p"/documents/#{Documents.public_id(updated_doc)}/v/#{new_version.version}")}

      {:error, :no_proposals} ->
        {:noreply, put_flash(socket, :error, "No accepted or revised proposals waiting to be incorporated.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only author or editor can incorporate proposals.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to incorporate proposals: #{inspect(reason)}")}
    end
  end

  # ---------------------------------------------------------------------------
  # Data helpers
  # ---------------------------------------------------------------------------

  defp load_collaborators(socket) do
    collabs = Documents.list_collaborators(socket.assigns.doc)
    assign(socket, :collaborators, collabs)
  end

  defp load_annotations(socket) do
    doc = socket.assigns.doc
    filter = socket.assigns.ann_filter
    filters = if filter == "all", do: %{}, else: %{"status" => filter}

    annotations = Annotations.list(doc, filters)
    all_count = length(Annotations.list(doc))
    open_count = Annotations.count_open(doc)
    incorporatable_count = Annotations.count_incorporatable(doc)

    socket
    |> assign(:annotations, annotations)
    |> assign(:annotations_total, all_count)
    |> assign(:annotations_open_count, open_count)
    |> assign(:incorporatable_count, incorporatable_count)
  end

  defp load_node_options(version) do
    with {:ok, ast_json} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(ast_json) do
      Annotations.extract_node_ids(ast)
    else
      _ -> []
    end
  end

  defp can_delete_annotation?(user, can_edit, ann) do
    can_edit or (not is_nil(user) and ann.author_id == user.id)
  end

  defp proposal_kind?(kind), do: kind in ["definition", "footnote", "revision"]

  defp party_label(nil), do: "Unknown"
  defp party_label(%{name: name, email: _}) when is_binary(name) and name != "", do: name
  defp party_label(%{email: email}) when is_binary(email), do: email

  defp format_origin(origin) when is_map(origin) and map_size(origin) > 0 do
    [origin["agent"], origin["model"], origin["harness"]]
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.join(" · ")
  end

  defp format_origin(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <div style="display: flex; align-items: center; gap: 0.6rem; margin-bottom: 0.4rem; flex-wrap: wrap;">
          <.visibility_badge visibility={@doc.visibility} />
          <.status_badge status={@version.status} />
          <.role_badge :if={@my_role} role={@my_role} />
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
        <%= if @can_manage do %>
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
        <a href="#annotations" class="btn btn-sm">
          Annotations (<%= @annotations_total %>)
        </a>
        <a
          href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/rendered?reader=1"}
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
          <h2 class="side-title">Collaborators</h2>
          <div class="collab-list">
            <div :if={@owner} class="collab-row">
              <div class="collab-info">
                <span class="collab-email"><%= @owner.email %></span>
                <span class="collab-sub">Owner</span>
              </div>
              <.role_badge role={:author} />
            </div>
            <%= for c <- @collaborators do %>
              <div class="collab-row">
                <div class="collab-info">
                  <span class="collab-email"><%= c.user.email %></span>
                </div>
                <div class="collab-actions">
                  <%= if @can_manage do %>
                    <form phx-change="change_collaborator_role" style="margin: 0;">
                      <input type="hidden" name="email" value={c.user.email} />
                      <select name="role" class="select select-xs" aria-label={"Role for #{c.user.email}"}>
                        <%= for r <- @collab_roles do %>
                          <option value={r} selected={c.role == r}><%= r %></option>
                        <% end %>
                      </select>
                    </form>
                    <button
                      type="button"
                      phx-click="remove_collaborator"
                      phx-value-user_id={c.user_id}
                      class="btn-link-danger"
                      title="Remove collaborator"
                    >
                      ×
                    </button>
                  <% else %>
                    <.role_badge role={c.role} />
                  <% end %>
                </div>
              </div>
            <% end %>
          </div>

          <%= if @can_manage do %>
            <form phx-submit="add_collaborator" phx-change="collab_form_change" class="collab-form">
              <input
                type="email"
                name="email"
                value={@collab_email}
                placeholder="colleague@example.com"
                required
                class="input input-sm"
              />
              <div style="display: flex; gap: 0.45rem;">
                <select name="role" class="select input-sm" style="flex: 1;">
                  <%= for r <- @collab_roles do %>
                    <option value={r} selected={@collab_role == r}><%= r %></option>
                  <% end %>
                </select>
                <button type="submit" class="btn btn-sm btn-primary">Add</button>
              </div>
            </form>
          <% end %>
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
            <a href={~p"/api/v1/documents/#{Documents.public_id(@doc)}/versions/#{@version.version}/rendered?reader=1"} target="_blank" rel="noopener noreferrer">
              Standalone reader view
            </a>
          </div>
        </div>

        <div class="side-card">
          <h2 class="side-title">CLI Retrieval</h2>
          <pre class="cli-box">alexandria get <%= Documents.public_id(@doc) %> --version <%= @version.version %></pre>
        </div>
      </aside>
    </div>

    <section id="annotations" class="annotations-section">
      <div class="annotations-header">
        <div>
          <h2 class="annotations-title">Annotations &amp; Proposals</h2>
          <p class="annotations-subtitle">
            Anchored explanations, definitions, footnotes, and comments — treated strictly as untrusted data until incorporated into a new immutable version.
          </p>
        </div>
        <div :if={@can_edit and @incorporatable_count > 0}>
          <button
            type="button"
            phx-click="incorporate_proposals"
            class="btn btn-primary"
          >
            Incorporate <%= @incorporatable_count %> accepted into v<%= @doc.latest_version + 1 %>
          </button>
        </div>
      </div>

      <div class="ann-tabs" role="tablist" aria-label="Filter annotations by status">
        <%= for s <- @filter_statuses do %>
          <button
            type="button"
            role="tab"
            aria-selected={@ann_filter == s}
            phx-click="filter_annotations"
            phx-value-status={s}
            class={"ann-tab #{if @ann_filter == s, do: "ann-tab-active"}"}
          >
            <%= String.capitalize(s) %>
            <span :if={s == "open" and @annotations_open_count > 0} class="ann-tab-count"><%= @annotations_open_count %></span>
            <span :if={s == "all" and @annotations_total > 0} class="ann-tab-count"><%= @annotations_total %></span>
          </button>
        <% end %>
      </div>

      <%= if @can_comment do %>
        <form phx-submit="create_annotation" phx-change="annotation_form_change" class="ann-composer panel">
          <div class="ann-composer-row">
            <div class="field" style="flex: 2; margin-bottom: 0;">
              <label for="ann-node">Anchor node</label>
              <%= if @node_options != [] do %>
                <select id="ann-node" name="node_id" class="select">
                  <%= for {nid, nlabel} <- @node_options do %>
                    <option value={nid} selected={@ann_node_id == nid}><%= nlabel %> (<%= nid %>)</option>
                  <% end %>
                </select>
              <% else %>
                <input id="ann-node" type="text" name="node_id" value={@ann_node_id} placeholder="overview" required class="input" />
              <% end %>
            </div>
            <div class="field" style="flex: 1; margin-bottom: 0;">
              <label for="ann-kind">Kind</label>
              <select id="ann-kind" name="kind" class="select">
                <option value="comment" selected={@ann_kind == "comment"}>Comment</option>
                <option value="definition" selected={@ann_kind == "definition"}>Proposed definition</option>
                <option value="footnote" selected={@ann_kind == "footnote"}>Proposed footnote</option>
                <option value="revision" selected={@ann_kind == "revision"}>Proposed revision</option>
              </select>
            </div>
          </div>

          <div :if={@ann_kind == "definition"} class="field" style="margin-top: 0.75rem; margin-bottom: 0;">
            <label for="ann-term">Term (required for definitions)</label>
            <input id="ann-term" type="text" name="term" value={@ann_term} placeholder="e.g. ztunnel" required class="input" />
          </div>

          <div :if={@ann_kind in ["footnote", "revision"]} class="field" style="margin-top: 0.75rem; margin-bottom: 0;">
            <label for="ann-title">Heading (optional)</label>
            <input id="ann-title" type="text" name="title" value={@ann_title} placeholder="e.g. Clarification on L4 encryption" class="input" />
          </div>

          <div class="field" style="margin-top: 0.75rem; margin-bottom: 0;">
            <label for="ann-quote">Quoted passage (optional)</label>
            <input id="ann-quote" type="text" name="anchor_quote" value={@ann_quote} placeholder="Paste a short excerpt for context" class="input" />
          </div>

          <div class="field" style="margin-top: 0.75rem; margin-bottom: 0;">
            <label for="ann-body">
              <%= if @ann_kind == "definition", do: "Proposed plain-English meaning", else: "Body" %>
            </label>
            <textarea
              id="ann-body"
              name="body"
              rows="3"
              required
              placeholder="Write your note or proposed explanation..."
              class="textarea"
            ><%= @ann_body %></textarea>
          </div>

          <div style="display: flex; justify-content: flex-end; margin-top: 0.85rem;">
            <button type="submit" class="btn btn-primary btn-sm">Add <%= @ann_kind %></button>
          </div>
        </form>
      <% else %>
        <div class="notice notice-warn" style="margin-bottom: 1.15rem;">
          <%= if @current_user do %>
            Your role (<%= @my_role || "viewer" %>) is read-only. Ask the document author for commenter, editor, or author access to propose annotations.
          <% else %>
            <a href={~p"/login"}>Sign in</a> to submit annotations or proposed explanations on documents where you have commenter, editor, or author access.
          <% end %>
        </div>
      <% end %>

      <%= if @annotations == [] do %>
        <div class="empty-state" style="padding: 2.25rem 1.25rem;">
          <p style="margin: 0;">No annotations match this filter yet.</p>
        </div>
      <% else %>
        <div class="ann-list">
          <%= for ann <- @annotations do %>
            <article class="ann-card">
              <div class="ann-card-head">
                <div style="display: flex; align-items: center; gap: 0.45rem; flex-wrap: wrap;">
                  <span class={"badge badge-kind badge-kind-#{ann.kind}"}><%= ann.kind %></span>
                  <span class={"badge badge-ann-#{ann.status}"}><%= ann.status %></span>
                  <span class="mono ann-anchor">#<%= ann.node_id %></span>
                  <span :if={ann.version_number} class="mono ann-meta">from v<%= ann.version_number %></span>
                  <span :if={ann.incorporated_version} class="badge badge-incorporated">
                    in v<%= ann.incorporated_version %>
                  </span>
                </div>
                <span class="ann-meta">
                  <%= party_label(ann.author) %> · <%= format_timestamp(ann.inserted_at) %>
                </span>
              </div>

              <div :if={format_origin(ann.origin)} class="ann-origin">
                Origin: <span class="mono"><%= format_origin(ann.origin) %></span>
              </div>

              <blockquote :if={ann.anchor_quote} class="ann-quote">
                “<%= ann.anchor_quote %>”
              </blockquote>

              <div :if={ann.term || ann.resolution_term} class="ann-term">
                <strong><%= ann.resolution_term || ann.term %></strong>
              </div>
              <div :if={ann.title || ann.resolution_title} class="ann-card-title">
                <%= ann.resolution_title || ann.title %>
              </div>

              <p class="ann-body"><%= ann.resolution_body || ann.body %></p>

              <div :if={ann.resolution_body && ann.resolution_body != ann.body} class="ann-orig">
                <span class="ann-meta">Original proposal:</span> <%= ann.body %>
              </div>

              <div :if={ann.reviewer_note} class="ann-reviewer-note">
                <strong>Reviewer note</strong> (<%= party_label(ann.reviewer) %>): <%= ann.reviewer_note %>
              </div>

              <div :if={@revising_id == ann.id and @can_edit} class="ann-revise-box">
                <form phx-submit="submit_revise">
                  <input type="hidden" name="annotation_id" value={ann.id} />
                  <div :if={ann.kind == "definition"} class="field" style="margin-bottom: 0.6rem;">
                    <label>Revised term</label>
                    <input type="text" name="resolution_term" value={@review_term} class="input input-sm" />
                  </div>
                  <div :if={ann.kind in ["footnote", "revision"]} class="field" style="margin-bottom: 0.6rem;">
                    <label>Revised heading</label>
                    <input type="text" name="resolution_title" value={@review_title} class="input input-sm" />
                  </div>
                  <div class="field" style="margin-bottom: 0.6rem;">
                    <label>Revised text to incorporate</label>
                    <textarea name="resolution_body" rows="3" required class="textarea"><%= @review_body %></textarea>
                  </div>
                  <div class="field" style="margin-bottom: 0.7rem;">
                    <label>Reviewer note (optional)</label>
                    <input type="text" name="reviewer_note" value={@review_note} class="input input-sm" />
                  </div>
                  <div class="button-row">
                    <button type="submit" class="btn btn-sm btn-primary">Save revision</button>
                    <button type="button" phx-click="cancel_revise" class="btn btn-sm">Cancel</button>
                  </div>
                </form>
              </div>

              <div class="ann-actions">
                <div class="button-row">
                  <%= if @can_edit and is_nil(ann.incorporated_version) and proposal_kind?(ann.kind) do %>
                    <button
                      :if={ann.status != "accepted"}
                      type="button"
                      phx-click="review_annotation"
                      phx-value-id={ann.id}
                      phx-value-status="accepted"
                      class="btn btn-sm"
                    >
                      Accept
                    </button>
                    <button
                      type="button"
                      phx-click="start_revise"
                      phx-value-id={ann.id}
                      class="btn btn-sm"
                    >
                      Revise
                    </button>
                    <button
                      :if={ann.status != "rejected"}
                      type="button"
                      phx-click="review_annotation"
                      phx-value-id={ann.id}
                      phx-value-status="rejected"
                      class="btn btn-sm"
                    >
                      Reject
                    </button>
                  <% end %>
                </div>
                <button
                  :if={can_delete_annotation?(@current_user, @can_edit, ann)}
                  type="button"
                  phx-click="delete_annotation"
                  phx-value-id={ann.id}
                  class="btn-link-danger"
                  style="font-size: 0.8rem;"
                >
                  Delete
                </button>
              </div>
            </article>
          <% end %>
        </div>
      <% end %>
    </section>
    """
  end
end
