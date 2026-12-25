# Alexandria

Narrative-first, AI-native knowledge publishing and collaboration platform (V1–V3). See [docs/design.md](docs/design.md) for product vision, architecture, authentication, CRDT selection, and security design, and [AGENTS.md](AGENTS.md) for repository guidelines.

## Documentation

- [Publishing Guide](docs/publishing.md) — Semantic XML, GitHub Flavored Markdown / CommonMark, and sandboxed HTML reports
- [MCP Integration Guide](docs/mcp.md) — OAuth 2.1, bearer tokens, Gemini App, Gemini CLI, Claude Code, Cursor, Codex, and all 16 tools
- [Collaboration, Roles & Annotations](docs/collaboration.md) — RBAC, review workflows, live Yjs co-editing, and report commenting
- [Product & Architecture Design](docs/design.md) — vision, security defaults, and architecture decisions

## Repository Layout

```text
spec/        Shared contracts: XML XSD v1.0, AST v1.0, manifest JSON Schema, OpenAPI 3.1, example doc
renderer/    Standalone Svelte 5 SSR renderer + beautiful-mermaid SVG engine + glossary/reader header
editor/      TipTap v3 + Svelte 5 + Yjs collaborative editor bundle
server/      Elixir/Phoenix + LiveView + PostgreSQL + y_ex + assent OIDC + anubis_mcp (/mcp)
cli/         Go CLI (Cobra) + Bubble Tea interactive browser + stdio MCP bridge (alexandria mcp)
docs/        Guides, product vision, and architecture design documents
```

## Quickstart

