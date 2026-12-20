defmodule AlexandriaWeb.TokensLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.Accounts

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    {:ok,
     socket
     |> assign(:page_title, "API Tokens")
     |> assign(:name, "cli")
     |> assign(:new_plaintext_token, nil)
     |> assign(:tokens, Accounts.list_api_tokens(user))}
  end

  @impl true
  def handle_event("create", %{"name" => name}, socket) do
    user = socket.assigns.current_user

    case Accounts.create_api_token(user, name) do
      {:ok, _token, plaintext} ->
        {:noreply,
         socket
         |> assign(:new_plaintext_token, plaintext)
         |> assign(:name, "cli")
         |> assign(:tokens, Accounts.list_api_tokens(user))
         |> put_flash(:info, "API token created.")}

      {:error, _cs} ->
        {:noreply, put_flash(socket, :error, "Could not create API token.")}
    end
  end

  @impl true
  def handle_event("revoke", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    case Accounts.revoke_api_token(user, id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:tokens, Accounts.list_api_tokens(user))
         |> put_flash(:info, "API token revoked.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Token not found.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">API Tokens</h1>
        <p class="page-subtitle">
          Bearer tokens for the Alexandria CLI, MCP server, and automated publishing workflows.
          Only SHA-256 hashes are stored.
        </p>
      </div>
    </div>

    <div :if={@new_plaintext_token} class="token-reveal" role="alert">
      <strong>Copy this token now — it will not be shown again:</strong>
      <code><%= @new_plaintext_token %></code>
    </div>

    <div class="panel" style="margin-bottom: 1.5rem;">
      <form phx-submit="create" class="button-row" style="align-items: flex-end;">
        <div class="field" style="flex: 1 1 260px; margin-bottom: 0;">
          <label for="token_name">Token label</label>
          <input id="token_name" name="name" type="text" value={@name} class="input" required maxlength="80" placeholder="laptop-cli" />
        </div>
        <button type="submit" class="btn btn-primary">Create token</button>
      </form>
    </div>

    <div class="panel">
      <%= if @tokens == [] do %>
        <p style="margin: 0; color: var(--ink-secondary);">No API tokens created yet.</p>
      <% else %>
        <table class="data-table">
          <thead>
            <tr>
              <th>Label</th>
              <th>Prefix</th>
              <th>Created</th>
              <th>Last used</th>
              <th>Status</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <%= for token <- @tokens do %>
              <tr>
                <td><%= token.name %></td>
                <td class="mono"><%= token.token_prefix %>…</td>
                <td><%= format_timestamp(token.inserted_at) %></td>
                <td><%= format_timestamp(token.last_used_at) %></td>
                <td>
                  <%= if token.revoked_at do %>
                    <span class="badge badge-private">Revoked</span>
                  <% else %>
                    <span class="badge badge-shared">Active</span>
                  <% end %>
                </td>
                <td style="text-align: right;">
                  <button
                    :if={is_nil(token.revoked_at)}
                    type="button"
                    phx-click="revoke"
                    phx-value-id={token.id}
                    class="btn btn-danger btn-sm"
                  >
                    Revoke
                  </button>
                </td>
              </tr>
            <% end %>
          </tbody>
        </table>
      <% end %>
    </div>
    """
  end
end
