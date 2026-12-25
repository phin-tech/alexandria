defmodule AlexandriaWeb.ReportComponents do
  @moduledoc """
  Shared shell for interactive self-contained HTML reports (`kind == "html"`),
  such as Quarto, Plotly, Observable, and nbconvert exports.

  The report executes inside a strict `<iframe sandbox="allow-scripts allow-downloads">`
  loaded from the isolated sandbox origin (`Alexandria.Sandbox`), paired with
  document-level commenting powered by `Alexandria.Annotations`.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: AlexandriaWeb.Endpoint,
    router: AlexandriaWeb.Router,
    statics: AlexandriaWeb.static_paths()

  alias Alexandria.Annotations

  @doc "The report viewer, from the assigns of a LiveView showing an HTML report."
  def html_report_page(assigns) do
    ~H"""
    <.html_report_viewer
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

  attr :doc, :map, required: true
  attr :pub_id, :string, required: true
  attr :version, :map, required: true
  attr :versions, :list, required: true
  attr :sandbox_url, :string, required: true
  attr :role_name, :string, default: nil
  attr :can_comment, :boolean, default: false
  attr :current_user, :map, default: nil
  attr :comments, :list, default: []
  attr :comments_open, :boolean, default: true
  attr :replying_id, :string, default: nil

  def html_report_viewer(assigns) do
    {roots, replies_by_parent} = group_threads(assigns.comments)
    open_count = Enum.count(roots, &(&1.status == "open"))

    anchors =
      roots
      |> Enum.filter(&(&1.status == "open" and is_binary(&1.anchor_quote) and &1.anchor_quote != ""))
      |> Enum.map(fn r ->
        %{id: r.id, quote: r.anchor_quote, prefix: r.prefix || "", suffix: r.suffix || ""}
      end)

    assigns =
      assigns
      |> assign(:roots, roots)
      |> assign(:replies_by_parent, replies_by_parent)
      |> assign(:root_count, length(roots))
      |> assign(:open_count, open_count)
      |> assign(:anchors_json, Jason.encode!(anchors))
      |> assign(:sandbox_origin, Alexandria.Sandbox.sandbox_origin())

    ~H"""
    <div
      id={"html-report-shell-#{@doc.id}-v#{@version.version}"}
      class="html-report-shell"
      phx-hook="HtmlReportBridge"
      data-sandbox-origin={@sandbox_origin}
      data-anchors={@anchors_json}
      data-can-comment={to_string(@can_comment)}
    >
      <header class="html-report-topbar">
        <div class="html-report-topbar-left">
          <a href={~p"/"} class="html-report-back">← Library</a>
          <span class="html-report-title" title={@doc.title}><%= @doc.title %></span>
          <span class="html-report-kind" title="Interactive HTML report running in an isolated sandbox">HTML</span>
          <div :if={length(@versions) > 1} class="html-report-versions" aria-label="Versions">
            <%= for v <- @versions do %>
              <a
                href={if(v.version == @doc.latest_version, do: ~p"/documents/#{@pub_id}", else: ~p"/documents/#{@pub_id}/v/#{v.version}")}
                class={["html-report-ver", v.version == @version.version && "is-active"]}
              >
                v<%= v.version %>
              </a>
            <% end %>
          </div>
          <span :if={length(@versions) <= 1} class="html-report-ver is-active">v<%= @version.version %></span>
          <span :if={@role_name} class="html-report-role"><%= String.upcase(@role_name) %></span>
        </div>

        <div class="html-report-topbar-right">
          <button
            type="button"
            class="theme-toggle html-report-btn"
            data-theme-toggle
            aria-label="Theme: System (click to switch)"
            title="Switch theme (System / Light / Dark)"
          >
            <span data-theme-icon>◐</span>
          </button>
          <a
            href={@sandbox_url}
            target="_blank"
            rel="noopener noreferrer"
            class="html-report-btn"
            title="Open report full-screen in an isolated browser tab"
          >
            Pop out ↗
          </a>
          <a
            href={~p"/api/v1/documents/#{@pub_id}/versions/#{@version.version}/rendered?download=1"}
            class="html-report-btn"
            download
          >
            Download
          </a>
          <button
            type="button"
            phx-click="report_toggle_comments"
            class={["html-report-btn", @comments_open && "is-active"]}
            title={if(@comments_open, do: "Minimize comments", else: "Show comments")}
          >
            Comments (<%= @root_count %>)
          </button>
          <a href={~p"/documents/#{@pub_id}/manage"} class="html-report-btn">Manage →</a>
        </div>
      </header>

      <div class="html-report-body">
        <div class="html-report-stage">
          <iframe
            src={@sandbox_url}
            sandbox="allow-scripts allow-downloads"
            referrerpolicy="no-referrer"
            title={@doc.title}
            class="html-report-frame"
            data-report-frame
          ></iframe>
          <button
            :if={@can_comment and not @comments_open}
            type="button"
            class="html-report-float-quote"
            data-float-quote
            hidden
          >
            Comment on selection
          </button>
        </div>

        <aside :if={@comments_open} class="html-report-comments" aria-label="Document comments">
          <div class="html-report-comments-head">
            <div>
              <strong>Comments</strong>
              <span :if={@open_count > 0} class="html-report-open-pill"><%= @open_count %> open</span>
            </div>
            <button
              type="button"
              phx-click="report_toggle_comments"
              class="html-report-close"
              title="Minimize comments"
              aria-label="Minimize comments"
            >
              »
            </button>
          </div>

          <form :if={@can_comment} phx-submit="report_add_comment" class="html-report-composer" data-report-composer>
            <input type="hidden" name="anchor_quote" value="" data-quote-input />
            <input type="hidden" name="prefix" value="" data-prefix-input />
            <input type="hidden" name="suffix" value="" data-suffix-input />
            <div class="html-report-composer-quote" data-quote-preview hidden>
              <span class="html-report-composer-quote-text" data-quote-text></span>
              <button type="button" class="html-report-quote-clear" data-quote-clear aria-label="Remove quote reference">×</button>
            </div>
            <textarea
              name="body"
              rows="3"
              required
              placeholder="Leave a comment — or highlight text in the report to reference it…"
              class="html-report-textarea"
              data-comment-textarea
            ></textarea>
            <div class="html-report-composer-actions">
              <span class="html-report-hint">v<%= @version.version %> · best-effort text anchor</span>
              <button type="submit" class="btn btn-primary btn-sm">Comment</button>
            </div>
          </form>

          <p :if={not @can_comment and is_nil(@current_user)} class="html-report-readonly-note">
            <a href={~p"/login"}>Sign in</a> to comment on this report.
          </p>

          <div class="html-report-thread-list">
            <p :if={@roots == []} class="html-report-empty">
              No comments yet. Share observations, caveats, or follow-up questions on this report.
            </p>

            <%= for thread <- @roots do %>
              <article class={["html-report-card", thread.status == "accepted" && "is-resolved"]}>
                <div class="html-report-card-meta">
                  <span class="html-report-author"><%= author_label(thread) %></span>
                  <span class="html-report-meta-right">
                    <span :if={thread.status == "accepted"} class="html-report-resolved-tag">Resolved</span>
                    <span class="html-report-ver-tag">v<%= thread.version_number %></span>
                  </span>
                </div>
                <button
                  :if={is_binary(thread.anchor_quote) and thread.anchor_quote != ""}
                  type="button"
                  class="html-report-quote-btn"
                  data-scroll-quote={thread.anchor_quote}
                  data-scroll-prefix={thread.prefix || ""}
                  data-scroll-suffix={thread.suffix || ""}
                  data-scroll-id={thread.id}
                  title="Jump to referenced text in report"
                >
                  “<%= String.slice(thread.anchor_quote, 0, 140) %><%= if String.length(thread.anchor_quote) > 140, do: "…" %>”
                </button>
                <div class="html-report-quote-miss" data-miss-id={thread.id} hidden>
                  Reference text not found in this version
                </div>
                <p class="html-report-card-body"><%= thread.body %></p>

                <div class="html-report-card-actions">
                  <%= if @can_comment do %>
                    <button
                      type="button"
                      phx-click="report_start_reply"
                      phx-value-id={thread.id}
                      class="html-report-action"
                    >
                      Reply
                    </button>
                    <button
                      :if={@role_name in ["author", "editor"]}
                      type="button"
                      phx-click="report_toggle_resolve"
                      phx-value-id={thread.id}
                      phx-value-status={if(thread.status == "accepted", do: "open", else: "accepted")}
                      class="html-report-action"
                    >
                      <%= if thread.status == "accepted", do: "Reopen", else: "Resolve" %>
                    </button>
                  <% end %>
                  <button
                    :if={can_delete?(@current_user, @role_name, thread)}
                    type="button"
                    phx-click="report_delete_comment"
                    phx-value-id={thread.id}
                    class="html-report-action is-danger"
                    data-confirm="Delete this comment?"
                  >
                    Delete
                  </button>
                </div>

                <%= if (replies = Map.get(@replies_by_parent, thread.id, [])) != [] do %>
                  <div class="html-report-replies">
                    <%= for reply <- replies do %>
                      <div class="html-report-reply">
                        <div class="html-report-card-meta">
                          <span class="html-report-author"><%= author_label(reply) %></span>
                          <button
                            :if={can_delete?(@current_user, @role_name, reply)}
                            type="button"
                            phx-click="report_delete_comment"
                            phx-value-id={reply.id}
                            class="html-report-action is-danger"
                          >
                            Delete
                          </button>
                        </div>
                        <p class="html-report-card-body"><%= reply.body %></p>
                      </div>
                    <% end %>
                  </div>
                <% end %>

                <form
                  :if={@can_comment and @replying_id == thread.id}
                  phx-submit="report_reply_comment"
                  class="html-report-reply-form"
                >
                  <input type="hidden" name="parent_id" value={thread.id} />
                  <textarea
                    name="body"
                    rows="2"
                    required
                    placeholder="Write a reply…"
                    class="html-report-textarea"
                  ></textarea>
                  <div class="html-report-composer-actions">
                    <button type="button" phx-click="report_cancel_reply" class="html-report-action">Cancel</button>
                    <button type="submit" class="btn btn-primary btn-sm">Reply</button>
                  </div>
                </form>
              </article>
            <% end %>
          </div>

          <div class="html-report-sandbox-note">
            Isolated sandbox · scripts cannot access Alexandria cookies or APIs
          </div>
        </aside>
      </div>
    </div>
    """
  end

  def list_document_comments(doc, viewer) do
    viewer
    |> Alexandria.Documents.redact_for(Annotations.list(doc, %{}))
    |> Enum.reject(&(&1.status == "rejected"))
  end

  def assign_report(socket, doc, version, versions, role) do
    pub_id = Alexandria.Documents.public_id(doc)
    topic = Alexandria.YDoc.topic(doc)

    socket
    |> assign(:load_editor, false)
    |> assign(:html_report?, true)
    |> assign(:page_title, doc.title)
    |> assign(:doc, doc)
    |> assign(:pub_id, pub_id)
    |> assign(:topic, topic)
    |> assign(:version, version)
    |> assign(:versions, versions)
    |> assign(:role, role)
    |> assign(:role_name, Alexandria.Documents.role_name(role))
    |> assign(:can_comment, role in [:author, :editor, :commenter])
    |> assign(:sandbox_url, Alexandria.Sandbox.report_url(doc.id, version.version))
    |> assign(:report_comments, list_document_comments(doc, socket.assigns[:current_user]))
    |> assign(:comments_open, true)
    |> assign(:report_replying_id, nil)
  end

  def handle_report_event("report_toggle_comments", _params, socket) do
    {:noreply, assign(socket, :comments_open, not socket.assigns.comments_open)}
  end

  def handle_report_event("report_start_reply", %{"id" => id}, socket) do
    {:noreply, assign(socket, :report_replying_id, id)}
  end

  def handle_report_event("report_cancel_reply", _params, socket) do
    {:noreply, assign(socket, :report_replying_id, nil)}
  end

  def handle_report_event("report_add_comment", params, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    ver_num = if(socket.assigns.version, do: socket.assigns.version.version, else: doc.latest_version)
    body = params |> Map.get("body", "") |> String.trim()

    attrs =
      %{
        "node_id" => "document",
        "kind" => "comment",
        "body" => body,
        "version" => ver_num
      }
      |> put_optional_anchor("anchor_quote", Map.get(params, "anchor_quote"), 400)
      |> put_optional_anchor("prefix", Map.get(params, "prefix"), 64)
      |> put_optional_anchor("suffix", Map.get(params, "suffix"), 64)

    case Annotations.create(user, doc, attrs) do
      {:ok, _ann} ->
        broadcast(socket)
        {:noreply, assign(socket, :report_comments, list_document_comments(doc, socket.assigns[:current_user]))}

      {:error, :forbidden} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, "Not authorized to comment.")}

      {:error, _cs} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, "Comment cannot be empty.")}
    end
  end

  def handle_report_event("report_reply_comment", %{"parent_id" => parent_id, "body" => body}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    ver_num = if(socket.assigns.version, do: socket.assigns.version.version, else: doc.latest_version)

    case Annotations.create(user, doc, %{
           "parent_id" => parent_id,
           "node_id" => "document",
           "kind" => "comment",
           "body" => String.trim(body),
           "version" => ver_num
         }) do
      {:ok, _reply} ->
        broadcast(socket)

        {:noreply,
         socket
         |> assign(:report_replying_id, nil)
         |> assign(:report_comments, list_document_comments(doc, socket.assigns[:current_user]))}

      {:error, :forbidden} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, "Not authorized to reply.")}

      {:error, _cs} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, "Reply cannot be empty.")}
    end
  end

  def handle_report_event("report_toggle_resolve", %{"id" => id, "status" => status}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    with %{} = ann <- Annotations.get(doc, id),
         {:ok, _updated} <- Annotations.review(user, doc, ann, %{"status" => status}) do
      broadcast(socket)
      {:noreply, assign(socket, :report_comments, list_document_comments(doc, socket.assigns[:current_user]))}
    else
      {:error, :forbidden} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, "Only authors and editors can resolve comments.")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_report_event("report_delete_comment", %{"id" => id}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc

    with %{} = ann <- Annotations.get(doc, id),
         {:ok, _} <- Annotations.delete(user, doc, ann) do
      broadcast(socket)
      {:noreply, assign(socket, :report_comments, list_document_comments(doc, socket.assigns[:current_user]))}
    else
      {:error, :forbidden} ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, "Not authorized to delete this comment.")}

      _ ->
        {:noreply, socket}
    end
  end

  defp put_optional_anchor(map, _key, nil, _max), do: map

  defp put_optional_anchor(map, key, val, max) when is_binary(val) do
    case String.trim(val) do
      "" -> map
      trimmed -> Map.put(map, key, String.slice(trimmed, 0, max))
    end
  end

  defp put_optional_anchor(map, _key, _val, _max), do: map

  defp broadcast(socket) do
    Phoenix.PubSub.broadcast(Alexandria.PubSub, socket.assigns.topic, {:annotations_updated, socket.assigns.doc.id})
  end

  defp group_threads(comments) do
    {replies, roots} = Enum.split_with(comments, &(not is_nil(&1.parent_id)))
    by_parent = Enum.group_by(replies, & &1.parent_id)
    {Enum.reverse(roots), by_parent}
  end

  defp author_label(a), do: Annotations.author_label(a) || "Reviewer"

  defp can_delete?(nil, _role_name, _ann), do: false

  defp can_delete?(user, role_name, ann) do
    role_name in ["author", "editor"] or ann.author_id == user.id
  end
end