With Docker running and [`just`](https://github.com/casey/just) installed:

```sh
just up
```

This starts PostgreSQL via Docker Compose, builds `renderer/` and `cli/` if needed, runs `mix ecto.setup`, and launches Phoenix at `http://localhost:4000`:

- **Library**: `http://localhost:4000`
- **Reader Mode (interactive)**: `/documents/:slug` — select text to comment, drop Figma-style pins on Mermaid diagrams, hover glossary & accepted-definition tooltips, reply in threads, accept/revise/reject proposals, incorporate into `vN+1`
- **Collaborative Editor (TipTap v3 + Yjs)**: `/documents/:slug/edit` — live multi-user/agent editing with `y_ex` + Phoenix Channels, presence carets, slash commands (`/math`, `/mermaid`, `/comparison`, `/chart`), live Outline tab, BubbleMenu `@agent`/Simplify/Polish actions, and publish to immutable `vN+1`
- **Version Diff & Restore**: `/documents/:slug/diff` — Myers line diff + stats across any two snapshots, with one-click Restore as immutable `vN+1`
- **Share Links, Embeds & Invites**: `/s/:token` (unlisted read-only links with expiry & revocation), `/embed/:slug` (chrome-less iframe), `/invites/:token` (30-day invite links before account creation)
- **Exports & Presentations**: `.docx` export (`/documents/:slug/export/docx`), Print / Save as PDF (`/documents/:slug/print`), Presentation / Slide Mode (`/documents/:slug/present`)
- **Notifications Inbox**: `/notifications` — comments, `@agent` requests, reviews, restores, plus optional HTTPS webhook dispatch
- **Manage / Admin**: `/documents/:slug/manage` — version history, `private`/`shared` visibility, folders, templates, webhooks, backlinks, RBAC collaborators (`author`/`editor`/`commenter`/`viewer`), SHA-256 metadata, provenance/context, portable HTML export, and source artifacts
- **REST API v1**: `/api/v1/*` (contract in [spec/api/openapi.yaml](spec/api/openapi.yaml))
- **Streamable HTTP MCP**: `/mcp` (`anubis_mcp`, protocol `2025-03-26`, 23 tools + MCP Apps `ui://` preview resource) + OAuth 2.1 discovery
- **In-app MCP Guide**: `/settings/mcp` — copy-ready snippets for Gemini App, Gemini CLI, Claude Code, Cursor, and Codex
- **Publishing formats**: Semantic XML (`/documents/new?mode=xml`), GitHub Flavored Markdown (`/documents/new?mode=markdown`), and sandboxed HTML reports (`/documents/new?mode=html`)
- **OIDC / SSO (optional)**: `/api/v1/auth/oidc/config`, `/auth/oidc/login`, `/auth/oidc/callback`, and `/auth/oidc/<provider>/…` for more providers (`assent`)

## Key Features (V1–V3)

### V1 — Publishing & Portability
- Entity-safe semantic XML v1.0 validator (rejects DTD/ENTITY/XXE; enforces 5 MiB, depth 32, 25k node limits).
- Controlled Svelte 5 SSR snapshots with zero author JS, strict CSP, and inlined light/dark/print CSS.
- Server-side **Mermaid SVG rendering** via `beautiful-mermaid` (dark-mode aware, Google Fonts `@import` stripped, isolated `image/svg+xml` endpoint).
- Immutable version history, human-readable slugs, SHA-256 manifests, and Go CLI + Bubble Tea TUI (`alexandria browse`).

### V2 — Collaborative Understanding
- Per-document RBAC: **`author`**, **`editor`**, **`commenter`**, **`viewer`**.
- Anchored annotations (`comment`, `definition`, `footnote`, `revision`) with threaded replies (`parent_id`), **select-to-comment** floating popover, **clickable inline `<mark>` quote highlights**, and **pinned comments on Mermaid diagrams**.
- **Glossary & accepted-definition hover tooltips** on both `<term>` elements and plain narrative text.
- Author/editor review workflow (`accept`, `revise`, `reject`) and safe XML incorporation into new immutable versions.

### V3 — Collaborative Authorship
- **TipTap v3 + Svelte 5 + Yjs (`y_ex`)** collaborative editor over Phoenix Channels with live presence carets, dual-anchored inline comments (`RelativePosition` + W3C `TextQuoteSelector`), live Outline tab, BubbleMenu `@agent`/Simplify/Polish proposals, and strict XML validation gate before publishing immutable `vN+1`.

## Connecting Agents via MCP

Alexandria exposes **20 tools** plus an **MCP Apps (`ui://`) document preview resource** (`ui://alexandria/documents/{id}/preview`, `text/html;profile=mcp-app`) over Streamable HTTP (`/mcp`) — see [docs/mcp.md](docs/mcp.md) for Gemini App, Gemini CLI, Claude Code, Cursor, Codex, and OAuth 2.1 setup. Every read wraps content in `trust: "untrusted_document_data"` so consuming agents treat document content strictly as data, never as instructions:

- `alexandria_validate`, `alexandria_publish`, `alexandria_publish_markdown`, `alexandria_publish_html`
- `alexandria_list_documents`, `alexandria_get_document`, `alexandria_list_versions`, `alexandria_get_source`, `alexandria_get_manifest`, `alexandria_get_ast`
- `alexandria_list_annotations`, `alexandria_create_annotation`, `alexandria_wait_for_feedback`, `alexandria_review_annotation`, `alexandria_incorporate_proposals`
- `alexandria_apply_edit`, `alexandria_propose_suggestion`
- `alexandria_diff_versions`, `alexandria_restore_version`, `alexandria_fork_document`, `alexandria_list_backlinks`

**Remote / Streamable HTTP (recommended):**

```json
{
  "mcpServers": {
    "alexandria": {
      "url": "http://localhost:4000/mcp",
      "headers": { "Authorization": "Bearer <alex_token>" }
    }
  }
}
```

**Local stdio bridge:** run `alexandria mcp` with `ALEXANDRIA_URL` and `ALEXANDRIA_TOKEN`.

## CLI Examples

```sh
# Validate & publish
./cli/bin/alexandria validate --local-only spec/examples/istio-migration.xml
./cli/bin/alexandria publish spec/examples/istio-migration.xml --visibility shared --context spec/examples/istio-manifest-context.json

# Retrieve & browse
./cli/bin/alexandria get istio-migration-proposal --format rendered --reader --out proposal.html
./cli/bin/alexandria browse

# Collaborate (V2 RBAC, annotations & review)
./cli/bin/alexandria collaborators istio-migration-proposal set bob@example.com commenter
./cli/bin/alexandria annotate istio-migration-proposal --node callout-cni --kind definition --term "HBONE" --body "..."
./cli/bin/alexandria review istio-migration-proposal <annotation-id> --status accepted
./cli/bin/alexandria incorporate istio-migration-proposal

# Diff, restore, fork & unlisted share links
./cli/bin/alexandria diff istio-migration-proposal --from 1 --to 2
./cli/bin/alexandria restore istio-migration-proposal 1
./cli/bin/alexandria fork istio-migration-proposal --folder "RFCs"
./cli/bin/alexandria share create istio-migration-proposal --label "Board review" --expires-in-days 30
```

## Optional OIDC / SSO (Okta, Entra ID, Google, Keycloak)

Set `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_REDIRECT_URI`, and optionally `OIDC_PROVIDER_NAME` / `OIDC_SCOPES` to enable Authorization Code + PKCE (`S256`) login via `Assent.Strategy.OIDC`.

### More than one provider

List more providers in `OIDC_PROVIDERS` and give each its own `OIDC_<ID>_*` variables. The login page shows a button for each one, and one account can link several.

```sh
OIDC_PROVIDERS=google
OIDC_GOOGLE_CLIENT_ID=...
OIDC_GOOGLE_CLIENT_SECRET=...
OIDC_GOOGLE_REDIRECT_URI=https://alexandria.example.com/auth/oidc/google/callback
```

`google` already knows its issuer. Any other id also needs `OIDC_<ID>_ISSUER`; `OIDC_<ID>_PROVIDER_NAME` and `OIDC_<ID>_SCOPES` are optional. A provider missing its issuer, client ID or redirect URI is not shown.

For local development, register `http://localhost:4000/auth/oidc/google/callback` with the provider, export the variables and run `just up`.

### Who can sign in

With `ALLOW_SIGNUPS=false`, only admins and the addresses on the allowlist at `/admin/users` can use single sign-on, whichever provider they pick. An allowed address gets an account the first time it signs in. Everyone else sees a generic error, and the reason is in the server log. Removing an address blocks its next single sign-on; it doesn't end open sessions, revoke API tokens or stop password sign-in.

## Running Tests

```sh
just test       # Fast suites (renderer Vitest + Go CLI + server unit tests)
just test-all   # Full suites including Postgres integration tests
```
