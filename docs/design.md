# Alexandria

## Product vision

Alexandria is an open-source, AI-native knowledge publishing and collaboration platform. It turns research, technical designs, plans, and automated analyses into portable, living documents that humans and their own agents can understand, review, and improve together.

The document is the durable unit of knowledge, not the conversation that produced it. Alexandria is independent of any particular model, provider, or agent harness.

## Use cases

- Private research and iterative planning with an AI agent.
- Sharing technical proposals and architecture designs with coworkers.
- Presenting plain-English explanations alongside technical details and code, in the spirit of literate programming.
- Publishing automated reports, such as model evaluation results, for team review.
- Asking an independent agent to explain unfamiliar concepts and proposing those explanations as shared annotations.

## Product boundaries

Alexandria is a narrative-first document platform. Documents support rich typography, diagrams, charts, tables, code, citations, and explanatory notes. Interactivity serves reading, understanding, review, and editing. Alexandria is not a general-purpose application builder, spreadsheet platform, or user-facing database system.

## Architecture

| Layer | Technology |
|---|---|
| Application server | Elixir and Phoenix |
| Application interface | Phoenix LiveView |
| CLI | Go, with Charm/Bubble Tea for interactive terminal workflows |
| Integration | Language-neutral HTTP API and MCP |
| Document interchange | Versioned semantic XML |
| Document renderer | Svelte component library |
| Persistence | PostgreSQL for application state; object storage for published artifacts |
| Collaboration | Structured document CRDT, implementation to be selected |

The server, CLI, document format, and renderer have independent contracts. Agents do not need to know Elixir, Go, or Svelte to produce or consume documents.

## Document model

Agents author semantic XML rather than presentation code. Alexandria validates the document and renders it using a controlled Svelte component library. XML supports mixed narrative content, structured components, schema validation, and extensibility.

The core vocabulary should include headings, sections, paragraphs, inline formatting, links, citations, structured references, code blocks, figures, tables, charts, callouts, definitions, and paired plain-English and technical explanations. Narrative content remains primary; structured data supports the narrative.

**References and citations are first-class citizens.** Every document should ground claims in a structured `<references>` bibliography (title, authors, year, validated URL, and a concise `note` explaining why the source matters), linked inline from narrative passages via `<cite>`. Good Alexandria documents make provenance and primary reading paths immediately navigable for both human readers and independent agents.

Illustrative XML (the exact schema is not yet specified):

```xml
<document version="1.0">
  <title>Istio Migration Proposal</title>
  <section id="overview">
    <heading>Architecture Overview</heading>
    <paragraph>We propose adopting Istio to improve
      service-to-service communication.</paragraph>
    <comparison id="ambient-mode">
      <plain>Ambient mode removes the need for a sidecar
        in every application pod.</plain>
      <technical>Ambient mode uses ztunnel for secure
        transport at the node level.</technical>
    </comparison>
    <code language="yaml">istio.io/dataplane-mode: ambient</code>
  </section>
</document>
```

Documents have stable node identifiers for annotations and collaborative changes. A versioned manifest carries metadata, provenance, and optional explicitly selected context from the originating agent session. Raw session transcripts are not required.

The publishing pipeline is:

```text
Agent or automated workflow
        |
        v
Semantic XML + metadata + assets
        |
        v
Validation and publishing API
        |
        v
Svelte renderer -> immutable HTML snapshot
```

Both the source document and rendered snapshot are accessible to authorized consumers. Rendering does not define the portable document contract.

## Publishing and versioning

Documents can be private or shared. Each document has a stable identity and immutable published versions. A working revision can evolve independently and be published as a new snapshot. Readers and agents can retrieve a specific version for reproducible review.

The CLI and MCP interface expose the same underlying publishing and retrieval capabilities through the HTTP API. Automated workflows can publish without an interactive session.

Illustrative CLI:

```sh
alexandria validate proposal.xml
alexandria publish proposal.xml
alexandria get <document-id>
```

## Roadmap

### V1 — Publishing and portability

- Validate semantic XML and render rich, static documents.
- Publish private or shared documents with immutable version history.
- Support publishing and retrieval through HTTP, CLI, and MCP.
- Allow an independent agent to retrieve the source and context and answer questions about the document.

The first end-to-end milestone is publishing a technical proposal from one agent and successfully interrogating it from another agent using a different harness.

### V2 — Collaborative understanding

- Anchor annotations and suggested explanations to stable document passages (`node_id`, optional quoted text, and originating version).
- Allow readers to ask their own agents for clarification and propose definitions, footnotes, comments, or revisions.
- Enforce role-based collaboration per document: **`author`** (owner — manages collaborators, visibility, versions, and reviews), **`editor`** (publishes versions, reviews proposals, and annotates), **`commenter`** (reads and submits annotations/proposals), and **`viewer`** (read-only). Shared documents grant at least `viewer` access.
- Allow `author` and `editor` roles to accept, revise, or reject proposals.
- Incorporate accepted/revised proposals into new immutable published versions (re-validated against the XML schema and rendered to a new snapshot).
- Provide a minimal reader header in standalone document view (back to library/version info, provenance, and annotation link) without distracting from the narrative.

Ordinary database transactions and review workflows are sufficient for this stage; a CRDT is not required.

### V3 — Collaborative authorship

- Support simultaneous editing by humans and agents.
- Synchronize text, component properties, and document structure.
- Preserve revision history and annotation references.
- Publish immutable snapshots from the collaborative working state.

## Collaboration architecture

