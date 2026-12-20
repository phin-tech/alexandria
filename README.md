# Alexandria

Narrative-first, AI-native knowledge publishing and collaboration platform. See [docs/design.md](docs/design.md) for product vision, architecture, authentication, and security design, and [AGENTS.md](AGENTS.md) for repository guidelines.

## Repository Layout

```text
spec/        Shared contracts: XML XSD v1.0, AST v1.0, manifest JSON Schema, OpenAPI 3.1, example doc
renderer/    Standalone Svelte 5 SSR document renderer (Node CLI -> self-contained HTML snapshots)
server/      Elixir/Phoenix + LiveView + PostgreSQL + ObjectStorage + assent OIDC + anubis_mcp (/mcp)
cli/         Go CLI (Cobra) + Bubble Tea interactive browser + stdio MCP bridge (alexandria mcp)
docs/        Product and architecture design documents
```

## Quickstart

With Docker running and [`just`](https://github.com/casey/just) installed:

```sh
just up
```

This starts PostgreSQL via Docker Compose, builds `renderer/` and `cli/` if needed, runs `mix ecto.setup`, and launches Phoenix at `http://localhost:4000` (Web UI, `/api/v1`, and `/mcp`). Other useful recipes: `just down`, `just build`, `just test`, `just test-all`.

Or run each layer manually:

### 1. Start PostgreSQL

```sh
docker compose up -d
```

### 2. Build the Svelte 5 Renderer

```sh
cd renderer
npm install
npm run typecheck
npm run build   # produces dist/cli.js and dist/render.js
npm test
```

### 3. Start the Phoenix Server

```sh
cd server
mix deps.get
mix ecto.setup
mix phx.server
```

The server listens on `http://localhost:4000` with:

- **LiveView web UI**: `/`, `/login`, `/register`, `/documents/new`, `/documents/:id`, `/settings/tokens`
- **REST API v1**: `/api/v1/*` (contract in [spec/api/openapi.yaml](spec/api/openapi.yaml))
- **Streamable HTTP MCP**: `/mcp` (powered by `anubis_mcp`, protocol `2025-03-26`)
- **OIDC / SSO (optional)**: `/api/v1/auth/oidc/config`, `/auth/oidc/login`, `/auth/oidc/callback` (powered by `assent`)

### 4. Build & Use the Go CLI

```sh
cd cli
go build -o bin/alexandria ./cmd/alexandria

# Validate locally without a server
./bin/alexandria validate --local-only ../spec/examples/istio-migration.xml

# Register or sign in (saves bearer token with 0600 permissions)
./bin/alexandria register --email dev@example.com --name Dev
./bin/alexandria login --email dev@example.com

# Publish, inspect, and browse
./bin/alexandria publish ../spec/examples/istio-migration.xml \
  --visibility shared \
  --context ../spec/examples/istio-manifest-context.json
./bin/alexandria list
./bin/alexandria get <document-id> --format source
./bin/alexandria browse
```

## Connecting Agents via MCP

Alexandria exposes the same 8 tools (`alexandria_validate`, `alexandria_publish`, `alexandria_list_documents`, `alexandria_get_document`, `alexandria_list_versions`, `alexandria_get_source`, `alexandria_get_manifest`, `alexandria_get_ast`) over two transports. All retrieved document content, source XML, ASTs, manifests, and context are wrapped with `trust: "untrusted_document_data"` so consuming agents treat them strictly as data, never as instructions.

- **Remote / Streamable HTTP (recommended)**: point your MCP client at `http://localhost:4000/mcp` with `Authorization: Bearer <alex_token>` (backed by `anubis_mcp`).
- **Local stdio bridge**: run `alexandria mcp` with `ALEXANDRIA_URL` and `ALEXANDRIA_TOKEN` set.

## Optional OIDC / SSO Configuration (Okta, Entra ID, Google, Keycloak)

Local accounts and bearer API tokens work out of the box. To enable OIDC Authorization Code + PKCE (`S256`) login via `Assent.Strategy.OIDC`, set:

```sh
export OIDC_ISSUER="https://your-org.okta.com/oauth2/default"
export OIDC_CLIENT_ID="..."
export OIDC_CLIENT_SECRET="..."
export OIDC_REDIRECT_URI="http://localhost:4000/auth/oidc/callback"
export OIDC_PROVIDER_NAME="Okta"
export OIDC_SCOPES="openid profile email"
```

When configured, `/login` displays the SSO button automatically.

## Running Tests

```sh
# Renderer (Vitest)
cd renderer && npm test

# CLI (Go)
cd cli && go test ./...

# Server (unit tests without Postgres)
cd server && mix test --exclude db

# Server (full suite with Postgres running)
cd server && mix ecto.setup && mix test
```

## Security Highlights

- XML parsing rejects DTD/ENTITY/XXE declarations and enforces byte-size (5 MiB), nesting-depth (32), and node-count (25,000) limits before normalization.
- Document snapshots are rendered through controlled Svelte 5 components with zero `{@html}`, strict link/asset sanitization, inlined CSS (no external font/CDN calls), and strict CSP (`default-src 'none'; style-src 'unsafe-inline'; img-src 'self' https: http:;`).
- Authorization checks (`private` vs `shared`, owner-only writes) apply consistently across HTML snapshots, source XML, manifests, ASTs, assets, historical versions, and MCP tools.
- Document mutations over `/api/v1` and `/mcp` require a revocable SHA-256-hashed bearer API token (`alex_*`), preventing cookie-based CSRF.
