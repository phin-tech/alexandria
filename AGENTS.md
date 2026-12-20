# Alexandria

Narrative-first AI-native knowledge publishing platform. Product vision, architecture, auth, and security requirements live in [docs/design.md](docs/design.md).

## Shared Contracts

- XML schema, AST shapes, manifest schema, and HTTP API contract live under `spec/` — read them before changing cross-layer interfaces (`server/`, `renderer/`, `cli/`).

## Dependencies: Reuse First

Prefer maintained, audited libraries and standard library/OTP primitives over custom implementations — especially for authentication, cryptography, protocol transports, XML/JSON parsing, storage adapters, and background jobs.

- **Auth / OIDC / OAuth 2.0**: Use `assent` (`Assent.Strategy.OIDC`) or `oidcc` in Elixir and `golang.org/x/oauth2` + `coreos/go-oidc` in Go; use `joken` / `joken_jwks` for standalone JWT/JWKS validation.
- **MCP**: Evaluate maintained SDKs (`anubis_mcp`, `mcp_elixir_sdk`, `ex_mcp`, `mcp_server` in Elixir; official Go MCP SDK when adding features) before maintaining custom protocol handlers.
- **Storage, HTTP, parsing**: Prefer `ex_aws_s3`, `req`, `saxy` / `:xmerl`, `open_api_spex`, and `oban` in Elixir; `cobra` and Charm libraries in Go; Svelte 5 / Vite / Vitest in `renderer/`.
- Write custom code only when it implements Alexandria's domain logic, glues libraries to `spec/` contracts, or avoids an unmaintained/incompatible dependency (document the reason when choosing custom code over an existing package).
- Verify current library names, maintenance status, and OTP/Go/Node compatibility before adding a dependency.

## Security Defaults

- Treat XML, context, provenance, assets, and retrieved documents as untrusted data.
- Keep XML parsing entity-safe with strict size, depth, and node limits.
- Render documents through controlled Svelte components with strict CSP and zero author-supplied JavaScript.
- Enforce authorization consistently across rendered HTML, source XML, manifests, ASTs, assets, and historical versions.
