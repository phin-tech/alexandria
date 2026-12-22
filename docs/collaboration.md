# Collaboration, Roles & Annotations

Alexandria combines role-based access control, immutable published versions, anchored annotations/proposals, and real-time collaborative editing.

## Per-Document Roles (RBAC)

| Role | Read | Comment / Propose | Edit / Publish / Review | Manage Visibility, Collaborators & Delete |
| --- | :---: | :---: | :---: | :---: |
| **`author`** (owner) | Yes | Yes | Yes | Yes |
| **`editor`** | Yes | Yes | Yes | — |
| **`commenter`** | Yes | Yes | — | — |
| **`viewer`** | Yes | — | — | — |

- Documents with `visibility: "shared"` grant implicit **`viewer`** access to anyone (including anonymous readers).
- Explicit collaborator rows override implicit access when higher (e.g., granting `commenter` or `editor` on a shared doc).
- Email invites are accepted through their link. They are only accepted automatically at sign-in when the address is known to belong to the account: verified by single sign-on, created by an admin, or any account while sign-ups are off.
- Approved global glossary terms can only be changed by an admin or an editor of the term's source document; anyone else's terms wait for approval at `/glossary`.
- Manage collaborators from **`/documents/:slug/manage`** or via `POST`/`DELETE /api/v1/documents/:id/collaborators`.

## Annotations & Proposals

All annotations carry a stable anchor (`node_id`), optional `anchor_quote` (plus W3C `prefix`/`suffix` and Yjs relative positions in the collaborative editor), originating `version_number`, and optional `origin` metadata (`agent`, `model`, `harness`, `session_ref`).

Supported kinds:

- **`comment`** — discussion notes and threaded replies (`parent_id`).
- **`definition`** — proposed glossary term (`term` + `body`). Accepted/revised definitions automatically power hover tooltips across the document.
- **`footnote`** — explanatory note anchored to a passage.
- **`revision`** — suggested replacement or refinement.

### Direct vs. Review Mode

Authors can toggle a document's workflow in **`/documents/:slug/manage`**:

- **Direct mode** (default): definitions and revisions submitted by `author` or `editor` are automatically accepted.
- **Review mode**: all proposals start as `open` and require explicit `accepted`, `revised`, or `rejected` review.

For semantic XML documents, accepted/revised `definition`, `footnote`, and `revision` proposals can be incorporated into a new immutable version `N+1` from the reader bar, HTTP API (`POST /api/v1/documents/:id/incorporate`), or MCP (`alexandria_incorporate_proposals`).

## Live Collaborative Editing

Opening **`/documents/:slug`** or **`/documents/:slug/edit`** on an XML or Markdown document loads the TipTap v3 + Svelte 5 + Yjs editor synchronized over `/collab` (`y_ex` + `Phoenix.PubSub`):

- Authors and editors can edit live, drag-reorder blocks, use `/` commands, upload sanitized PNG/JPEG/WebP/GIF/SVG/`.excalidraw` assets, and edit Mermaid diagrams with live preview.
- Commenters open the same Y.Doc room in read-only mode with full relative-position anchored inline commenting.
- When a new version is published outside the editor (API, MCP, restore), a draft without edits moves to it automatically. A draft with edits shows a notice to keep it or discard it, and `draft/publish_xml` returns `409 stale_draft` until the request says `"overwrite": true`. Readers see the published version meanwhile.
- Agents can participate in real time via `alexandria_apply_edit` and `alexandria_propose_suggestion`.

## Interactive HTML Report Commenting

Interactive HTML reports (`kind: "html"`) support document-level threaded comments alongside the sandboxed iframe. When readers highlight text inside the report, Alexandria's serve-time `postMessage` bridge captures a best-effort text quote (`anchor_quote`, `prefix`, `suffix`) so clicking a quote badge scrolls to and highlights that passage inside the report.
