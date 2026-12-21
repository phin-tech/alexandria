# Publishing Guide

Alexandria supports three document formats (`kind`), each with immutable version history, role-based access control, SHA-256 content hashes, and provenance/context manifests.

## Choosing a Format

| Format (`kind`) | Best for | Stored source | Reader & Editor | Interactive JS |
| --- | --- | --- | --- | --- |
| **`xml`** (default) | Structured proposals, RFCs, literate docs, automated proposal incorporation | `source.xml` (validated against `spec/schema/document-v1.xsd`) | Controlled Svelte 5 SSR + LiveView Reader + TipTap/Yjs co-editing | None (strict CSP) |
| **`markdown`** | READMEs, notes, agent drafts, GitHub Flavored Markdown & CommonMark | `source.md` (exact original bytes) | Controlled Svelte 5 SSR + LiveView Reader + TipTap/Yjs co-editing | None (strict CSP) |
| **`html`** | Quarto (`--embed-resources`), Plotly, Observable, nbconvert reports | `rendered.html` (original self-contained HTML) | Isolated sandboxed `<iframe>` with document-level & quote-anchored comments | Allowed only inside sandbox origin |

### Should Markdown be stored as Markdown or converted to XML?

Alexandria keeps the **exact original Markdown bytes** in `source.md` and parses them directly into the normalized **AST v1.0** (`ast.json`) used to render HTML:

- `GET /api/v1/documents/:id/versions/:version/source` and `alexandria_get_source` return your exact Markdown byte-for-byte (matching `content_sha256`).
- GFM features like YAML frontmatter, `~~strikethrough~~`, task checkboxes (`- [x]`), and `> [!NOTE]` alerts map cleanly to AST v1.0 without maintaining a lossy XML round-trip.
- Rendering, inline margin comments, hover tooltips, Mermaid SVGs, and offline HTML export all reuse the exact same AST pipeline as XML documents.

> **Tip:** If you want automated proposal incorporation (`incorporate_proposals`), choose `xml`. For Markdown documents, comments, replies, and live editing work on the AST, while `incorporate_proposals` returns `unsupported_kind`.

---

## GitHub Flavored Markdown / CommonMark (`kind: "markdown"`)

Upload or paste via **Import Markdown** (`/documents/new?mode=markdown`), the HTTP API, or the `alexandria_publish_markdown` MCP tool.

### Supported Syntax

