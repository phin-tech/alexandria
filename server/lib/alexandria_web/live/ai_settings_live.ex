defmodule AlexandriaWeb.AiSettingsLive do
  @moduledoc """
  Per-user Bring-Your-Own-Key (BYOK) OpenAI-compatible AI settings (`/settings/ai`)
  plus copy-ready snippets for connecting local agent CLIs (`alexandria agent-watch`).

  API keys are write-only in the browser and encrypted at rest using `Plug.Crypto`.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.AI

  @presets [
    %{label: "OpenAI", url: "https://api.openai.com/v1", model: "gpt-4o-mini"},
    %{label: "OpenRouter", url: "https://openrouter.ai/api/v1", model: "anthropic/claude-sonnet-4"},
    %{label: "Gemini (OpenAI-compat)", url: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash"},
    %{label: "Ollama (local)", url: "http://localhost:11434/v1", model: "qwen2.5:7b"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    {:ok,
     socket
     |> assign(:page_title, "AI & Local Agents")
     |> assign(:presets, @presets)
     |> assign(:ai_base_url, user.ai_base_url || "")
     |> assign(:ai_model, user.ai_model || "")
     |> assign(:ai_api_key_last4, user.ai_api_key_last4)
     |> assign(:env_configured?, match?({:ok, %{source: :env}}, AI.resolve_config(nil)))
     |> assign(:test_result, nil)}
  end

  @impl true
  def handle_event("apply_preset", %{"url" => url, "model" => model}, socket) do
    {:noreply,
     socket
     |> assign(:ai_base_url, url)
     |> assign(:ai_model, model)
     |> assign(:test_result, nil)}
  end

  @impl true
  def handle_event("save", params, socket) do
    user = socket.assigns.current_user

    case AI.save_user_settings(user, params) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:current_user, updated)
         |> assign(:ai_base_url, updated.ai_base_url || "")
         |> assign(:ai_model, updated.ai_model || "")
         |> assign(:ai_api_key_last4, updated.ai_api_key_last4)
         |> assign(:test_result, nil)
         |> put_flash(:info, "AI settings saved. Keys are encrypted at rest and never returned to the browser.")}

      {:error, cs} ->
        msg =
          Ecto.Changeset.traverse_errors(cs, fn {m, _} -> m end)
          |> Enum.map_join("; ", fn {k, v} -> "#{k} #{Enum.join(v, ", ")}" end)

        {:noreply, put_flash(socket, :error, "Invalid settings: #{msg}")}
    end
  end

  @impl true
  def handle_event("clear_key", _params, socket) do
    user = socket.assigns.current_user

    case AI.save_user_settings(user, %{
           "ai_base_url" => socket.assigns.ai_base_url,
           "ai_model" => socket.assigns.ai_model,
           "clear_key" => true
         }) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:current_user, updated)
         |> assign(:ai_api_key_last4, nil)
         |> put_flash(:info, "Stored API key removed.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not remove API key.")}
    end
  end

  @impl true
  def handle_event("clear_all", _params, socket) do
    user = socket.assigns.current_user

    case AI.clear_user_settings(user) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:current_user, updated)
         |> assign(:ai_base_url, "")
         |> assign(:ai_model, "")
         |> assign(:ai_api_key_last4, nil)
         |> assign(:test_result, nil)
         |> put_flash(:info, "AI settings cleared. @agent will queue for MCP or local agent-watch.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not clear settings.")}
    end
  end

  @impl true
  def handle_event("test_connection", _params, socket) do
    user = socket.assigns.current_user

    result =
      case AI.test_connection(user) do
        {:ok, %{body: body, model: model, source: source}} ->
          {:ok, "Connected (#{source} · #{model}): \"#{String.slice(body, 0, 80)}\""}

        {:error, :not_configured} ->
          {:error, "Save a base URL and model first."}

        {:error, reason} ->
          {:error, "Connection failed: #{inspect(reason)}"}
      end

    {:noreply, assign(socket, :test_result, result)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">AI &amp; Local Agents</h1>
        <p class="page-subtitle">
          Bring your own OpenAI-compatible key for instant <code>@agent</code>, <strong>Simplify</strong>, and <strong>Polish</strong>
          proposals — or connect your own local CLI agent with zero keys stored on the server.
        </p>
      </div>
      <div class="button-row">
        <a href={~p"/settings/mcp"} class="btn btn-sm">MCP Guide</a>
        <a href={~p"/settings/tokens"} class="btn btn-sm">API Tokens</a>
      </div>
    </div>

    <div class="manage-grid">
      <div class="side-card">
        <h2 class="side-title">Bring Your Own Key (OpenAI-compatible)</h2>
        <p style="margin:0 0 0.75rem;font-size:0.84rem;color:var(--ink-muted);">
          Keys are encrypted at rest with <code>Plug.Crypto</code> and only used server-side.
          Model outputs are always posted as <strong>reviewable proposal annotations</strong> — never auto-applied.
        </p>

        <div class="button-row" style="margin-bottom:0.85rem;flex-wrap:wrap;">
          <button
            :for={p <- @presets}
            type="button"
            phx-click="apply_preset"
            phx-value-url={p.url}
            phx-value-model={p.model}
            class="btn btn-sm"
          >
            <%= p.label %>
          </button>
        </div>

        <form phx-submit="save" class="collab-form">
          <label style="font-size:0.8rem;color:var(--ink-muted);">Base URL (<code>https://</code> or <code>http://localhost</code>)</label>
          <input
            type="text"
            name="ai_base_url"
            value={@ai_base_url}
            placeholder="https://api.openai.com/v1"
            class="input"
          />

          <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">Model</label>
          <input
            type="text"
            name="ai_model"
            value={@ai_model}
            placeholder="gpt-4o-mini"
            class="input"
          />

          <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">
            API Key
            <span :if={@ai_api_key_last4} class="mono" style="margin-left:0.35rem;color:#047857;">
              Saved (••••<%= @ai_api_key_last4 %>)
            </span>
            <span :if={!@ai_api_key_last4} style="margin-left:0.35rem;color:var(--ink-muted);">
              Not set (optional for local Ollama)
            </span>
          </label>
          <input
            type="password"
            name="ai_api_key"
            autocomplete="new-password"
            placeholder={if @ai_api_key_last4, do: "Leave blank to keep existing key", else: "sk-..."}
            class="input"
          />

          <div class="button-row" style="margin-top:0.65rem;flex-wrap:wrap;">
            <button type="submit" class="btn btn-primary btn-sm">Save settings</button>
            <button type="button" phx-click="test_connection" class="btn btn-sm">Test connection</button>
            <button :if={@ai_api_key_last4} type="button" phx-click="clear_key" class="btn btn-sm">Remove key</button>
            <button :if={@ai_base_url != "" or @ai_model != ""} type="button" phx-click="clear_all" class="btn btn-sm">Clear all</button>
          </div>
        </form>

        <%= case @test_result do %>
          <% {:ok, msg} -> %>
            <div class="cli-box" style="margin-top:0.75rem;border-color:#10b981;color:#047857;"><%= msg %></div>
          <% {:error, msg} -> %>
            <div class="cli-box" style="margin-top:0.75rem;border-color:#ef4444;color:#b91c1c;"><%= msg %></div>
          <% nil -> %>
        <% end %>

        <p :if={@env_configured? and (@ai_base_url == "" or @ai_model == "")} style="margin-top:0.75rem;font-size:0.8rem;color:var(--ink-muted);">
          Instance fallback is active (<code>AI_BASE_URL</code> / <code>AI_MODEL</code> env vars). Your personal settings override it when saved.
        </p>
      </div>

      <div class="side-card">
        <h2 class="side-title">Local Agent Worker (Zero Server Keys)</h2>
        <p style="margin:0 0 0.75rem;font-size:0.84rem;color:var(--ink-muted);">
          Keep subscriptions local and never upload API keys. Run <code>alexandria agent-watch</code> on your machine to
          answer open <code>@agent</code> comments using any local CLI agent (stdin prompt → proposal reply).
        </p>

        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">Claude Code</div>
        <pre class="cli-box" style="margin-bottom:0.75rem;">alexandria agent-watch all --cmd "claude -p"</pre>

        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">OpenAI Codex CLI</div>
        <pre class="cli-box" style="margin-bottom:0.75rem;">alexandria agent-watch all --cmd "codex exec -"</pre>

        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">Local Ollama</div>
        <pre class="cli-box" style="margin-bottom:0.75rem;">alexandria agent-watch &lt;doc-slug&gt; --cmd "ollama run qwen2.5:7b"</pre>

        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">One-shot check (CI / cron)</div>
        <pre class="cli-box" style="margin:0;">alexandria agent-watch &lt;doc-slug&gt; --cmd "claude -p" --once</pre>
      </div>
    </div>
    """
  end
end
