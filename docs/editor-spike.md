# Alexandria Next-Generation Collaborative Editor — Architecture & Library Spike

**Status:** Planning Spike (Decision Proposal)  
**Target Stack:** TipTap v3 (ProseMirror, MIT-only) + Svelte 5 + Yjs (`y-prosemirror`) + Elixir `y_ex` (`0.15.0`) over Phoenix Channels  
**Compatibility Baseline:** Node >= 20, Svelte `5.20+`, Vite `6`, Phoenix `1.7.18` / LiveView `1.0`, Elixir `1.20.2` on Erlang/OTP `29` (`erts-17.0.4`)

---

## Executive Summary & Core Recommendation

Alexandria's current `/documents/:id/edit` editor (`DocumentEditLive` + `contenteditable="plaintext-only"` + `Grove.Tree`) proved the V3 collaborative room loop, but hits hard architectural ceilings for Notion/Google Docs–grade authorship and review.

Optimizing for **ecosystem depth, integration maturity, MIT/permissive open-source licensing (zero Pro lock-in), and clean alignment with Alexandria's Svelte 5 + Phoenix stack**, the recommended architecture is:

1. **Editor Engine:** **TipTap v3 (`@tiptap/core` `3.x` + `@tiptap/pm` `3.x`, MIT-only extensions)** mounted directly inside **Svelte 5** using Runes (`$state`, `$effect`) and a thin (~80-line) custom Svelte 5 `mount()`/`unmount()` `NodeViewRenderer` (avoiding legacy v2 `svelte-tiptap` wrappers).
2. **Real-Time CRDT:** **Yjs (`13.6.33`) + `y-prosemirror` (`1.3.7`) + `@y/protocols` (`1.0.7`)** on the client, paired with **`y_ex` (`0.15.0`, Rustler/Yrs NIF)** on Elixir over a role-enforced **Phoenix Channel (`doc:<id>:collab`)** using `y-phoenix-channel` (`0.3.0`) or a thin `@y/protocols` adapter. Replace `grove 0.2.0` rather than running dual CRDTs.
3. **Word/Range Comments & Suggestions:** Dual-anchored ranges combining **Yjs `RelativePosition`** (`y-prosemirror`'s `absolutePositionToRelativePosition` / `relativePositionToAbsolutePosition`, rendered as ProseMirror `Decoration.inline` — *not* Marks) with a **W3C TextQuoteSelector fallback** (`{node_id, anchor_quote, prefix, suffix}`) so comments survive concurrent edits, block moves, and immutable version snapshots.
4. **Unified Canvas:** One Svelte 5 + TipTap canvas rendered on `/documents/:id` using the same `document.css` visual language as static snapshots: `author`/`editor` edits in place, `commenter` highlights and proposes changes in place, `viewer` reads cleanly with zero edit chrome. Immutable published HTML snapshots continue to be produced by the zero-JS Svelte 5 SSR pipeline (`@alexandria/renderer`).

---

## 1. Why the Current `/edit` Falls Short

Inspecting `server/lib/alexandria_web/live/document_edit_live.ex`, `server/priv/static/app.js`, `server/lib/alexandria/collaboration/tree_codec.ex`, and `server/lib/alexandria/collaboration/room.ex` surfaces six structural limitations that cannot be patched incrementally:

| Limitation | Root Cause in Current Implementation | User Impact |
|---|---|---|
| **Lossy inline formatting** | Each block is an isolated `<div contenteditable="plaintext-only">` bound to `DocEditable`. `TreeCodec.ast_to_tree/2` calls `flatten_inlines/1` on load. | Editing a document silently destroys `<strong>`, `<em>`, `<inline-code>`, `<link>`, `<cite>`, and `<term>` markup on save. |
| **Broken block-to-block flow** | Separate `contenteditable` islands per block; `DocEditable` blurs on `Enter` for single-line fields and has no cross-block selection model. | Cannot press `Enter` to split a paragraph, `Backspace` to merge paragraphs, drag-select across blocks, or paste rich multi-block content. |
| **Whole-node LWW stomping** | `Grove.Tree` stores each block's text as an opaque string attribute (`update_text` / `update_props`). `DocEditable` debounces 450 ms and returns `false` from `beforeUpdate()` while focused. | Two users (or a human + agent) typing in the same paragraph overwrite each other's entire paragraph; zero real-time character merging; every pause triggers a full LiveView event + full JSON blob Postgres write. |
| **No Notion-grade authoring ergonomics** | Only `↑`/`↓` gutter buttons and a top-level `+ Insert` dropdown; tables, lists, and charts have no structured editing UI. | No `/` slash command menu, no floating formatting toolbar, no drag-and-drop handles, no live Markdown shortcuts (`**bold**`, `# `, ```` ``` ````), no inline citation/term picker. |
| **Coarse presence & fragile comment anchors** | `Phoenix.Presence` tracks only `focused_node`. `SelectionAnnotate` captures `{node_id, anchor_quote}` strings without positional identity. | No live character-level cursors/selections; duplicate phrases in a paragraph are ambiguous; comments cannot track moving character spans during active editing. |
| **Split Reader vs. Editor experience** | Reader Mode (`/documents/:id`, HEEx) and Editor Mode (`/documents/:id/edit`, LiveView `contenteditable`) are separate codepaths and routes. | Switching between reading, reviewing, and editing causes layout jumps, lost scroll/selection context, and duplicated rendering logic for every block type. |

---

## 2. Editor Framework Comparison

Verified against npm / GitHub / official docs (2025–2026) with explicit focus on **ecosystem breadth, Svelte 5 fit, XML schema fidelity, and MIT-only licensing**.

| Framework | Latest Verified Version | License (Core vs. Paid) | Engine | Yjs / CRDT Ecosystem | Svelte 5 Fit | Verdict |
|---|---|---|---|---|---|---|
| **TipTap v3** (`@tiptap/core`, `@tiptap/pm`) | `3.x` (`~3.35+`) | **MIT** core + standard extensions + `DragHandle`, `UniqueID`, `Collaboration`, `CollaborationCaret`, `Table`, `BubbleMenu`, `Suggestion`. **Paid Pro** = Cloud/Hocuspocus, AI Toolkit, DOCX/PDF Conversion API, Hosted Comments/Tracked Changes SaaS. | ProseMirror | **Best-in-class** (`y-prosemirror`, `@tiptap/extension-collaboration`, `@tiptap/extension-collaboration-caret`) | **Excellent** via direct `@tiptap/core` + Svelte 5 Runes + ~80-line `mount()`/`unmount()` `NodeViewRenderer` | **RECOMMENDED** |
| **ProseMirror directly** (`prosemirror-state`, `-view`, `-tables`, etc.) | `state 1.4.4`, `view 1.44.4`, `tables 1.8.5` | **MIT** (100% open source) | ProseMirror | **Best-in-class** (`y-prosemirror 1.3.7`) | **Excellent** (vanilla DOM + Svelte 5 `mount()` NodeViews) | Strong runner-up; TipTap v3 *gives us* ProseMirror directly with far less boilerplate |
| **BlockNote** (`@blocknote/core`) | `0.54–0.57.x` | **MPL-2.0** core; **GPL-3.0 / Commercial** for `@blocknote/xl-*` (AI, multi-column, exports) | TipTap / ProseMirror | Good (`y-prosemirror` via TipTap) | **Poor** — UI (`@blocknote/react`, Mantine/shadcn/Ariakit) is React-coupled; no first-party Svelte 5 UI | **Reject** (React lock-in + flat block schema clashes with nested `<section>` XML + copyleft/XL split) |
| **Milkdown** (`@milkdown/core`) | `7.25.x` | **MIT** | ProseMirror + Remark | Moderate (`@milkdown/plugin-collab` wraps `y-prosemirror`) | **Good** (headless DOM) | **Reject** — Markdown/Remark-first model fights Alexandria's semantic XML v1.0 (`<comparison>`, `<chart>`, `<definition>`, `<cite>`); smaller ecosystem |
| **Lexical** (`lexical`) | `0.54.x` | **MIT** (Meta) | Custom immutable state engine | Moderate (`@lexical/yjs` exists, fewer battle-tested edge-case bindings than `y-prosemirror`) | **Weak** — first-party UI/plugins assume React (`@lexical/react`); community Svelte adapters lag | **Reject** (React-heavy ecosystem, weaker CRDT/custom-schema plugin depth than ProseMirror/TipTap) |
| **Plate / Slate** (`platejs`) | `53.5.x` / `54.x` | **MIT** core + **Commercial** `@plate-pro/*` | Slate | Moderate (`slate-yjs` lags behind `y-prosemirror` on tables & complex nested nodes) | **Poor** — deeply coupled to React + shadcn/ui | **Reject** (React-only ecosystem + dual-licensed Pro UI) |

### Why TipTap v3 (MIT-Only) Wins for Alexandria

1. **Strongest Ecosystem on the Web:** TipTap sits on ProseMirror — the same foundation behind New York Times, Atlassian, GitLab, Substack, and Linear-adjacent rich editors — giving us direct access to raw ProseMirror primitives (`EditorState`, `Plugin`, `Decoration`, `NodeView`, `y-prosemirror`, `prosemirror-tables`) while removing ~1,500 lines of repetitive command/keymap/input-rule/extension plumbing.
2. **TipTap v3 Mid-2025 License Shift Eliminated the Old Pro Traps:** In June 2025 alongside TipTap v3, Tiptap moved **`@tiptap/extension-drag-handle`**, **`@tiptap/extension-unique-id`**, `Emoji`, `FileHandler`, `Mathematics`, `TableOfContents`, and `Details` to the **MIT License**, and replaced legacy `tippy.js` with **`@floating-ui/dom`** natively. Both **`@tiptap/extension-collaboration`** and **`@tiptap/extension-collaboration-caret`** (v3's updated cursor extension) are MIT. Everything left in TipTap Pro (Hocuspocus Cloud, AI Toolkit, DOCX/PDF conversion API, hosted Comments SaaS) is infrastructure Alexandria intentionally owns itself in Elixir/Phoenix + Postgres + `y_ex`.
3. **Strict Schema Enforcement:** ProseMirror's grammar-based `Schema` maps directly onto `spec/schema/document-v1.xsd` (e.g., `section` must begin with `sectionHeading` followed by allowed block types; `comparison` must have exactly `comparisonPlain comparisonTechnical`; `callout` must have `paragraph+`). Invalid structures are prevented *at edit time*, not just rejected at publish time.
4. **Clean Svelte 5 Integration Without Lagging Wrappers:** Legacy `svelte-tiptap` packages targeted TipTap v2 and break on v3 types/APIs. With Svelte 5's `mount()` and `unmount()` plus `$state` props objects, a custom `SvelteNodeViewRenderer` is ~80 lines of zero-dependency TypeScript that mounts our existing `renderer/src/components/*.svelte` directly inside ProseMirror with full reactive updates and `contentDOM` forwarding for nested editable regions (`Comparison`, `Callout`, `Quote`, `Definition`).

---

## 3. Real-Time CRDT Sync & Character-Level Anchors

### 3.1 CRDT Engine Comparison: Yjs vs. Loro vs. Grove `0.2.0`

| Dimension | **Yjs + `y-prosemirror` + `y_ex`** *(Recommended)* | **Loro (`loro-crdt` + `loro-prosemirror`)** | **Grove `0.2.0`** *(Current V3)* |
|---|---|---|---|
| **Verified Versions & Licenses** | `yjs 13.6.33` (MIT), `y-prosemirror 1.3.7` (MIT), `@y/protocols 1.0.7` (MIT), `y-phoenix-channel 0.3.0` (MIT), `y_ex 0.15.0` (MIT, wraps Rust `yrs`) | `loro-crdt 1.x` (MIT), `loro-prosemirror 0.4.4` (MIT) | `grove 0.2.0` (Apache/MIT, pure Elixir) |
| **Inline Rich Text & Marks** | **Production-hardened.** Character-level merging, overlapping marks (`strong`, `em`, `link`), battle-tested at scale across thousands of apps. | Strong (Fugue/Peritext-inspired rich text), younger ProseMirror binding (`0.4.x`). | **None.** Whole-string LWW per node attribute (`update_text` overwrites whole paragraph). |
| **Tree / Section Moves** | **Emulated (delete + insert in `Y.XmlFragment`).** No native cycle-free move op. *(Mitigated below.)* | **First-class** Kleppmann cycle-free moveable tree + fractional indexing. | **First-class** Kleppmann cycle-free moveable tree + Eg-walker. |
| **Character-Level Anchors** | **First-class `Y.RelativePosition`** + `y-prosemirror` position mappers (`absolutePositionToRelativePosition` / `relativePositionToAbsolutePosition`). | Supports cursors/relative positions in core; less mature ProseMirror anchor tooling. | **None.** Block `node_id` + plain quote string only. |
| **Undo / Redo** | **Mature `yUndoPlugin`** — per-user local undo/redo that never undoes remote human or agent edits. | Built-in `UndoManager` in core; `loro-prosemirror` integration newer. | Local tree undo/redo, server-side only (single shared room stack unless partitioned per user). |
| **Elixir / OTP 29 Server Story** | **`y_ex 0.15.0` on Hex.pm** (`Yex.Doc`, `Yex.XmlFragment`, `Yex.Awareness`, `Yex.Sync.SharedDoc`) via `rustler_precompiled` (`nif_versions: ["2.15"]`). | **No Elixir / Hex.pm binding.** Would require maintaining a custom Rustler NIF or running a separate Node/Rust collab sidecar. | Pure Elixir, zero NIFs, zero Rust. |
| **Browser Payload & Offline** | ~25 KB gzipped (`yjs` + `y-prosemirror` + `@y/protocols`), pure JS (zero WASM), works under strict CSP without `wasm-unsafe-eval`. | ~350–450+ KB gzipped WASM binary; requires `wasm-unsafe-eval` or streaming WASM CSP exceptions. | Server-only (no browser replica, no offline editing). |
| **Ecosystem & Integrations** | **Unmatched.** Default CRDT for TipTap, ProseMirror, CodeMirror 6, BlockNote, Milkdown, Liveblocks, Hocuspocus, `y-indexeddb`. | Growing rapidly, still small compared to Yjs. | Niche (Elixir-only). |

### 3.2 Honest Assessment of Yjs Tradeoffs & Concrete Mitigations

Choosing Yjs over Loro/Grove is overwhelmingly justified by ecosystem depth, native Elixir support (`y_ex`), character-level rich text, and zero-WASM CSP cleanliness — **with two concrete tradeoffs we must engineer around explicitly**:

1. **No Native Tree-Move in `Y.XmlFragment`:**
   - Moving a block or `<section>` in ProseMirror (`@tiptap/extension-drag-handle`) is represented in Yjs as a delete at the old index plus an insert at the new index.
   - **Risk A (Concurrent Move-Move Duplication):** If User A and User B simultaneously drag the *same* section to two different positions, Yjs converges deterministically with two copies carrying the same `id` attribute.
     - *Mitigation:* `@tiptap/extension-unique-id` (configured to preserve `id` on local drag-move and deduplicate colliding `id`s on paste/merge) + our pre-publish XML validator rejecting duplicate `xs:ID`s with a one-click "Keep copy / Merge / Rename ID" repair banner.
   - **Risk B (Comment Anchors Inside a Moved Block):** Because a move deletes and re-inserts the `Y.XmlElement`, pure `Y.RelativePosition` points to the deleted tombstone.
     - *Mitigation:* Dual-anchor comments (Section 3.4) automatically re-attach via `{node_id, anchor_quote, prefix, suffix}` whenever `relativePositionToAbsolutePosition` resolves to `null`, then refresh the stored `rel_start`/`rel_end` against the moved node.

2. **`y_ex 0.15.0` NIF Compatibility on Erlang/OTP 29 (`erts-17.0.4`):**
   - Verified: `satoren/y_ex` `0.15.0` pins its precompiled NIF binaries to **`nif_versions: ["2.15"]`** via `rustler_precompiled`. Because Erlang/OTP guarantees backward compatibility for older NIF API versions (NIF `2.15` loads on OTP 26, 27, 28, and OTP 29 / NIF `2.18`), precompiled binaries work out of the box without installing Rust in development or production.
   - **Fallback Escape Hatch:** If any target architecture (e.g., Alpine musl or custom OTP 29 build) hits a binary mismatch, adding `{:rustler, ">= 0.0.0", optional: true}` with `config :rustler_precompiled, :force_build, y_ex: true` (or env `RUSTLER_PRECOMPILATION_YEX_BUILD=true`) compiles `yrs` cleanly from source in CI/Docker. **Phase 0 immediately validates `y_ex 0.15.0` on our local OTP 29.0 / Elixir 1.20.2 runtime before any editor UI is written.**

### 3.3 Decision on `Grove 0.2.0`: Replace, Do Not Dual-CRDT

Running `Grove.Tree` for macro section moves alongside `Yex.Doc` for paragraph text would require a bidirectional CRDT-to-CRDT synchronizer — guaranteeing split-brain bugs, broken cross-block undo, and double persistence complexity for minimal benefit.

**Decision:** Standardize on **`Yex.Doc` (`y_ex`)** as Alexandria's single collaborative CRDT for text, inline marks, structured attributes, sections, and references. Keep existing `Grove` code untouched behind a feature flag during Phases 1–4, then migrate active drafts and remove `{:grove, "~> 0.2.0"}` in Phase 5.

### 3.4 Google-Docs-Style Word/Range Comments & Inline Suggestions

Do **not** store comments as ProseMirror Marks inside the document schema. Marks bleed when users type at comment boundaries, generate noisy CRDT transactions whenever someone comments (even `commenter`-role users who lack edit permission!), and pollute the semantic XML v1.0 contract.

Instead, store comments/proposals out-of-band in Postgres (`annotations`) with a **dual-anchor contract** and render them as ephemeral **ProseMirror `Decoration.inline` highlights**:

```ts
// 1. Capturing a range anchor when a user or commenter highlights text
import {
  absolutePositionToRelativePosition,
  relativePositionToAbsolutePosition,
  ySyncPluginKey,
} from 'y-prosemirror';
import * as Y from 'yjs';

function captureAnchor(view: EditorView, from: number, to: number) {
  const yState = ySyncPluginKey.getState(view.state);
  const relStart = absolutePositionToRelativePosition(from, yState.type, yState.binding.mapping);
  const relEnd   = absolutePositionToRelativePosition(to,   yState.type, yState.binding.mapping);

  // Encode compact binary relative positions (typically 10–25 bytes each) as base64
  const relStartB64 = toBase64(Y.encodeRelativePosition(relStart));
  const relEndB64   = toBase64(Y.encodeRelativePosition(relEnd));

  // W3C TextQuoteSelector fallback for block moves & historical published versions
  const blockNode = findEnclosingBlockWithId(view.state.doc, from);
  const quote  = view.state.doc.textBetween(from, to, ' ').slice(0, 1000);
  const prefix = view.state.doc.textBetween(Math.max(blockNode.start, from - 32), from, ' ');
  const suffix = view.state.doc.textBetween(to, Math.min(blockNode.end, to + 32), ' ');

  return {
    node_id: blockNode.id,
    anchor_quote: quote,
    anchor_prefix: prefix,
    anchor_suffix: suffix,
    rel_start: relStartB64,
    rel_end: relEndB64,
  };
}
```

```ts
// 2. Resolving anchors on every document update into ProseMirror Decorations
function resolveAnchorRange(state: EditorState, ann: Annotation): { from: number; to: number } | null {
  const yState = ySyncPluginKey.getState(state);

  // Fast path: live Yjs RelativePosition survives arbitrary concurrent typing/insertions/deletions
  if (yState && ann.rel_start && ann.rel_end) {
    const start = relativePositionToAbsolutePosition(
      yState.doc, yState.type, Y.decodeRelativePosition(fromBase64(ann.rel_start)), yState.binding.mapping
    );
    const end = relativePositionToAbsolutePosition(
      yState.doc, yState.type, Y.decodeRelativePosition(fromBase64(ann.rel_end)), yState.binding.mapping
    );
    if (typeof start === 'number' && typeof end === 'number' && end > start) {
      return { from: start, to: end };
    }
  }

  // Fallback path (after block move or in immutable version /v/:n):
  // Locate block by `ann.node_id` and match `anchor_prefix + anchor_quote + anchor_suffix`.
  return matchTextQuoteInBlock(state.doc, ann.node_id, ann.anchor_quote, ann.anchor_prefix, ann.anchor_suffix);
}
```

**Why this works cleanly for Alexandria's RBAC & versioning:**
- A **`commenter`** never mutates the `Y.Doc` at all — they read `yState.binding.mapping` locally to compute `rel_start`/`rel_end` and submit the annotation via Phoenix Channel / REST API.
- **Inline Suggestions (`kind: "revision"`):** Stored with the exact same `(rel_start, rel_end)` + `body` (replacement text/inline nodes). Rendered as `Decoration.inline` (strikethrough) + `Decoration.widget` (green proposed text pill). Clicking **Accept** runs a single editor transaction replacing `[absStart, absEnd]` in the live `Y.XmlFragment` and marks the annotation `accepted` — no full XML re-incorporation roundtrip needed during live drafting!
- **Orphaned Comments:** If both `RelativePosition` and quote-fallback fail (the quoted passage was completely deleted), the thread smoothly drops into the existing "Orphaned / Resolved Context" drawer with its preserved `anchor_quote`.

---

## 4. Companion Libraries & Tooling (100% MIT / ISC)

Every recommended package below is actively maintained, compatible with Svelte 5 + Vite 6 + TipTap v3, and free of commercial/copyleft lock-in:

| Capability | Recommended Package(s) | License | Rationale & Notes |
|---|---|---|---|
| **Editor Core** | `@tiptap/core`, `@tiptap/pm`, `@tiptap/extensions` (`3.x`) | MIT | Core ProseMirror wrapper + bundled v3 utilities (`Dropcursor`, `Gapcursor`, `Placeholder`, `TrailingNode`). **Disable** built-in `UndoRedo` when Yjs collaboration is active! |
| **Collaboration & Cursors** | `yjs` (`^13.6`), `y-prosemirror` (`^1.3.7`), `@y/protocols` (`^1.0.7`), `@tiptap/extension-collaboration`, `@tiptap/extension-collaboration-caret`, `y-phoenix-channel` (`^0.3.0`) | MIT | Standard Yjs + ProseMirror sync, remote carets/selection highlights, and `yUndoPlugin` per-user undo stack. |
| **Server CRDT (Elixir)** | `y_ex` (`~> 0.15.0`) | MIT | `Yex.Doc`, `Yex.XmlFragment`, `Yex.Awareness`, `Yex.Sync.SharedDoc` backed by Rust `yrs` precompiled NIF (`2.15`). |
| **Slash Menu & Bubble Toolbar** | `@tiptap/suggestion`, `@tiptap/extension-bubble-menu`, `@floating-ui/dom` | MIT | TipTap v3 natively uses Floating UI (no `tippy.js`). Same `@floating-ui/dom` powers slash commands (`/`), formatting bubble menu, citation picker (`[@` or `/cite`), term tooltips, and comment cards. |
| **Drag-and-Drop & Stable IDs** | `@tiptap/extension-drag-handle`, `@tiptap/extension-unique-id`, `prosemirror-dropcursor` | MIT | Both `DragHandle` and `UniqueID` are **MIT in TipTap v3**. `UniqueID` generates/preserves Alexandria `xs:ID`-compliant IDs (`^[A-Za-z_][A-Za-z0-9._-]*$`). |
| **Code Blocks** | `@tiptap/extension-code-block-lowlight` + `lowlight` *(editing)*; optional `shiki` *(static SSR)* | MIT | **Recommendation:** Start with **`lowlight`** (highlight.js AST decorations) for editing — zero nested-editor focus traps, native Yjs character sync, tiny bundle with lazy-loaded languages. Reserve `@codemirror/view` + `@codemirror/state` (MIT) NodeView only if authors later demand multi-cursor/LSP inside `<code language="...">`. |
| **Tables** | `@tiptap/extension-table` (`prosemirror-tables 1.8.5`), `-table-row`, `-table-header`, `-table-cell` | MIT | Constrained to Alexandria XSD v1.0: 1 header row (`columns` with `align: left\|center\|right`), `0..N` body rows of `inlineContent`, `caption` attr, disabling arbitrary `colspan`/`rowspan` merges until XSD v1.1. |
| **Live Mermaid Diagrams** | **`beautiful-mermaid` (`^1.1.3`)** *(already in `renderer/package.json`!)* | MIT | Reuse `renderer/src/mermaid.ts` (`renderMermaidSafe()`) directly inside a Svelte 5 `Figure` NodeView! Synchronous, zero DOM/Puppeteer, zero external network/font fetches, debounced 150 ms live SVG preview alongside a collapsible source editor + diagram click-to-pin comments. |
| **Alexandria Semantic Blocks** | Custom Svelte 5 NodeViews reusing `renderer/src/components/` | Internal | `Comparison` (two-column editable `plain` + `technical` child nodes), `Chart` (live SVG preview + declarative series/point table drawer), `Callout` (`kind` pill selector + nested `paragraph+`), `Definition` (`term` input + editable `meaning` + live glossary tooltip registration), `Quote` (`paragraph+` + `attribution`), `References` (structured bibliography editor + `<cite>` autocomplete picker). |
| **Icons** | `@lucide/svelte` | ISC | Official Svelte 5 runes icon package (replaces deprecated `lucide-svelte`). Tree-shakes cleanly to only imported icons. |
| **Accessibility & Shortcuts** | Native ProseMirror ARIA + custom roving-tabindex Svelte menus | MIT | Markdown input rules (`# `, `> `, `- `, `1. `, ```` ``` ````, `**`, `*`, `` ` ``), `Cmd/Ctrl+K` link/citation, `Cmd/Ctrl+Alt+M` comment on selection, `Cmd/Ctrl+Z` / `Shift+Z` bound strictly to `yUndoPlugin`, `aria-live="polite"` sync/validation announcements. |

---

## 5. Alexandria-Specific Architecture

### 5.1 Exact 1:1 Mapping: XML v1.0 ↔ AST v1.0 ↔ ProseMirror Schema ↔ Yjs `Y.Doc`

To guarantee lossless roundtrips (`XML v1.0 → AST → Y.Doc → ProseMirror → Y.Doc → XML v1.0`), the `Y.Doc` is partitioned into **three named shared roots**:

- **`Y.XmlFragment("content")`** — bound directly to TipTap / `y-prosemirror` (document header fields + nested `<section>` tree).
- **`Y.Map("meta")`** — `doc_id`, `lang`, `status` (`draft|review|published|archived`), `authors` (`Y.Array<string>`), `tags` (`Y.Array<string>`), `created`, `updated`. Edited via quiet header pill controls.
- **`Y.Array("references")`** — ordered array of `Y.Map` entries (`{id, title, authors, url, year, note}`) corresponding to `<references>`. Edited via a dedicated Svelte 5 `<ReferencesEditor>` directly below the document body and read reactively by the inline `<cite>` picker.

#### Block & Structural Node Mapping

| Semantic XML v1.0 (`document-v1.xsd`) | AST v1.0 (`ast-v1-details.md`) | ProseMirror Node & Content Expression | Yjs `Y.XmlFragment("content")` Representation |
|---|---|---|---|
| `<document>` root body | `title`, `subtitle`, `summary`, `sections[]` | `doc`: `docTitle docSubtitle? docSummary? section+` | Root `Y.XmlFragment("content")` |
| `<title>` | `title: string` | `docTitle` (`content: "text*"`, marks: `""`) | `<docTitle>` (`Y.XmlElement` + `Y.XmlText`) |
| `<subtitle>` | `subtitle: string \| null` | `docSubtitle` (`content: "text*"`, marks: `""`) | `<docSubtitle>` |
| `<summary>` | `summary: Inline[] \| null` | `docSummary` (`content: "inline*"`) | `<docSummary>` |
| `<section id><heading>...</heading>...</section>` | `{type: "section", id, heading, children}` | `section` (`attrs: {id}`, `content: "sectionHeading block+"`) + `sectionHeading` (`content: "text*"`, marks: `""`) | `<section id="..."><sectionHeading>...</sectionHeading>...</section>` (naturally supports recursive `<section>` nesting!) |
| `<paragraph id>` | `{type: "paragraph", id, children}` | `paragraph` (`attrs: {id}`, `content: "inline*"`) | `<paragraph id="...">` |
| `<list id ordered><item>...</item></list>` | `{type: "list", id, ordered, items}` | `alexandriaList` (`attrs: {id, ordered}`, `content: "listItem+"`) + `listItem` (`content: "inline*"`) | `<alexandriaList id="..." ordered="false"><listItem>...</listItem></alexandriaList>` |
| `<comparison id label><plain/><technical/></comparison>` | `{type: "comparison", id, label, plain, technical}` | `comparison` (`attrs: {id, label}`, `content: "comparisonPlain comparisonTechnical"`) with two `content: "inline*"` child nodes rendered side-by-side in a CSS grid NodeView! | `<comparison id="..." label="..."><comparisonPlain>...</comparisonPlain><comparisonTechnical>...</comparisonTechnical></comparison>` |
| `<code id language filename caption>` | `{type: "code", id, language, filename, caption, content}` | `codeBlock` (`attrs: {id, language, filename, caption}`, `content: "text*"`, `code: true`, marks: `""`) | `<codeBlock id="..." language="yaml" ...>` (`Y.XmlText`) |
| `<figure id src alt><diagram format/><caption/></figure>` | `{type: "figure", id, src, alt, diagram, caption}` | `figure` (`attrs: {id, src, alt, diagramFormat, diagramContent}`, `content: "figureCaption?"`, Svelte NodeView renders `beautiful-mermaid` SVG or image + editable caption `contentDOM`) | `<figure id="..." src="..." alt="..." diagramFormat="mermaid" diagramContent="..."><figureCaption>...</figureCaption></figure>` |
| `<table id><caption/><columns><column align/></columns><row><cell/></row></table>` | `{type: "table", id, caption, columns, rows}` | `table` (`attrs: {id, caption}`, `content: "tableHeaderRow tableRow*"`), `tableHeaderCell` (`attrs: {align}`, `content: "text*"`), `tableCell` (`content: "inline*"`) | Standard ProseMirror table XML elements inside `Y.XmlFragment` |
| `<chart id type unit><title/><caption/><series><point/></series></chart>` | `{type: "chart", id, chart_type, title, caption, unit, series}` | `chart` (`atom: true`, `attrs: {id, chartType, title, caption, unit, series}`, Svelte NodeView renders live `Chart.svelte` SVG + editable series table popover) | `<chart id="..." chartType="bar" ... series="[...]"/>` *(or nested `Y.Map` if collaborative multi-cell chart editing is later needed)* |
| `<callout id kind><title/><paragraph>+</callout>` | `{type: "callout", id, kind, title, paragraphs}` | `callout` (`attrs: {id, kind, title}`, `content: "paragraph+"`, Svelte NodeView with `kind` selector + `contentDOM`) | `<callout id="..." kind="warning" title="..."><paragraph>...</paragraph></callout>` |
| `<definition id><term/><meaning/></definition>` | `{type: "definition", id, term, meaning}` | `definition` (`attrs: {id, term}`, `content: "inline*"`, Svelte NodeView with reactive `term` input + `contentDOM` for `meaning`) | `<definition id="..." term="ztunnel">...</definition>` |
| `<quote id><paragraph>+<attribution/></quote>` | `{type: "quote", id, paragraphs, attribution}` | `quote` (`attrs: {id, attribution}`, `content: "paragraph+"`, Svelte NodeView with `contentDOM` + footer `attribution` input) | `<quote id="..." attribution="RFC 9114"><paragraph>...</paragraph></quote>` |

#### Inline Content Mapping (`inlineContent`)

| XML v1.0 Inline | AST v1.0 Inline | ProseMirror Representation | Notes |
|---|---|---|---|
| `#PCDATA` | `{type: "text", text}` | Text node | Direct `Y.XmlText` |
| `<strong>` | `{type: "strong", children}` | Mark `strong` | Nestable with `em`, `link`, `term` |
| `<em>` | `{type: "em", children}` | Mark `em` | Nestable |
| `<inline-code>` | `{type: "code", text}` | Mark `inlineCode` (`excludes: "_"`) | XSD `<inline-code>` is `xs:string` (no nested marks) — enforced by `excludes: "_"`! |
| `<link href title>` | `{type: "link", href, title, text}` | Mark `link` (`attrs: {href, title}`) | Safe-scheme validator (`https:`, `http:`, `mailto:`, `#`) on parse & render |
| `<cite ref>` | `{type: "cite", ref, text}` | Inline Node `cite` (`inline: true`, `atom: true`, `attrs: {ref, label}`) | Renders as clickable `[1]` chip linked to `<references>`; prevents accidentally typing malformed partial citation brackets |
| `<term ref?>` | `{type: "term", ref, text}` | Mark `term` (`attrs: {ref}`) | Allows natural text editing inside `<term>` while showing live glossary tooltip from document `<definition>` nodes + accepted definition annotations |

> **Schema Design Nuance on `<comparison>`:** Because ProseMirror allows a custom parent node (`comparison`) with two named child block nodes (`comparisonPlain` and `comparisonTechnical`), CSS Grid (`grid-template-columns: 1fr 1fr`) lays them out side-by-side natively inside the *same* ProseMirror editor instance — giving both columns full inline formatting, live Yjs cursors, `Tab` switching between plain and technical views, and character-level comment anchors without needing nested sub-editors!

---

### 5.2 Single Source of Truth: Reader Mode ↔ Editor Mode

Today, Reader Mode (`DocumentLive` + `ReaderComponents` HEEx), static HTML snapshots (`@alexandria/renderer` Svelte 5 SSR), and Editor Mode (`DocumentEditLive` `contenteditable`) are **three separate rendering stacks**.

With the new architecture, we converge to **two clean layers sharing the same Svelte 5 components and `document.css` tokens**:

1. **Interactive Document Canvas (`/documents/:id` & `/documents/:id/v/:version`):**
   - Phoenix LiveView (`DocumentLive`) handles auth, RBAC, version switcher, metadata header, publish modal, and annotation drawer chrome, and mounts a single Svelte 5 island (`phx-hook="AlexandriaCanvas"`, `phx-update="ignore"`).
   - **Role-adaptive on the exact same canvas (zero separate `/edit` wireframe):**
     - **`author` / `editor` (on live draft):** TipTap `editable: true`, connected to `doc:<id>:collab`, showing subtle hover drag-handles, `/` slash menu, bubble toolbar on selection, live collaborator/agent cursors, and a quiet "Publish vN+1" action in the top bar when unpublished changes exist. (Optional "Reading view" toggle flips `editable: false` without reloading.)
     - **`commenter`:** TipTap `editable: false` on the same canvas, receiving live updates (or pinned to a published version), highlighting any exact phrase to drop a `Y.RelativePosition`-anchored comment or `revision` suggestion, hovering `<term>` glossary definitions.
     - **`viewer` / anonymous shared:** TipTap `editable: false` (or static SSR HTML for maximum speed on immutable `/v/:version`), zero edit chrome, clean typography, glossary tooltips, clickable citations.
2. **Immutable Published Snapshots (`/api/v1/documents/:id/versions/:v/rendered`):**
   - Continues to run `@alexandria/renderer` (Svelte 5 SSR, zero client JavaScript, self-contained HTML+CSS) on validated XML v1.0 / AST v1.0 so exported snapshots remain portable, air-gapped, and archivally identical forever.

---

### 5.3 Phoenix Channel & Persistence Architecture (`doc:<id>:collab`)

```mermaid
flowchart LR
  subgraph Browser["Browser (Svelte 5 + TipTap v3)"]
    PM["ProseMirror / TipTap v3"]
    YP["y-prosemirror + yUndoPlugin"]
    YJS["Y.Doc (XmlFragment + Map + Array)"]
    DECO["CommentDecorationsPlugin (RelativePosition)"]
    PROV["y-phoenix-channel / @y/protocols"]
    PM <--> YP <--> YJS
    YJS <--> DECO
    YJS <--> PROV
  end

  subgraph Phoenix["Elixir / Phoenix (OTP 29)"]
    CHAN["DocumentCollabChannel (doc:id:collab)<br/>RBAC Frame Gate"]
    ROOM["YDocRoom GenServer<br/>Yex.Doc + Yex.Awareness"]
    MCP["Anubis MCP Server<br/>alexandria_apply_edit / propose_suggestion"]
    VAL["Alexandria.XML.Validator<br/>+ Svelte SSR Snapshot"]
    PUB["Phoenix.PubSub"]
    CHAN <--> ROOM
    MCP <--> ROOM
    ROOM <--> PUB
    ROOM --> VAL
  end

  subgraph Storage["Persistence"]
    PG[("PostgreSQL<br/>document_drafts (snapshot bytea)<br/>document_draft_updates (append log)<br/>annotations (rel_start, rel_end, quote)")]
    OBJ[("Object Storage / Local<br/>Immutable XML + AST + HTML Snapshots")]
  end

  PROV <== "WSS Binary Yjs Sync + Awareness" ==> CHAN
  ROOM --> PG
  VAL --> OBJ
```

#### Key Server Modules & Responsibilities

1. **Socket & Channel Auth (`AlexandriaWeb.CollabSocket` + `DocumentCollabChannel`):**
   - Mount `socket "/collab", AlexandriaWeb.CollabSocket` in `endpoint.ex`.
   - Authenticate via short-lived signed `Phoenix.Token` passed from `DocumentLive` mount (derived from the authenticated session or `:anonymous` for shared public reads).
   - On `join("doc:" <> doc_id <> ":collab", _params, socket)`:
     - Check `Documents.authorize_read/2` and resolve `role` (`:author | :editor | :commenter | :viewer`).
     - Start/attach to supervised `Alexandria.Collaboration.YDocRoom` via `DynamicSupervisor` + `Registry`.
     - Store `socket.assigns.role` and `socket.assigns.can_edit` (`role in [:author, :editor]`).
   - **Per-frame RBAC write gate (critical security boundary):**
     - `sync_step_1` (state vector request): allowed for all authorized readers.
     - `sync_step_2` / `sync_update` (binary Yjs mutations): **strictly rejected (`{:reply, {:error, %{reason: "forbidden"}}, socket}`) if `not socket.assigns.can_edit`!** Never rely on client-side `editable: false` for authorization.
     - `awareness` frames: allowed for `author`, `editor`, and `commenter` (server stamps `user_id`, `name`, `role`, `kind: "human"` — never trusts client-claimed identity!).

2. **Supervised `YDocRoom` GenServer (`Yex.Doc` + `Yex.Awareness`):**
   - Hydrates `Yex.Doc` on startup by loading `document_drafts.ydoc_state` (compacted snapshot `bytea`) and replaying any subsequent rows in `document_draft_updates` (`ORDER BY seq ASC`), or seeding from the latest published `DocumentVersion` AST via `YDocCodec.ast_to_ydoc/1` if no draft exists yet.
   - Applies incoming validated binary updates via `Yex.apply_update/2`, appends the tiny delta (typically 20–200 bytes) to `document_draft_updates`, and broadcasts to all channel subscribers via `Phoenix.PubSub` (excluding sender).
   - **Compaction:** Every N updates (e.g., 200) or on room idle timeout (15 min with zero subscribers), compacts `Yex.encode_state_as_update/1` + `Yex.encode_state_vector/1` into `document_drafts` in a single Postgres transaction and prunes compacted update rows.
   - **Live Validation Status:** Debounced (500 ms) async task projects `Yex.Doc → XML v1.0`, runs `Alexandria.XML.Validator.validate/1`, and broadcasts lightweight `{:validation_status, valid?, errors}` over the channel so the top bar shows live readiness without blocking typing.

3. **Postgres Schema Additions:**
   - `document_drafts`: add `ydoc_state :binary`, `state_vector :binary`, `engine :string` (`"grove" | "yjs"` during migration).
   - `document_draft_updates`: `id`, `document_id`, `seq :bigint`, `update_bin :binary`, `actor_id :binary_id`, `actor_kind :string` (`"human" | "agent"`), `inserted_at`.
   - `annotations`: add `rel_start :binary`, `rel_end :binary`, `anchor_prefix :string`, `anchor_suffix :string` (all nullable for backward compatibility with V2 block/quote annotations).

4. **Publish Gate (CRDT → Immutable Snapshot):**
   - `POST /api/v1/documents/:id/draft/publish` or clicking **Publish vN+1** calls `YDocRoom.publish/3`:
     1. Projects `Yex.Doc` (`content` + `meta` + `references`) → canonical semantic XML v1.0 (`YDocCodec.to_xml/1`).
     2. Runs `Alexandria.XML.Validator` (strict entity-safe `:xmerl`, depth/size/node caps, XSD v1.0 rules, unique `xs:ID`, valid `<cite ref>` targets, safe URLs/assets).
     3. If invalid, returns structured per-node `{node_id, message}` errors and highlights the offending blocks in the editor (never publishes invalid XML!).
     4. If valid, calls existing `Publishing.publish_version/3`, creating an immutable XML + AST + Svelte SSR HTML snapshot + SHA-256 manifest.

---

### 5.4 Security & Untrusted-Data Boundaries

- **Strict CSP (Zero `eval`, Zero Author JS):**
  - `default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self' wss:; object-src 'none'; base-uri 'none'; frame-ancestors 'self'` (note: eliminate `'unsafe-inline'` styles too if ProseMirror/Floating UI positioning uses CSSOM/nonce or keep strict script-src with zero `unsafe-eval`/`wasm-unsafe-eval`).
  - TipTap v3, ProseMirror, Yjs, Svelte 5, `lowlight`, and `beautiful-mermaid` all execute with **zero `eval`**, **zero `new Function`**, and **zero WASM**.
- **Paste & Input Sanitization:**
  - ProseMirror's `Schema` is an explicit allowlist: unknown HTML tags, `<script>`, `<iframe>`, `on*` event handlers, and arbitrary `style="..."` attributes are dropped at parse time.
  - Custom `link` mark and `figure` `src` validators mirror `renderer/src/sanitize.ts` (allowing only `https:`, `http:`, `mailto:`, `#` for links and traversal-free relative asset paths for images).
- **Safe Mermaid Rendering:**
  - Client-side live preview calls the exact same `renderMermaidSafe()` sanitizer from `renderer/src/mermaid.ts` (stripping `@import`, `foreignObject`, `script`, `on*`, external `url()`), or renders into a Blob/data SVG `<img>` if extra DOM isolation is desired.
- **Channel & Payload Hardening:**
  - Enforce max WebSocket frame size (e.g., 256 KB per Yjs update frame) and per-connection token-bucket rate limits in `DocumentCollabChannel` to prevent memory exhaustion / DoS via malformed CRDT updates.
  - All MCP tool outputs continue wrapping document/draft data in `Alexandria.MCPServer.Tools.wrap_untrusted/1`.

---

### 5.5 Agent Co-Editing Protocol (Server-Side `y_ex` + `anubis_mcp`)

Because `y_ex` runs natively inside `YDocRoom` on the BEAM, AI agents never need a headless browser or ProseMirror runtime to co-edit a live document with humans:

1. **Read Live Draft (`alexandria_get_draft`):**
   - Returns normalized AST v1.0 projected from the live `Yex.Doc` (including every stable `node_id`, current `revision`, and open `annotations`) inside the `untrusted_document_data` envelope.
2. **Direct Live Co-Editing (`alexandria_apply_edit` — requires `author`/`editor` bearer token):**
   - Accepts structured, composable operations applied inside a single atomic `Yex.Doc.transaction/3`:
     - `replace_text_range`: `{node_id, match_quote, replacement, occurrence?}` — computes character diff (`List.myers_difference/2`!) and applies minimal `Yex.XmlText.delete/3` + `Yex.XmlText.insert/4` operations rather than replacing the whole paragraph! **Result:** Humans typing elsewhere in the same paragraph never lose keystrokes, and `Y.RelativePosition` comment anchors outside the changed span stay intact!
     - `insert_block`: `{after_node_id | parent_section_id, block_ast}` — inserts a validated AST block (`paragraph`, `comparison`, `code`, `figure`, `callout`, `definition`, `table`, `chart`, `section`) into `Y.XmlFragment`.
     - `update_block_attrs`: `{node_id, attrs}` — e.g. updating a Mermaid diagram, callout `kind`, or code `language`.
     - `move_block` / `delete_block` / `upsert_reference`.
   - **Live Agent Cursor & Presence:** Before applying edits, `YDocRoom` sets a transient `Yex.Awareness` state for the agent (`%{client_id: agent_client_id, user: %{name: "Claude / Architecture Agent", kind: "agent", model: "...", color: "#7c3aed"}, cursor: target_rel_pos}`), holds it for 2–3 seconds with a subtle highlight, and clears it when idle — so humans watching the page literally see the agent jump to the section and stream edits live!
3. **Non-Destructive Review Mode (`alexandria_propose_suggestion` — works for `commenter`, `editor`, or `author`):**
   - Resolves `{node_id, anchor_quote}` inside `Yex.Doc` to compute exact `Yex.RelativePosition` bounds (`rel_start`, `rel_end`) server-side, stores a `kind: "revision"` / `"definition"` / `"comment"` annotation in Postgres, and broadcasts `{:annotation_created, ann}` over `doc:<id>:collab` so the inline suggestion pops up immediately in every connected browser.

---

## 6. Checklists & Phased Rollout Plan

### Phase 0 — Verification Spike (2–3 Days)
- [ ] Add `{:y_ex, "~> 0.15.0"}` to `server/mix.exs`; verify precompiled NIF `2.15` downloads and passes `Yex.Doc` / `Yex.XmlFragment` / `Yex.Awareness` smoke tests on local **Erlang/OTP 29 (`erts-17.0.4`) / Elixir `1.20.2`**.
- [ ] Document Dockerfile / CI build verification (confirm precompiled NIF works on Linux `x86_64`/`aarch64` target images, and verify `force_build` fallback).
- [ ] Stand up a Vite 6 + TypeScript + Svelte 5 frontend build pipeline (e.g., workspace package `editor/` or `renderer/` emitting `server/priv/static/assets/editor.js` + `.css`) verified under strict CSP (zero `eval`).
- [ ] Write a roundtrip fixture test: `XML v1.0 → AST → Yex.Doc → Yjs binary update → TipTap v3 ProseMirror → Yjs binary update → Yex.Doc → XML v1.0 → Alexandria.XML.Validator` covering all 11 block types + all 7 inline types.

### Phase 1 — Single-User Notion-Like Editor (1–2 Weeks)
- [ ] Build the custom ~80-line Svelte 5 `SvelteNodeViewRenderer` (`mount()` / `unmount()` + reactive `$state` props + `contentDOM`).
- [ ] Implement full Alexandria ProseMirror/TipTap v3 schema (`doc`, `docTitle`, `docSubtitle`, `docSummary`, `section`, `sectionHeading`, `paragraph`, `alexandriaList`, `comparison` + `comparisonPlain`/`comparisonTechnical`, `codeBlock`, `figure`, `table`, `chart`, `callout`, `definition`, `quote`, plus `strong`/`em`/`inlineCode`/`link`/`term` marks and `cite` inline node).
- [ ] Wire MIT authoring ergonomics: `@tiptap/extension-drag-handle`, `@tiptap/extension-unique-id`, `@tiptap/suggestion` (`/` slash menu), `@tiptap/extension-bubble-menu` (`@floating-ui/dom`), `@tiptap/extension-code-block-lowlight` + `lowlight`, `@tiptap/extension-table`, Markdown input rules, `@lucide/svelte` icons.
- [ ] Build rich Svelte 5 NodeViews: live **`beautiful-mermaid`** preview inside `Figure`, two-column `Comparison`, declarative `Chart` editor, `Callout`, `Definition` (+ live `<term>` tooltip wiring), `Quote`, and `<ReferencesEditor>` + `<cite>` autocomplete picker.
- [ ] Wire paste sanitization, live XML v1.0 validation indicator, and "Publish vN+1" action.

### Phase 2 — Yjs + `y_ex` Multiplayer & Live Cursors (1–2 Weeks)
- [ ] Add Postgres migration (`document_drafts.ydoc_state`, `state_vector`, `engine`; new `document_draft_updates` append table).
- [ ] Implement `Alexandria.Collaboration.YDocCodec` (`AST ↔ Yex.Doc ↔ XML v1.0`) and `Alexandria.Collaboration.YDocRoom` GenServer (`Yex.Doc` + `Yex.Awareness` + periodic compaction).
- [ ] Mount `AlexandriaWeb.CollabSocket` + `DocumentCollabChannel` (`doc:<id>:collab`) with signed token auth, per-frame RBAC write enforcement, frame size caps, and rate limiting.
- [ ] Connect client via `y-phoenix-channel` (or thin `@y/protocols` provider) + `@tiptap/extension-collaboration` (`yUndoPlugin`) + `@tiptap/extension-collaboration-caret` (disabling default TipTap `UndoRedo`).
- [ ] Test multi-tab concurrent typing, offline disconnect/reconnect merge, and browser reload state recovery.

### Phase 3 — Word/Range Comments, Inline Suggestions & Unified Canvas (1–2 Weeks)
- [ ] Add Postgres migration on `annotations` (`rel_start`, `rel_end`, `anchor_prefix`, `anchor_suffix`).
- [ ] Implement `CommentDecorationsPlugin` resolving `Y.RelativePosition` via `relativePositionToAbsolutePosition` with W3C TextQuoteSelector fallback and orphaned-thread handling.
- [ ] Build Google-Docs-style aligned right-margin comment rail + highlight-to-comment bubble action (available to `commenter`, `editor`, `author`).
- [ ] Implement inline `revision` suggestions (strikethrough + proposed insertion widget + one-click Accept mutating `Y.XmlFragment`).
- [ ] Unify `/documents/:id` canvas so `author`/`editor` edits in place, `commenter` comments in place, and `viewer` reads cleanly on the exact same Svelte 5 surface.

### Phase 4 — Agent Co-Editing via `y_ex` MCP (1 Week)
- [ ] Upgrade `alexandria_get_draft` and add `alexandria_apply_edit` (with Myers diff minimal character ops inside `Yex.Doc.transaction/3`) and `alexandria_propose_suggestion` (server-side `Yex.RelativePosition` anchoring) in `Alexandria.MCPServer.Tools`.
- [ ] Emit synthetic agent presence/cursor updates into `Yex.Awareness` with distinct agent styling on the canvas.
- [ ] Add edit attribution audit log (`actor_id`, `actor_kind`, `model`, `harness`) and rate limits on `document_draft_updates`.

### Phase 5 — Cutover & Retire Legacy Editor (3–5 Days)
- [ ] Backfill/migrate any active `Grove` drafts in Postgres to `Yex.Doc` snapshots via one-shot Mix migration task.
- [ ] Redirect `/documents/:id/edit` to `/documents/:id?mode=edit` (preserving bookmarks).
- [ ] Remove `DocumentEditLive`, `DocEditable` hook, `TreeCodec`, `Room` (Grove version), and `{:grove, "~> 0.2.0"}` from `server/mix.exs`.
- [ ] Update `docs/design.md` Collaboration Architecture ADR to record the Yjs / `y_ex` decision.

---

## 7. Key Risks, Tradeoffs & Open Questions

### Key Risks & Mitigations

| Risk | Severity | Mitigation |
|---|---|---|
| **Client JS bundle bloat** (`TipTap + ProseMirror + Yjs + beautiful-mermaid + lowlight` could hit ~250–350 KB gzipped if eagerly bundled) | Medium | Code-split with Vite dynamic `import()`: core editor + Yjs (~95–120 KB gz) loads immediately; `beautiful-mermaid` lazy-loads only when a document contains a Mermaid `<figure>` (or user inserts `/diagram`); `lowlight` registers only common languages dynamically. Immutable public `/v/:version` views can stay zero-JS SSR. |
| **`y_ex 0.15.0` NIF on OTP 29 / multi-arch deploys** | Medium | Verify precompiled NIF `2.15` on OTP 29 in Phase 0 Day 1. Add CI matrix check for macOS arm64 + Linux x86_64/arm64. Keep `RUSTLER_PRECOMPILATION_YEX_BUILD=true` documented for air-gapped or custom OTP builds. |
| **Invalid merged CRDT states vs. strict XML v1.0** (e.g., empty `<heading>`, duplicate `xs:ID` after concurrent section move, deleted `<reference>` still cited by `<cite ref>`) | Medium | ProseMirror schema prevents most structural errors live; `YDocCodec` auto-normalizes safe defaults (e.g., regenerating colliding `xs:ID`s on merge) and surfaces remaining issues in a non-blocking live validation rail while keeping `Alexandria.XML.Validator` as an uncompromising gate before publish. |
| **`YDocRoom` memory & NIF scheduler pressure on huge docs** | Low–Medium | Enforce existing XML size/node limits (e.g., max doc size), hibernate/stop idle `YDocRoom` processes after 15 min with zero subscribers, and compact update logs every 200 deltas. |
| **Frontend asset pipeline shift** (`server/priv/static/app.js` is currently hand-written vanilla JS with no bundler) | Low | Introduce a clean Vite build step in `renderer/` (or a shared workspace `web/` alongside `renderer/`) outputting hashed/manifested assets into `server/priv/static/assets/`, while keeping `app.js` LiveView hooks thin. |

### Open Questions to Confirm Before Phase 1

1. **Unified URL vs. Edit Toggle:** Should `/documents/:id` default `author`/`editor` users directly into live editable mode (like Notion), or open in clean Reading Mode with a single instant in-place "Edit" toggle (like Confluence/Google Docs Suggesting vs. Editing)?
2. **Code Block Ergonomics:** Start with **`lowlight`** (fast, lightweight, zero focus traps, native Yjs sync) or invest upfront in a **`CodeMirror 6`** Svelte NodeView for IDE indentation/line numbers inside `<code language="...">`?
3. **Commenter Target Revision:** When a `commenter` visits `/documents/:id` while an unpublished draft exists, should they view and comment on the **latest published version** (default stability) or the **live working draft** (real-time review)?
4. **Schema v1.0 Purity vs. v1.1 Extensions:** Keep Phase 1 strictly locked to `spec/schema/document-v1.xsd` v1.0 (recommended so CLI/MCP/renderer contracts stay 100% compatible), or queue an early v1.1 schema bump for nested lists, task checkboxes, strikethrough, and horizontal rules?