- **YAML frontmatter** (optional, max 64 KiB, delimited by `---`): `title`, `subtitle`, `summary` (or `description`), `authors` (or `author`), `tags`, `status` (`draft | review | published | archived`), `lang`, `slug`, `created` (or `date`), `updated`.
- **Headings & sections**: H1–H6 nest into AST sections. A leading H1 becomes the document title when no explicit or frontmatter title is set (or is consumed if it matches the frontmatter title).
- **Inline formatting**: `**bold**`, `*italic*`, `~~strikethrough~~`, `` `inline code` ``, links, GFM autolinks.
- **Lists & task lists**: ordered, unordered, nested items, and `- [x]` / `- [ ]` checkboxes (`☑` / `☐`).
- **Tables**: pipe tables with `:---`, `:---:`, and `---:` column alignment.
- **GitHub alerts**: `> [!NOTE]`, `> [!TIP]`, `> [!WARNING]`, `> [!CAUTION]`, and `> [!IMPORTANT]` render as styled callouts.
- **Blockquotes**: rendered as structured quote blocks.
- **Fenced code blocks**: optional `filename=` or `title=` in the info string (e.g. ```` ```yaml filename=mesh.yaml ````).
- **Mermaid diagrams**: ```` ```mermaid ```` fences render as dark-mode-aware SVGs via `beautiful-mermaid`.
- **Footnotes**: `[^1]` and `[^1]: ...` map to Alexandria's inline `<cite>` links and bibliography `<references>` section.
- **Images**: local relative asset paths (uploaded alongside the document) render as `<figure>` blocks; safe external `https://` / `http://` image URLs are preserved as clickable caption links without fetching remote hosts during SSR.

### Security Limits

- Max input size: **5 MiB** UTF-8 (no null bytes).
- Max section depth: **16**; max AST nodes: **25,000**.
- **Raw HTML blocks and inline HTML are stripped** — zero author-supplied JavaScript ever runs.
- Link URLs are restricted to `https:`, `http:`, `mailto:`, and `#fragment`.

### API Examples

Validate without publishing:

```sh
curl -X POST http://localhost:4000/api/v1/validate \
  -H "Content-Type: application/json" \
  -d '{"markdown": "# Hello\n\nSome **GFM** content."}'
```

Publish a Markdown file:

```sh
curl -X POST http://localhost:4000/api/v1/documents \
  -H "Authorization: Bearer $ALEXANDRIA_TOKEN" \
  -F "kind=markdown" \
  -F "visibility=private" \
  -F "slug=design-notes" \
  -F "markdown=@README.md;type=text/markdown"
```

Publish a new version:

```sh
curl -X POST http://localhost:4000/api/v1/documents/design-notes/versions \
  -H "Authorization: Bearer $ALEXANDRIA_TOKEN" \
  -F "markdown=@README.md;type=text/markdown"
```

Retrieve the raw Markdown source:

```sh
curl http://localhost:4000/api/v1/documents/design-notes/versions/1/source \
  -H "Authorization: Bearer $ALEXANDRIA_TOKEN"
```

### Fetching Any Document as Markdown (`/md`)

Append `/md` to any document or version URL to fetch a `text/markdown; charset=utf-8` representation (same authorization rules as the document itself):

- Latest version: `GET /documents/<slug>/md` (or `GET /api/v1/documents/<slug>/md`)
- Specific version: `GET /documents/<slug>/v/<version>/md` (or `GET /api/v1/documents/<slug>/versions/<version>/md`)

For `kind: "markdown"` documents this returns the exact original `source.md`; for `kind: "xml"` documents it renders the normalized AST v1.0 into GitHub Flavored Markdown (frontmatter, tables, alerts, Mermaid fences, and footnotes). Interactive HTML reports return `406 Not Acceptable`.

---

## Semantic XML (`kind: "xml"`)

Use semantic XML v1.0 (`spec/schema/document-v1.xsd`) when you want strict schema validation, paired plain/technical `<comparison>` blocks, `<definition>` glossary blocks, `<chart>` data visualizations, and one-click proposal incorporation (`POST /api/v1/documents/:id/incorporate`).

Validate and publish via the UI (`/documents/new?mode=xml`), the Go CLI (`alexandria publish`), the HTTP API (`POST /api/v1/documents`), or MCP (`alexandria_validate` + `alexandria_publish`).

---

## Interactive HTML Reports (`kind: "html"`)

Publish self-contained HTML exports (for example `quarto render --embed-resources`, Plotly, Observable, or nbconvert notebooks) via **Upload HTML** (`/documents/new?mode=html`), the HTTP API, or MCP (`alexandria_publish_html`).

```sh
curl -X POST http://localhost:4000/api/v1/documents \
  -H "Authorization: Bearer $ALEXANDRIA_TOKEN" \
  -F "kind=html" \
  -F "visibility=private" \
  -F "slug=q4-retention" \
  -F "tags=quarto,analysis" \
  -F "html=@report.html;type=text/html"
```

### Isolation Model

- Uploaded HTML is **never executed on the main Alexandria origin**. Requests to `/rendered` redirect to the isolated sandbox origin (`SANDBOX_PORT`, default `4001`).
- Reports run inside `<iframe sandbox="allow-scripts allow-downloads">` with zero cookies, short-lived signed capability tokens, `connect-src data: blob:`, `form-action 'none'`, and `referrer-policy: no-referrer`.
- `?download=1` and `/source` serve the file strictly as a download attachment (`default-src 'none'; frame-ancestors 'none'`).
- A lightweight serve-time `postMessage` bridge enables best-effort text selection and quote-jump comments without mutating the stored HTML artifact or its SHA-256 digest.
