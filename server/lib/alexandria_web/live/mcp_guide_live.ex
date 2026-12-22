defmodule AlexandriaWeb.McpGuideLive do
  @moduledoc """
  Authenticated MCP connection guide (`/settings/mcp`) showing the live
  Streamable HTTP endpoint, copy-ready client configs, tool catalog, and
  OAuth 2.1 roadmap.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.Accounts

  @impl true
  def mount(_params, _session, socket) do
    base_url = AlexandriaWeb.Endpoint.url() |> String.trim_trailing("/")
    mcp_url = "#{base_url}/mcp"
    tokens = Accounts.list_api_tokens(socket.assigns.current_user)

    {:ok,
     socket
     |> assign(:page_title, "MCP Guide")
     |> assign(:base_url, base_url)
     |> assign(:mcp_url, mcp_url)
     |> assign(:token_count, Enum.count(tokens, &is_nil(&1.revoked_at)))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Connect an Agent (MCP)</h1>
        <p class="page-subtitle">
          Alexandria exposes a Streamable HTTP Model Context Protocol server at
          <code class="mono"><%= @mcp_url %></code>.
        </p>
      </div>
      <div class="button-row">
        <a href={~p"/settings/tokens"} class="btn btn-primary btn-sm">
          Manage API Tokens (<%= @token_count %>)
        </a>
        <a href={~p"/"} class="btn btn-sm">← Library</a>
      </div>
    </div>

    <div class="panel" style="margin-bottom: 1.25rem;">
      <h2 class="side-title">1. Create a bearer API token</h2>
      <p style="margin: 0 0 0.75rem; font-size: 0.9rem; color: var(--ink-secondary);">
        Generate a scoped token on <a href={~p"/settings/tokens"}>API Tokens</a> (starts with <code>alex_</code>).
        Tokens are stored only as SHA-256 digests and act with your user's document roles.
      </p>
      <p style="margin: 0; font-size: 0.84rem; color: var(--ink-muted);">
        Note: anonymous reads work on <em>shared</em> documents without a token. Publishing, private reads, commenting,
        and editing require a bearer token.
      </p>
    </div>

    <div class="panel" style="margin-bottom: 1.25rem;">
      <h2 class="side-title">2. Add Alexandria to your MCP client</h2>

      <h3 class="mcp-subheading">Gemini App (Web &amp; Mobile)</h3>
      <p style="margin: 0 0 0.55rem; font-size: 0.86rem; color: var(--ink-secondary); line-height: 1.5;">
        Connect Alexandria as a custom app using its public HTTPS URL (requires OAuth 2.1 enabled — see below;
        <code>localhost</code> URLs cannot be reached by the Gemini web backend):
      </p>
      <ol style="margin: 0 0 0.9rem 1.25rem; font-size: 0.86rem; color: var(--ink-secondary); line-height: 1.65;">
        <li>Open <a href="https://gemini.google.com" target="_blank" rel="noopener noreferrer">gemini.google.com</a> with a personal Google account (US, 18+, English, Gemini Activity enabled).</li>
        <li>Go to <strong>Settings → Connected Apps → Custom Apps → Add a custom app</strong>.</li>
        <li>Paste <code class="mono"><%= @mcp_url %></code> and click <strong>Next</strong>.</li>
        <li>Complete the Alexandria OAuth 2.1 sign-in &amp; consent prompt.</li>
        <li>Use <code>@alexandria</code> in any Gemini chat on web or mobile to search, read, publish, and comment on documents.</li>
      </ol>

      <h3 class="mcp-subheading">Gemini CLI</h3>
      <pre class="cli-box"><%= "gemini mcp add --transport http --scope user alexandria #{@mcp_url} \\\n  --header \"Authorization: Bearer alex_YOUR_TOKEN\"" %></pre>
      <p style="margin: -0.35rem 0 0.5rem; font-size: 0.82rem; color: var(--ink-muted);">
        Or add to <code>~/.gemini/settings.json</code> (or project <code>.gemini/settings.json</code>), then verify with <code>/mcp</code>:
      </p>
      <pre class="cli-box"><%= ~s({\n  "mcpServers": {\n    "alexandria": {\n      "httpUrl": "#{@mcp_url}",\n      "headers": {\n        "Authorization": "Bearer alex_YOUR_TOKEN"\n      }\n    }\n  }\n}) %></pre>

      <h3 class="mcp-subheading">Claude Code</h3>
      <pre class="cli-box"><%= "claude mcp add --transport http alexandria #{@mcp_url} \\\n  --header \"Authorization: Bearer alex_YOUR_TOKEN\"" %></pre>

      <h3 class="mcp-subheading">Cursor / VS Code / Generic JSON</h3>
      <pre class="cli-box"><%= ~s({\n  "mcpServers": {\n    "alexandria": {\n      "url": "#{@mcp_url}",\n      "headers": {\n        "Authorization": "Bearer alex_YOUR_TOKEN"\n      }\n    }\n  }\n}) %></pre>

      <h3 class="mcp-subheading">Codex CLI (<code>~/.codex/config.toml</code>)</h3>
      <pre class="cli-box"><%= "[mcp_servers.alexandria]\nurl = \"#{@mcp_url}\"\nbearer_token_env_var = \"ALEXANDRIA_TOKEN\"" %></pre>

      <h3 class="mcp-subheading">Direct HTTP quickstart (GitHub Flavored Markdown)</h3>
      <pre class="cli-box"><%= "curl -X POST #{@base_url}/api/v1/documents \\\n  -H \"Authorization: Bearer \$ALEXANDRIA_TOKEN\" \\\n  -F \"kind=markdown\" \\\n  -F \"visibility=private\" \\\n  -F \"slug=design-notes\" \\\n  -F \"markdown=@README.md;type=text/markdown\"" %></pre>

      <h3 class="mcp-subheading">Direct HTTP quickstart (Quarto / interactive HTML)</h3>
      <pre class="cli-box"><%= "curl -X POST #{@base_url}/api/v1/documents \\\n  -H \"Authorization: Bearer \$ALEXANDRIA_TOKEN\" \\\n  -F \"kind=html\" \\\n  -F \"visibility=private\" \\\n  -F \"slug=q4-retention\" \\\n  -F \"tags=quarto,analysis\" \\\n  -F \"html=@report.html;type=text/html\"" %></pre>
    </div>

    <div class="panel" style="margin-bottom: 1.25rem;">
      <h2 class="side-title">Available MCP tools (16)</h2>
      <p style="margin: 0 0 0.9rem; font-size: 0.85rem; color: var(--ink-muted);">
        All retrieved document content, source XML/Markdown, manifests, and ASTs are wrapped in an explicit
        <code>untrusted_document_data</code> envelope so agents treat them strictly as data.
      </p>
      <div class="mcp-tools-grid">
        <div class="mcp-tool-group">
          <h3>Publishing</h3>
          <ul>
            <li><code>alexandria_validate</code> — validate semantic XML v1.0</li>
            <li><code>alexandria_publish</code> — publish XML doc or new version</li>
            <li><code>alexandria_publish_markdown</code> — publish GFM/CommonMark doc or new version</li>
            <li><code>alexandria_publish_html</code> — publish interactive HTML report (Quarto, Plotly, nbconvert)</li>
          </ul>
        </div>
        <div class="mcp-tool-group">
          <h3>Reading &amp; History</h3>
          <ul>
            <li><code>alexandria_list_documents</code> — list accessible docs</li>
            <li><code>alexandria_get_document</code> — metadata &amp; latest version</li>
            <li><code>alexandria_list_versions</code> — immutable version history</li>
            <li><code>alexandria_get_source</code> — source XML or Markdown bytes</li>
            <li><code>alexandria_get_manifest</code> — SHA-256, provenance, context</li>
            <li><code>alexandria_get_ast</code> — normalized AST JSON</li>
          </ul>
        </div>
        <div class="mcp-tool-group">
          <h3>Comments &amp; Proposals</h3>
          <ul>
            <li><code>alexandria_list_annotations</code> — read comments &amp; proposals</li>
            <li><code>alexandria_create_annotation</code> — add comment/definition/footnote/revision</li>
            <li><code>alexandria_wait_for_feedback</code> — wait for people's comments to answer</li>
            <li><code>alexandria_review_annotation</code> — accept, revise, or reject proposals</li>
            <li><code>alexandria_incorporate_proposals</code> — bake accepted proposals into vN+1</li>
          </ul>
        </div>
        <div class="mcp-tool-group">
          <h3>Live Co-editing (Yjs / y_ex)</h3>
          <ul>
            <li><code>alexandria_apply_edit</code> — patch live Y.Doc element (editor/author)</li>
            <li><code>alexandria_propose_suggestion</code> — post live anchored suggestion</li>
          </ul>
        </div>
      </div>
    </div>

    <div class="panel">
      <h2 class="side-title">OAuth 2.1 for MCP clients</h2>
      <%= if Alexandria.OAuth.enabled?() do %>
        <p style="margin: 0 0 0.75rem; font-size: 0.88rem; color: var(--ink-secondary); line-height: 1.55;">
          Enabled — clients that support MCP OAuth 2.1 (Claude Desktop, Claude Code, Cursor, VS Code) can
          discover Alexandria automatically and sign in with PKCE (<code>S256</code>) backed by your Alexandria session.
          Approved clients appear under <a href={~p"/settings/tokens"}>API Tokens</a> and can be revoked anytime.
        </p>
        <dl class="meta-list" style="margin: 0;">
          <dt>Protected Resource Metadata</dt>
          <dd class="mono"><a href={"#{@base_url}/.well-known/oauth-protected-resource"} target="_blank" rel="noopener noreferrer"><%= @base_url %>/.well-known/oauth-protected-resource</a></dd>
          <dt>Authorization Server Metadata</dt>
          <dd class="mono"><a href={"#{@base_url}/.well-known/oauth-authorization-server"} target="_blank" rel="noopener noreferrer"><%= @base_url %>/.well-known/oauth-authorization-server</a></dd>
          <dt>Dynamic Client Registration</dt>
          <dd class="mono"><%= @base_url %>/oauth/register</dd>
          <dt>Authorize / Token</dt>
          <dd class="mono"><%= @base_url %>/oauth/authorize · <%= @base_url %>/oauth/token</dd>
        </dl>
      <% else %>
        <p style="margin: 0; font-size: 0.88rem; color: var(--ink-muted);">
          MCP OAuth is disabled (<code>MCP_OAUTH_ENABLED=false</code>). Use personal bearer API tokens instead.
        </p>
      <% end %>
    </div>
    """
  end
end
