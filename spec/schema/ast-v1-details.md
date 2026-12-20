# Alexandria AST v1.0 Exact Block Shapes

Both the Elixir XML normalizer (`server/lib/alexandria/xml/`) and the Svelte 5 SSR renderer (`renderer/src/`) MUST produce and consume these exact JSON shapes.

## Top-level Document

```json
{
  "version": "1.0",
  "id": "doc-istio-migration",
  "lang": "en",
  "title": "Istio Migration Proposal",
  "subtitle": "Moving cluster workloads to Ambient Mode",
  "summary": [ /* Inline[] */ ],
  "meta": {
    "authors": ["Platform Engineering"],
    "tags": ["networking", "istio"],
    "status": "review",
    "created": "2026-12-20T10:00:00Z",
    "updated": null
  },
  "sections": [ /* Section[] */ ],
  "references": [
    {
      "id": "ref-ambient",
      "title": "Istio Ambient Mode Architecture",
      "authors": "Istio Maintainers",
      "url": "https://istio.io/latest/docs/ambient/",
      "year": "2025",
      "note": "Official overview"
    }
  ]
}
```

## Inline Nodes (`Inline[]`)

- `{ "type": "text", "text": "..." }`
- `{ "type": "strong", "children": Inline[] }`
- `{ "type": "em", "children": Inline[] }`
- `{ "type": "code", "text": "..." }`
- `{ "type": "link", "href": "https://...", "title": string | null, "text": "..." }`
- `{ "type": "cite", "ref": "ref-id", "text": "[1]" }`
- `{ "type": "term", "ref": "def-id" | null, "text": "ztunnel" }`

## Block Nodes (`Block`)

Every block has `type` and stable `id` (string).

1. **section**
   ```json
   { "type": "section", "id": "overview", "heading": "Architecture Overview", "children": [ /* Block[] */ ] }
   ```
2. **paragraph**
   ```json
   { "type": "paragraph", "id": "p-1", "children": [ /* Inline[] */ ] }
   ```
3. **list**
   ```json
   { "type": "list", "id": "list-1", "ordered": false, "items": [ /* Inline[][] */ ] }
   ```
4. **comparison**
   ```json
   { "type": "comparison", "id": "ambient-mode", "label": "Ambient vs Sidecar", "plain": [ /* Inline[] */ ], "technical": [ /* Inline[] */ ] }
   ```
5. **code**
   ```json
   { "type": "code", "id": "code-1", "language": "yaml", "filename": "namespace.yaml", "caption": "Enable ambient mode", "content": "istio.io/dataplane-mode: ambient" }
   ```
   (`language`, `filename`, `caption` are `string | null`)
6. **figure**
   ```json
   {
     "type": "figure",
     "id": "fig-1",
     "src": "assets/arch.png",
     "alt": "Ambient mode node layout",
     "caption": [ /* Inline[] */ ],
     "diagram": { "format": "ascii", "content": "..." }
   }
   ```
   (`src` is `string | null`, `caption` is `Inline[] | null`, `diagram` is `{ format: "ascii" | "mermaid" | "dot", content: string } | null`)
7. **table**
   ```json
   {
     "type": "table",
     "id": "tbl-1",
     "caption": "Resource overhead comparison",
     "columns": [{ "label": "Mode", "align": "left" }],
     "rows": [[ /* Inline[] per cell */ ]]
   }
   ```
   (`caption` is `string | null`; `align` is `"left" | "center" | "right"`)
8. **chart**
   ```json
   {
     "type": "chart",
     "id": "chart-1",
     "chart_type": "bar",
     "title": "Memory Overhead per Node",
     "caption": "Measured across 50 pods",
     "unit": "MiB",
     "series": [
       { "name": "Sidecar", "points": [{ "label": "Node A", "value": 1200 }] }
     ]
   }
   ```
   (`title`, `caption`, `unit` are `string | null`; `chart_type` is `"bar" | "line"`)
9. **callout**
   ```json
   { "type": "callout", "id": "callout-1", "kind": "warning", "title": "Kernel requirement", "paragraphs": [ /* Inline[][] */ ] }
   ```
   (`kind` is `"note" | "tip" | "warning" | "caution" | "important"`; `title` is `string | null`)
10. **definition**
    ```json
    { "type": "definition", "id": "def-ztunnel", "term": "ztunnel", "meaning": [ /* Inline[] */ ] }
    ```
11. **quote**
    ```json
    { "type": "quote", "id": "q-1", "paragraphs": [ /* Inline[][] */ ], "attribution": "RFC 9114" }
    ```
    (`attribution` is `string | null`)

## Asset URL Resolution

When rendering a document for version `N` of document `doc_id`, the renderer receives an optional second field on the stdin wrapper JSON:

```json
{
  "ast": { /* DocumentAST */ },
  "manifest": { /* optional Manifest */ },
  "options": {
    "asset_base_url": "/api/v1/documents/doc_id/versions/1/assets/",
    "interactive": false,
    "reader_header": {
      "back_url": "/documents/istio-migration-proposal",
      "annotations_url": "/documents/istio-migration-proposal#annotations",
      "version": 1,
      "visibility": "shared",
      "status": "review",
      "annotations_count": 2,
      "provenance_label": "architecture-assistant"
    }
  }
}
```

When `reader_header` is present, the standalone renderer emits a quiet, single-line editorial bar at the top of the page (pure HTML/CSS, zero JS). When omitted or `null`, the document renders with no header bar (e.g., when embedded inside an iframe). All URLs in `reader_header` are sanitized (`https:`, `http:`, or single-leading-slash relative path starting with `/` and not `//`).

If stdin is a raw `DocumentAST` (no `ast` wrapper), treat it directly with default options (`asset_base_url: ""`, `interactive: false`).
Only safe asset paths (no `..`, no leading `/`, no scheme) and safe link schemes (`https:`, `http:`, `mailto:`, `#`) are permitted in rendered `href`/`src` attributes.
