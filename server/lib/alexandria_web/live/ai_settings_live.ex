defmodule AlexandriaWeb.AiSettingsLive do
  @moduledoc """
  AI provider configuration powered by `req_llm`:
  - **Admins** can configure the instance-wide default provider (Anthropic,
    OpenAI, Google Gemini, OpenRouter, Groq, xAI, Mistral, DeepSeek, Ollama,
    LM Studio, vLLM, or custom OpenAI-compatible URL) and toggle whether users
    can bring their own keys (BYOK).
  - **All users** can configure personal BYOK (when allowed) or copy local CLI
    commands for `alexandria agent-watch`.

  API keys are write-only in the browser and encrypted at rest via `Plug.Crypto`.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.AI

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    inst = AI.get_instance_settings()
    providers = AI.providers()

    {:ok,
     socket
     |> assign(:page_title, "AI & Local Agents")
     |> assign(:providers, providers)
     |> assign(:is_admin, user.is_admin == true)
     # Admin instance state
     |> assign(:inst, inst)
     |> assign(:inst_provider, inst.provider || "anthropic")
     |> assign(:inst_model, inst.model || "claude-sonnet-4-5")
     |> assign(:inst_base_url, inst.base_url || "")
     |> assign(:inst_allow_byok, inst.allow_user_byok)
     |> assign(:inst_test_result, nil)
     # Personal BYOK state
     |> assign(:user_provider, user.ai_provider || (if user.ai_base_url, do: "openai_compat", else: "anthropic"))
     |> assign(:user_model, user.ai_model || "claude-sonnet-4-5")
     |> assign(:user_base_url, user.ai_base_url || "")
     |> assign(:user_key_last4, user.ai_api_key_last4)
     |> assign(:env_configured?, match?({:ok, %{source: :env}}, AI.resolve_config(nil)))
     |> assign(:test_result, nil)}
  end

  # ---- Admin instance events ----

  @impl true
  def handle_event("pick_inst_provider", %{"provider" => prov}, socket) do
    info = AI.provider_info(prov)

    {:noreply,
     socket
     |> assign(:inst_provider, prov)
     |> assign(:inst_model, (info && info.default_model) || socket.assigns.inst_model)
     |> assign(:inst_base_url, (info && info.default_url) || "")
     |> assign(:inst_test_result, nil)}
  end

  @impl true
  def handle_event("save_instance", params, socket) do
    user = socket.assigns.current_user

    case AI.save_instance_settings(user, %{
           "provider" => params["provider"],
           "model" => params["model"],
           "base_url" => params["base_url"],
           "api_key" => params["api_key"],
           "allow_user_byok" => params["allow_user_byok"] == "true"
         }) do
      {:ok, inst} ->
        {:noreply,
         socket
         |> assign(:inst, inst)
         |> assign(:inst_provider, inst.provider || "anthropic")
         |> assign(:inst_model, inst.model || "")
         |> assign(:inst_base_url, inst.base_url || "")
         |> assign(:inst_allow_byok, inst.allow_user_byok)
         |> assign(:inst_test_result, nil)
         |> put_flash(:info, "Instance AI provider saved (key encrypted at rest).")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not save instance AI settings: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("clear_inst_key", _params, socket) do
    user = socket.assigns.current_user

    case AI.save_instance_settings(user, %{
           "provider" => socket.assigns.inst_provider,
           "model" => socket.assigns.inst_model,
           "base_url" => socket.assigns.inst_base_url,
           "allow_user_byok" => socket.assigns.inst_allow_byok,
           "clear_key" => true
         }) do
      {:ok, inst} ->
        {:noreply, socket |> assign(:inst, inst) |> put_flash(:info, "Instance API key removed.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not remove instance key.")}
    end
  end

  @impl true
  def handle_event("clear_instance", _params, socket) do
    user = socket.assigns.current_user
    {:ok, inst} = AI.clear_instance_settings(user)

    {:noreply,
     socket
     |> assign(:inst, inst)
     |> assign(:inst_provider, "anthropic")
     |> assign(:inst_model, "claude-sonnet-4-5")
     |> assign(:inst_base_url, "")
     |> assign(:inst_allow_byok, true)
     |> assign(:inst_test_result, nil)
     |> put_flash(:info, "Instance AI settings cleared.")}
  end

  @impl true
  def handle_event("test_instance", _params, socket) do
    result =
      case AI.test_instance_connection() do
        {:ok, %{body: body, provider: prov, model: model}} ->
          {:ok, "Connected (#{prov} · #{model}): \"#{String.slice(body, 0, 80)}\""}

        {:error, :not_configured} ->
          {:error, "Save an instance provider and model first."}

        {:error, reason} ->
          {:error, "Connection failed: #{inspect(reason)}"}
      end

    {:noreply, assign(socket, :inst_test_result, result)}
  end

  # ---- User BYOK events ----

  @impl true
  def handle_event("pick_user_provider", %{"ai_provider" => prov}, socket) do
    info = AI.provider_info(prov)

    {:noreply,
     socket
     |> assign(:user_provider, prov)
     |> assign(:user_model, (info && info.default_model) || socket.assigns.user_model)
     |> assign(:user_base_url, (info && info.default_url) || "")
     |> assign(:test_result, nil)}
  end

  @impl true
  def handle_event("save_user", params, socket) do
    user = socket.assigns.current_user

    case AI.save_user_settings(user, params) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:current_user, updated)
         |> assign(:user_provider, updated.ai_provider || "openai_compat")
         |> assign(:user_model, updated.ai_model || "")
         |> assign(:user_base_url, updated.ai_base_url || "")
         |> assign(:user_key_last4, updated.ai_api_key_last4)
         |> assign(:test_result, nil)
         |> put_flash(:info, "Personal AI settings saved (encrypted at rest).")}

      {:error, cs} ->
        msg =
          Ecto.Changeset.traverse_errors(cs, fn {m, _} -> m end)
          |> Enum.map_join("; ", fn {k, v} -> "#{k} #{Enum.join(v, ", ")}" end)

        {:noreply, put_flash(socket, :error, "Invalid settings: #{msg}")}
    end
  end

  @impl true
  def handle_event("clear_user_key", _params, socket) do
    user = socket.assigns.current_user

    case AI.save_user_settings(user, %{
           "ai_provider" => socket.assigns.user_provider,
           "ai_base_url" => socket.assigns.user_base_url,
           "ai_model" => socket.assigns.user_model,
           "clear_key" => true
         }) do
      {:ok, updated} ->
        {:noreply, socket |> assign(:current_user, updated) |> assign(:user_key_last4, nil) |> put_flash(:info, "Personal API key removed.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not remove API key.")}
    end
  end

  @impl true
  def handle_event("clear_user", _params, socket) do
    {:ok, updated} = AI.clear_user_settings(socket.assigns.current_user)

    {:noreply,
     socket
     |> assign(:current_user, updated)
     |> assign(:user_provider, "anthropic")
     |> assign(:user_model, "claude-sonnet-4-5")
     |> assign(:user_base_url, "")
     |> assign(:user_key_last4, nil)
     |> assign(:test_result, nil)
     |> put_flash(:info, "Personal AI settings cleared.")}
  end

  @impl true
  def handle_event("test_user", _params, socket) do
    result =
      case AI.test_connection(socket.assigns.current_user) do
        {:ok, %{body: body, provider: prov, model: model, source: source}} ->
          {:ok, "Connected (#{source} · #{prov} · #{model}): \"#{String.slice(body, 0, 80)}\""}

        {:error, :not_configured} ->
          {:error, "Save a provider and model first."}

        {:error, reason} ->
          {:error, "Connection failed: #{inspect(reason)}"}
      end

    {:noreply, assign(socket, :test_result, result)}
  end

  @impl true
  def render(assigns) do
    inst_info = AI.provider_info(assigns.inst_provider)
    user_info = AI.provider_info(assigns.user_provider)
    assigns = assigns |> assign(:inst_info, inst_info) |> assign(:user_info, user_info)

    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">AI &amp; Local Agents</h1>
        <p class="page-subtitle">
          Powered by <code>req_llm</code> — native support for Anthropic, OpenAI, Google Gemini, OpenRouter, Fireworks AI, Groq, xAI, Mistral, DeepSeek, Ollama, LM Studio, vLLM, and custom OpenAI-compatible servers.
        </p>
      </div>
      <div class="button-row">
        <a :if={@is_admin} href={~p"/admin/users"} class="btn btn-sm">Admin · Users</a>
        <a href={~p"/settings/mcp"} class="btn btn-sm">MCP Guide</a>
        <a href={~p"/settings/tokens"} class="btn btn-sm">API Tokens</a>
      </div>
    </div>

    <div class="manage-grid">
      <div :if={@is_admin} class="side-card" style="grid-column: 1 / -1;">
        <h2 class="side-title">Instance Default Provider (Admin)</h2>
        <p style="margin:0 0 0.75rem;font-size:0.84rem;color:var(--ink-muted);">
          Stored in Postgres with API keys encrypted via <code>Plug.Crypto</code>. Used for all users who don't set a personal key (or for everyone if BYOK is disabled).
        </p>
        <form phx-change="pick_inst_provider" style="margin-bottom:0.65rem;">
          <label style="font-size:0.8rem;color:var(--ink-muted);">Provider</label>
          <select name="provider" class="select" style="width:100%;max-width:340px;display:block;margin-top:0.25rem;">
            <option :for={p <- @providers} value={p.id} selected={@inst_provider == p.id}><%= p.label %></option>
          </select>
        </form>
        <form phx-submit="save_instance" class="collab-form" style="max-width:560px;">
          <input type="hidden" name="provider" value={@inst_provider} />
          <label style="font-size:0.8rem;color:var(--ink-muted);">Model</label>
          <input type="text" name="model" value={@inst_model} placeholder={(@inst_info && @inst_info.default_model) || "model-id"} class="input" required />

          <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">
            Base URL <%= if @inst_info && @inst_info.needs_url, do: "(required)", else: "(optional override)" %>
          </label>
          <input type="text" name="base_url" value={@inst_base_url} placeholder={(@inst_info && @inst_info.default_url) || "https://... or http://localhost:11434/v1"} class="input" />

          <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">
            API Key
            <span :if={@inst.api_key_last4} class="mono" style="margin-left:0.35rem;color:#047857;">Saved (••••<%= @inst.api_key_last4 %>)</span>
            <span :if={!@inst.api_key_last4} style="margin-left:0.35rem;color:var(--ink-muted);"><%= if @inst_info && not @inst_info.needs_key, do: "Optional for local provider", else: "Not set" %></span>
          </label>
          <input type="password" name="api_key" autocomplete="new-password" placeholder={if @inst.api_key_last4, do: "Leave blank to keep existing key", else: "sk-..."} class="input" />

          <label style="display:flex;align-items:center;gap:0.45rem;font-size:0.84rem;margin-top:0.45rem;">
            <input type="checkbox" name="allow_user_byok" value="true" checked={@inst_allow_byok} />
            Allow users to bring their own API key (BYOK)
          </label>

          <div class="button-row" style="margin-top:0.65rem;flex-wrap:wrap;">
            <button type="submit" class="btn btn-primary btn-sm">Save instance settings</button>
            <button type="button" phx-click="test_instance" class="btn btn-sm">Test instance</button>
            <button :if={@inst.api_key_last4} type="button" phx-click="clear_inst_key" class="btn btn-sm">Remove key</button>
            <button :if={@inst.provider} type="button" phx-click="clear_instance" class="btn btn-sm">Clear all</button>
          </div>
        </form>
        <%= case @inst_test_result do %>
          <% {:ok, msg} -> %>
            <div class="cli-box" style="margin-top:0.75rem;border-color:#10b981;color:#047857;"><%= msg %></div>
          <% {:error, msg} -> %>
            <div class="cli-box" style="margin-top:0.75rem;border-color:#ef4444;color:#b91c1c;"><%= msg %></div>
          <% nil -> %>
        <% end %>
      </div>

      <div class="side-card">
        <h2 class="side-title">Personal BYOK Settings</h2>
        <%= if @inst_allow_byok do %>
          <p style="margin:0 0 0.75rem;font-size:0.84rem;color:var(--ink-muted);">
            Optional override for your own account. Outputs are always posted as <strong>reviewable proposals</strong>.
          </p>
          <form phx-change="pick_user_provider" style="margin-bottom:0.65rem;">
            <label style="font-size:0.8rem;color:var(--ink-muted);">Provider</label>
            <select name="ai_provider" class="select" style="width:100%;display:block;margin-top:0.25rem;">
              <option :for={p <- @providers} value={p.id} selected={@user_provider == p.id}><%= p.label %></option>
            </select>
          </form>
          <form phx-submit="save_user" class="collab-form">
            <input type="hidden" name="ai_provider" value={@user_provider} />
            <label style="font-size:0.8rem;color:var(--ink-muted);">Model</label>
            <input type="text" name="ai_model" value={@user_model} placeholder={(@user_info && @user_info.default_model) || "model-id"} class="input" required />

            <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">
              Base URL <%= if @user_info && @user_info.needs_url, do: "(required)", else: "(optional override)" %>
            </label>
            <input type="text" name="ai_base_url" value={@user_base_url} placeholder={(@user_info && @user_info.default_url) || "https://... or http://localhost:11434/v1"} class="input" />

            <label style="font-size:0.8rem;color:var(--ink-muted);margin-top:0.35rem;">
              API Key
              <span :if={@user_key_last4} class="mono" style="margin-left:0.35rem;color:#047857;">Saved (••••<%= @user_key_last4 %>)</span>
              <span :if={!@user_key_last4} style="margin-left:0.35rem;color:var(--ink-muted);"><%= if @user_info && not @user_info.needs_key, do: "Optional for local provider", else: "Not set" %></span>
            </label>
            <input type="password" name="ai_api_key" autocomplete="new-password" placeholder={if @user_key_last4, do: "Leave blank to keep existing key", else: "sk-..."} class="input" />

            <div class="button-row" style="margin-top:0.65rem;flex-wrap:wrap;">
              <button type="submit" class="btn btn-primary btn-sm">Save settings</button>
              <button type="button" phx-click="test_user" class="btn btn-sm">Test connection</button>
              <button :if={@user_key_last4} type="button" phx-click="clear_user_key" class="btn btn-sm">Remove key</button>
              <button :if={@user_model != ""} type="button" phx-click="clear_user" class="btn btn-sm">Clear all</button>
            </div>
          </form>
          <%= case @test_result do %>
            <% {:ok, msg} -> %>
              <div class="cli-box" style="margin-top:0.75rem;border-color:#10b981;color:#047857;"><%= msg %></div>
            <% {:error, msg} -> %>
              <div class="cli-box" style="margin-top:0.75rem;border-color:#ef4444;color:#b91c1c;"><%= msg %></div>
            <% nil -> %>
          <% end %>
        <% else %>
          <p style="margin:0;font-size:0.85rem;color:var(--ink-muted);">
            Your administrator has disabled personal BYOK keys. Requests use the instance provider configured above.
          </p>
        <% end %>
        <p :if={@env_configured?} style="margin-top:0.75rem;font-size:0.78rem;color:var(--ink-muted);">
          Env fallback detected (<code>AI_MODEL</code> / <code>AI_PROVIDER</code>). Saved UI settings take precedence.
        </p>
      </div>

      <div class="side-card">
        <h2 class="side-title">Local Agent Worker (Zero Server Keys)</h2>
        <p style="margin:0 0 0.75rem;font-size:0.84rem;color:var(--ink-muted);">
          Use your existing local CLI subscriptions with zero API keys on the server.
        </p>
        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">Claude Code</div>
        <pre class="cli-box" style="margin-bottom:0.75rem;">alexandria agent-watch all --cmd "claude -p"</pre>
        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">OpenAI Codex CLI</div>
        <pre class="cli-box" style="margin-bottom:0.75rem;">alexandria agent-watch all --cmd "codex exec -"</pre>
        <div style="font-size:0.78rem;color:var(--ink-muted);margin-bottom:0.25rem;">Local Ollama</div>
        <pre class="cli-box" style="margin:0;">alexandria agent-watch &lt;doc-slug&gt; --cmd "ollama run qwen2.5:7b"</pre>
      </div>
    </div>
    """
  end
end
