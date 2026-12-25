defmodule AlexandriaWeb.AdminUsersLive do
  @moduledoc """
  Admin-only user management page (`/admin/users`).

  Lets administrators inspect accounts, manually create users when public
  sign-ups are disabled (`ALLOW_SIGNUPS=false`), promote/demote admins, reset
  passwords, and delete accounts.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.Accounts
  alias Alexandria.Accounts.OIDC

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Admin · Users")
     |> assign(:signups_enabled, Accounts.signups_enabled?())
     |> assign(:users, Accounts.list_users())
     |> assign(:allowed_emails, Accounts.list_allowed_emails())
     |> assign(:reset_user_id, nil)
     |> assign(:new_email, "")
     |> assign(:new_name, "")}
  end

  @impl true
  def handle_event("create_user", params, socket) do
    attrs = %{
      "email" => params["email"],
      "name" => params["name"],
      "password" => params["password"],
      "is_admin" => params["is_admin"] == "true"
    }

    case Accounts.create_user_by_admin(attrs) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:users, Accounts.list_users())
         |> assign(:new_email, "")
         |> assign(:new_name, "")
         |> put_flash(:info, "Created account for #{user.email}.")}

      {:error, cs} ->
        {:noreply,
         socket
         |> assign(:new_email, params["email"] || "")
         |> assign(:new_name, params["name"] || "")
         |> put_flash(:error, format_errors(cs))}
    end
  end

  @impl true
  def handle_event("allow_email", %{"email" => email}, socket) do
    case Accounts.allow_email(email) do
      {:ok, allowed} ->
        {:noreply,
         socket
         |> assign(:allowed_emails, Accounts.list_allowed_emails())
         |> put_flash(:info, "#{allowed.email} can now use single sign-on.")}

      {:error, cs} ->
        {:noreply, put_flash(socket, :error, format_errors(cs))}
    end
  end

  @impl true
  def handle_event("disallow_email", %{"email" => email}, socket) do
    :ok = Accounts.disallow_email(email)

    {:noreply,
     socket
     |> assign(:allowed_emails, Accounts.list_allowed_emails())
     |> put_flash(:info, "Removed #{email} from the allowlist.")}
  end

  @impl true
  def handle_event("toggle_admin", %{"id" => id}, socket) do
    current = socket.assigns.current_user

    case Accounts.get_user(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "User not found.")}

      user when user.id == current.id ->
        {:noreply, put_flash(socket, :error, "You cannot remove your own admin role.")}

      user ->
        case Accounts.set_admin(user, not user.is_admin) do
          {:ok, updated} ->
            label = if updated.is_admin, do: "promoted to admin", else: "changed to standard user"

            {:noreply,
             socket
             |> assign(:users, Accounts.list_users())
             |> put_flash(:info, "#{updated.email} #{label}.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not update user role.")}
        end
    end
  end

  @impl true
  def handle_event("open_reset", %{"id" => id}, socket) do
    {:noreply, assign(socket, :reset_user_id, id)}
  end

  @impl true
  def handle_event("cancel_reset", _params, socket) do
    {:noreply, assign(socket, :reset_user_id, nil)}
  end

  @impl true
  def handle_event("reset_password", %{"user_id" => id, "password" => password}, socket) do
    case Accounts.get_user(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "User not found.")}

      user ->
        case Accounts.reset_user_password(user, password) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(:reset_user_id, nil)
             |> put_flash(:info, "Updated password for #{user.email}.")}

          {:error, cs} ->
            {:noreply, put_flash(socket, :error, format_errors(cs))}
        end
    end
  end

  @impl true
  def handle_event("delete_user", %{"id" => id}, socket) do
    current = socket.assigns.current_user

    case Accounts.get_user(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "User not found.")}

      user when user.id == current.id ->
        {:noreply, put_flash(socket, :error, "You cannot delete your own account.")}

      user ->
        case Accounts.delete_user(user) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(:users, Accounts.list_users())
             |> put_flash(:info, "Deleted #{user.email}.")}

          {:error, cs} ->
            {:noreply, put_flash(socket, :error, "Could not delete user: " <> format_errors(cs))}
        end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Users &amp; Access</h1>
        <p class="page-subtitle">
          Manually provision accounts and manage administrators.
          Public sign-ups are currently
          <strong><%= if @signups_enabled, do: "enabled", else: "disabled" %></strong>
          <span class="mono" style="font-size: 0.8em; color: var(--ink-muted);">(ALLOW_SIGNUPS)</span>.
        </p>
      </div>
      <div class="button-row">
        <a href={~p"/settings/ai"} class="btn btn-sm">AI Providers</a>
        <a href={~p"/"} class="btn btn-sm">← Library</a>
      </div>
    </div>

    <div class="panel" style="margin-bottom: 1.5rem;">
      <h2 class="side-title" style="margin-bottom: 0.85rem;">Add user</h2>
      <form phx-submit="create_user" style="display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 0.75rem; align-items: end;">
        <div class="field" style="margin: 0;">
          <label for="new_user_email">Email</label>
          <input id="new_user_email" name="email" type="email" value={@new_email} class="input" required placeholder="teammate@phin.tech" />
        </div>
        <div class="field" style="margin: 0;">
          <label for="new_user_name">Name (optional)</label>
          <input id="new_user_name" name="name" type="text" value={@new_name} class="input" placeholder="Jane Doe" />
        </div>
        <div class="field" style="margin: 0;">
          <label for="new_user_password">Temporary password</label>
          <input id="new_user_password" name="password" type="password" class="input" required minlength="8" placeholder="Min 8 characters" />
        </div>
        <div style="display: flex; align-items: center; gap: 0.75rem; height: 38px;">
          <label style="display: inline-flex; align-items: center; gap: 0.35rem; font-size: 0.85rem; margin: 0; white-space: nowrap;">
            <input type="checkbox" name="is_admin" value="true" />
            Admin
          </label>
          <button type="submit" class="btn btn-primary btn-sm">Create user</button>
        </div>
      </form>
    </div>

    <div class="panel" style="margin-bottom: 1.5rem;">
      <h2 class="side-title" style="margin-bottom: 0.4rem;">Single sign-on allowlist (<%= length(@allowed_emails) %>)</h2>
      <p style="margin: 0 0 0.85rem; font-size: 0.87rem; color: var(--ink-secondary);">
        <%= if @signups_enabled do %>
          Not in use while public sign-ups are enabled: anyone can sign in.
        <% else %>
          Only these addresses and admins can use single sign-on. A new address gets an account the first time it signs in.
          Removing one blocks its next single sign-on, but doesn't end open sessions or stop password sign-in.
        <% end %>
      </p>
      <form id="allow-email-form" phx-submit="allow_email" style="display: flex; gap: 0.5rem; align-items: center;">
        <input name="email" type="email" aria-label="Email to allow" class="input" required placeholder="teammate@example.com" style="max-width: 300px;" />
        <button type="submit" class="btn btn-primary btn-sm">Allow</button>
      </form>
      <div class="collab-list" style="margin-top: 0.75rem;">
        <div :for={email <- @allowed_emails} class="collab-row">
          <span class="collab-email"><%= email %></span>
          <button type="button" phx-click="disallow_email" phx-value-email={email} aria-label={"Remove #{email}"} class="btn btn-sm">
            Remove
          </button>
        </div>
      </div>
    </div>

    <div class="panel">
      <h2 class="side-title" style="margin-bottom: 0.75rem;">Accounts (<%= length(@users) %>)</h2>
      <div class="collab-list">
        <%= for %{user: u, doc_count: doc_count} <- @users do %>
          <div class="collab-row" style="flex-wrap: wrap; gap: 0.75rem; padding: 0.75rem 0; border-bottom: 1px solid var(--rule);">
            <div>
              <div class="collab-name" style="display: flex; align-items: center; gap: 0.45rem;">
                <span><%= u.name || u.email %></span>
                <span :if={u.is_admin} class="tag" style="font-weight: 600;">Admin</span>
                <span :if={u.id == @current_user.id} class="tag" style="opacity: 0.7;">You</span>
              </div>
              <div class="collab-email">
                <%= u.email %> · <%= sign_in_methods(u) %> · <%= doc_count %> doc(s) · joined <%= format_timestamp(u.inserted_at) %>
              </div>
            </div>
            <div class="collab-actions">
              <button type="button" phx-click="open_reset" phx-value-id={u.id} class="btn btn-sm">
                Reset password
              </button>
              <button
                :if={u.id != @current_user.id}
                type="button"
                phx-click="toggle_admin"
                phx-value-id={u.id}
                class="btn btn-sm"
              >
                <%= if u.is_admin, do: "Remove admin", else: "Make admin" %>
              </button>
              <button
                :if={u.id != @current_user.id}
                type="button"
                phx-click="delete_user"
                phx-value-id={u.id}
                data-confirm={"Permanently delete account #{u.email}?"}
                class="btn btn-sm"
                style="color: var(--err-ink); border-color: var(--err-border);"
              >
                Delete
              </button>
            </div>
          </div>

          <form
            :if={@reset_user_id == u.id}
            phx-submit="reset_password"
            style="display: flex; align-items: center; gap: 0.5rem; padding: 0.55rem 0 0.75rem; border-bottom: 1px solid var(--rule);"
          >
            <input type="hidden" name="user_id" value={u.id} />
            <input name="password" type="password" class="input" required minlength="8" placeholder={"New password for #{u.email}"} style="max-width: 300px;" />
            <button type="submit" class="btn btn-primary btn-sm">Save password</button>
            <button type="button" phx-click="cancel_reset" class="btn btn-sm">Cancel</button>
          </form>
        <% end %>
      </div>
    </div>
    """
  end

  defp sign_in_methods(user) do
    local = if user.password_hash, do: ["Password"], else: []
    Enum.join(local ++ Enum.map(user.identities, &OIDC.issuer_name(&1.provider)), ", ")
  end

  defp format_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {field, errs} -> "#{field} #{Enum.join(errs, ", ")}" end)
  end
end
