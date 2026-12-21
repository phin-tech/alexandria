defmodule AlexandriaWeb.NotificationsLive do
  @moduledoc """
  In-app notification inbox (`/notifications`) for comments, `@agent` requests,
  review decisions, and version restores.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.Notifications

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    items = Notifications.list_for_user(user)
    unread = Notifications.unread_count(user)

    {:ok,
     socket
     |> assign(:page_title, "Notifications")
     |> assign(:items, items)
     |> assign(:unread_count, unread)}
  end

  @impl true
  def handle_event("mark_read", %{"id" => id}, socket) do
    user = socket.assigns.current_user
    Notifications.mark_read(user, id)

    {:noreply,
     socket
     |> assign(:items, Notifications.list_for_user(user))
     |> assign(:unread_count, Notifications.unread_count(user))}
  end

  @impl true
  def handle_event("mark_all_read", _params, socket) do
    user = socket.assigns.current_user
    Notifications.mark_all_read(user)

    {:noreply,
     socket
     |> assign(:items, Notifications.list_for_user(user))
     |> assign(:unread_count, 0)
     |> put_flash(:info, "All notifications marked read.")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Notifications</h1>
        <p class="page-subtitle">
          Comments, <code>@agent</code> requests, reviews, and version updates across your documents.
        </p>
      </div>
      <div class="button-row">
        <button :if={@unread_count > 0} type="button" phx-click="mark_all_read" class="btn btn-sm">
          Mark all read (<%= @unread_count %>)
        </button>
        <a href={~p"/"} class="btn btn-sm">← Library</a>
      </div>
    </div>

    <%= if @items == [] do %>
      <div class="empty-state">
        <h3>All caught up</h3>
        <p>You'll see new comments, mentions, <code>@agent</code> requests, and review updates here.</p>
      </div>
    <% else %>
      <div class="doc-list">
        <%= for n <- @items do %>
          <div class={"doc-row #{if is_nil(n.read_at), do: "notif-unread"}"} style={if is_nil(n.read_at), do: "border-left: 3px solid var(--accent, #2563eb);", else: ""}>
            <div class="doc-row-main">
              <div class="doc-row-heading">
                <a href={n.href || "/"} class="doc-row-title" style="text-decoration:none;color:inherit;"><%= n.title %></a>
                <span class="tag"><%= n.kind %></span>
                <span :if={n.actor_name} style="font-size:0.78rem;color:var(--ink-muted);">by <%= n.actor_name %></span>
              </div>
              <p :if={n.body && n.body != ""} class="doc-row-subtitle" style="margin-top:0.2rem;"><%= n.body %></p>
            </div>
            <div class="doc-row-meta" style="display:flex;align-items:center;gap:0.6rem;">
              <span style="font-size:0.76rem;color:var(--ink-muted);"><%= Calendar.strftime(n.inserted_at, "%b %-d, %H:%M") %></span>
              <button :if={is_nil(n.read_at)} type="button" phx-click="mark_read" phx-value-id={n.id} class="btn btn-sm">
                Mark read
              </button>
            </div>
          </div>
        <% end %>
      </div>
    <% end %>
    """
  end
end