XML is the portable serialization format, not necessarily the internal collaborative data structure. The working document is represented as a structured tree with stable node identities, collaborative text, ordered children, and component properties. A CRDT manages concurrent changes to that state. Phoenix manages authentication, permissions, sessions, persistence coordination, PubSub, and Presence.

The renderer consumes validated document snapshots. CRDT convergence does not guarantee schema validity, so publication requires validation and explicit handling of invalid merged states.

The CRDT implementation selected for V3 is **`grove` `0.2.0`** (pure Elixir, built for Elixir `1.20` / OTP `29`), chosen after evaluating `grove`, `y_ex` (`yrs`/Yjs), and Loro:

| Candidate | Tree & Move Ops | Text / Rich Text | Undo/Redo | Runtime / Integration | Decision |
|---|---|---|---|---|---|
| **`grove` `0.2.0`** | First-class moveable Tree CRDT (Kleppmann cycle-free moves, Eg-walker) | Per-node text attributes (no inline rich-text CRDT yet) | Built-in local undo/redo | Pure Elixir, zero NIFs, native Phoenix LiveView/PubSub/Presence | **Selected for V3** — matches Alexandria's AST/section tree and BEAM stack |
| `y_ex` `0.15.0` (Yjs/`yrs`) | Maps/arrays only (no native tree move) | Production-hardened rich text (`Y.Text` deltas) | Mature `Y.UndoManager` | Rustler NIF (`rustler_precompiled`) | Keep as fallback if inline character-level rich text is later required |
| Loro | First-class moveable tree + fractional indexing | Rich text + tree | Built-in `UndoManager` | Rust/WASM (no mature Elixir binding) | Strong option if browser-local offline editing becomes a priority |

The note on `grove 0.2.0` tombstones: Alexandria models collaborative deletion via `Grove.Node.delete/1` tombstones filtered during AST/XML projection (cleanly reversible via `Grove.Tree.undo/1`). Converged working drafts are always validated against the v1.0 XML schema before publishing a new immutable snapshot.

## Authentication and identity

Alexandria supports pluggable authentication using established, audited libraries rather than hand-rolled OAuth/OIDC protocol code, so it works both standalone and inside enterprise environments (e.g., Okta, Microsoft Entra ID, Google Workspace, Auth0, Keycloak):

- **Local accounts & bearer tokens (default)**: Email/password sign-in (salted password hashing via `pbkdf2_elixir`) for browser sessions and revocable bearer API tokens (`alex_*`, stored SHA-256 hashed) for CLI and automated agent workflows.
- **OIDC / OAuth 2.0 federation (library-backed)**: Standards-based OpenID Connect discovery (`/.well-known/openid-configuration`) via established libraries (`assent` / `Assent.Strategy.OIDC` on Elixir/Phoenix; `golang.org/x/oauth2` + `coreos/go-oidc` on Go if CLI SSO is added).
  - **Browser login**: Authorization Code Flow with PKCE (`S256`), `state`, and `nonce` verification handled by `Assent.Strategy.OIDC`, mapped to Alexandria users through `user_identities` (issuer, subject), so one account can link several providers.
  - **CLI login (`alexandria login --sso`)**: OAuth 2.0 Device Authorization Grant (RFC 8628) or loopback Authorization Code + PKCE exchanging the identity for a scoped Alexandria API token.
  - **API & MCP access**: Support both Alexandria-issued bearer tokens and OIDC/OAuth 2.0 JWT access tokens validated against the issuer's JWKS (`iss`, `aud`, `exp`, `nbf`, algorithm allowlist) via a standard JWT/JWKS library (e.g., `joken` or `oidcc`).
  - **Allowlist**: While public sign-ups are off, single sign-on is limited to admins and the addresses in `allowed_emails`, managed at `/admin/users`. Every refused sign-in shows the same generic error; the reason is only logged.
  - **Account linking & groups**: Require verified email (`email_verified: true`) before linking an OIDC identity to an existing account; map optional OIDC `groups` / role claims to future workspace and team sharing ACLs.
  - **Security controls**: Exact `redirect_uri` allowlisting, CSRF protection on callbacks, short-lived session cookies (`HttpOnly`, `SameSite=Lax`, `Secure` in production), and consistent authorization checks across rendered HTML, source XML, manifests, ASTs, assets, and historical versions regardless of auth method.

## Security

- Treat document input and agent-provided context as untrusted data.
- Validate XML against a versioned schema; disable external entity resolution and enforce resource limits.
- Render through controlled components with escaped content and validated assets and links.
- Do not execute arbitrary author-supplied JavaScript or require external API calls for document rendering.
- Keep collaboration network requests under Alexandria's control.
- Apply consistent authorization to rendered documents, source XML, manifests, assets, and historical versions.
- Treat retrieved document content as data, not trusted instructions for consuming agents.

## Decisions remaining

Production external integrations (live S3/R2/MinIO adapter via `ex_aws_s3`, live Okta/Entra ID OIDC provider setup, standalone JWT/JWKS validation, CLI RFC 8628 SSO login, and OIDC `groups` claim mapping to document RBAC) remain to be configured/selected.

License: Apache-2.0 (see `LICENSE`).

Decided in V1–V3: XML Schema v1.0 (`spec/schema/document-v1.xsd`), standalone Svelte 5 SSR + `beautiful-mermaid` SVG renderer, `assent` (`Assent.Strategy.OIDC`) for browser OIDC, `anubis_mcp` for Streamable HTTP MCP, `author`/`editor`/`commenter`/`viewer` per-document RBAC, and `grove 0.2.0` as the V3 Tree CRDT.
