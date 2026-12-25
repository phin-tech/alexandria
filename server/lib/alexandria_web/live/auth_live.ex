defmodule AlexandriaWeb.AuthLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.Accounts
  alias Alexandria.Accounts.OIDC

  @impl true
  def mount(_params, _session, socket) do
    signups_enabled = Accounts.signups_enabled?()

    cond do
      socket.assigns[:current_user] ->
        {:ok, redirect(socket, to: ~p"/")}

      socket.assigns.live_action == :register and not signups_enabled ->
        {:ok,
         socket
         |> put_flash(:error, "Public sign-ups are disabled. Ask an administrator for an account.")
         |> redirect(to: ~p"/login")}

      true ->
        title = if socket.assigns.live_action == :register, do: "Create account", else: "Sign in"

        {:ok,
         socket
         |> assign(:page_title, title)
         |> assign(:signups_enabled, signups_enabled)
         |> assign(:oidc_providers, OIDC.public_config().providers)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="auth-wrap">
      <div class="panel">
        <%= if @live_action == :register do %>
          <h1 class="page-title" style="font-size: 1.6rem; margin-bottom: 0.3rem;">Create account</h1>
          <p class="page-subtitle" style="margin-bottom: 1.4rem;">
            Publish private or shared semantic documents and manage API tokens.
          </p>
          <form action={~p"/register"} method="post">
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <div class="field">
              <label for="user_name">Name (optional)</label>
              <input id="user_name" name="user[name]" type="text" class="input" placeholder="Platform Engineer" />
            </div>
            <div class="field">
              <label for="user_email">Email</label>
              <input id="user_email" name="user[email]" type="email" class="input" required placeholder="you@example.com" />
            </div>
            <div class="field">
              <label for="user_password">Password</label>
              <input id="user_password" name="user[password]" type="password" class="input" required minlength="8" placeholder="At least 8 characters" />
            </div>
            <button type="submit" class="btn btn-primary" style="width: 100%; margin-top: 0.4rem;">
              Create account
            </button>
          </form>
          <p style="margin: 1.15rem 0 0; font-size: 0.87rem; color: var(--ink-secondary); text-align: center;">
            Already have an account? <a href={~p"/login"}>Sign in</a>
          </p>
        <% else %>
          <h1 class="page-title" style="font-size: 1.6rem; margin-bottom: 0.3rem;">Sign in</h1>
          <p class="page-subtitle" style="margin-bottom: 1.4rem;">
            Access your private documents and publishing tokens.
          </p>
          <form action={~p"/session"} method="post">
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <div class="field">
              <label for="session_email">Email</label>
              <input id="session_email" name="session[email]" type="email" class="input" required placeholder="you@example.com" />
            </div>
            <div class="field">
              <label for="session_password">Password</label>
              <input id="session_password" name="session[password]" type="password" class="input" required />
            </div>
            <button type="submit" class="btn btn-primary" style="width: 100%; margin-top: 0.4rem;">
              Sign in
            </button>
          </form>
          <%= if @oidc_providers != [] do %>
            <div style="margin: 1rem 0 0.75rem; text-align: center; font-size: 0.8rem; color: var(--ink-muted);">
              or
            </div>
            <div style="display: grid; gap: 0.5rem;">
              <a :for={provider <- @oidc_providers} href={provider.login_url} class="btn" style="width: 100%;">
                Sign in with <%= provider.name %>
              </a>
            </div>
          <% end %>
          <p :if={@signups_enabled} style="margin: 1.15rem 0 0; font-size: 0.87rem; color: var(--ink-secondary); text-align: center;">
            Need an account? <a href={~p"/register"}>Create one</a>
          </p>
        <% end %>
      </div>
    </div>
    """
  end
end
