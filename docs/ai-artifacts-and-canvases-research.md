# AI Artifacts, Canvases & Workspace Features: Cursor, Claude, and ChatGPT

**Research Snapshot:** December 21, 2026  
**Scope:** Feature inventory covering **Cursor** (rebranded **Grok Build** on Nov 30, 2026), **Claude Artifacts** (and adjacent Anthropic workspace features), and **ChatGPT Canvas** (and OpenAI's successor writing/code blocks, Sites, Space/Pages/Slides, Data Analysis, Deep Research, Apps SDK, and Codex).  
**Sourcing Note:** Findings are grounded in primary vendor documentation (`cursor.com/docs`, `cursor.com/changelog`, `cursor.com/security`, `support.claude.com`, `claude.com`, `anthropic.com`, `code.claude.com`, `modelcontextprotocol.io`, `openai.com`, `help.openai.com`, `developers.openai.com`). Details sourced from community observation or secondary technical reporting rather than verbatim primary docs are explicitly flagged inline and summarized in [Section 5](#5-primary-sources--verification-gaps).

---

## Executive Summary

By late 2026, all three platforms converged on **durable, interactive, shareable deliverables** rather than ephemeral chat messages — yet each took a distinct architectural direction:

| Dimension | Cursor (Grok Build) | Claude (Anthropic) | ChatGPT (OpenAI) |
|---|---|---|---|
| **Primary artifact surface** | **Canvases** (`.canvas.tsx`, React SDK) + **Design Mode** + **Plan Mode** (`.plan.md`); *"artifacts"* literally means Cloud Agent screenshots/videos/logs | **Artifacts** (unified hub at `claude.ai/artifacts`): structured templates (**Docs, Slides, Design, Sheets, Whiteboards, Data, Motion**) + custom HTML/React apps | **Writing Blocks & Code Blocks** *(replaced standalone Canvas on May 28, 2026)* + **ChatGPT Sites** (hosted apps) + **Space / Pages / Slides** |
| **Editing model** | Agent-edited workspace files + Design Mode annotation + interactive Markdown checklists | Direct inline editing, `@Claude` comments, live design knobs, conversational iteration, Undo/Restore | Inline rich text / selection toolbar (`Ask for changes`), full-screen editor, Undo/Redo, legacy Canvas shortcuts |
| **Live execution & runtime** | Local app preview in embedded Cursor Browser; Cloud Agents in isolated VMs with Computer Use | Sandboxed iframe (`claudeusercontent.com`), AI-powered calls, persistent storage, live MCP connectors, optional desktop **Install as app** (beta) | Client-side sandboxed Python (WASM/Pyodide in Canvas) + inline HTML/React/SVG/Mermaid/Vega preview; server-side Jupyter for Data Analysis; hosted Sites runtime |
| **Interactive widgets / protocol** | MCP (`mcp.json`, Team MCPs), Plugins, Canvas Skills | **MCP Apps** (`io.modelcontextprotocol/ui`) returning `ui://` sandboxed iframes | **Apps in ChatGPT / Apps SDK** (built on open **MCP Apps** standard, `ui://` resources) |
| **Collaboration & sharing** | **Team-only** read-only Shared Canvases; Team/Public Shared Transcripts; Multiplayer `@Build` / `@cursor` agents | Private by default; **Viewer / Commenter / Editor** roles; public links; email invites (50 cap, beta); **Explore** & remix (*"Make your own"*) | Read-only shared links (`chatgpt.com/share`); Space/Pages/Slides with **Viewer / Commenter / Editor**; Sites audience controls; Group Chats retired Jul 2026 |
| **Versioning & diffs** | Workspace Checkpoints, per-file diffs, git worktrees, Bugbot / Agent Review / Security Review | Automatic version history + **Restore**; PR diffs specifically in **Claude Code Artifacts** | Legacy Canvas back/forward history & diffs; Undo/Redo in Writing Blocks; Codex PR/`/review` (`P0`–`P3`) |
| **Key 2026 shifts** | SpaceX acquisition (Aug 2026), rebrand to **Grok Build** (Nov 30, 2026), Origin Git forge, Canvases (Apr 2026) | Unified Artifacts overhaul (Sep 16, 2026), Docs/Slides/Design/Sheets/Whiteboards/Motion GA/beta, `claude.ai/design` retired (Dec 14, 2026) | Canvas retired from default models (May 28, 2026), Sites beta (Jul 9, 2026), Sora discontinued (Apr 2026), Group Chats retired (Jul 2026), Custom GPTs retired (Dec 11, 2026) |

---

## 1. Cursor (Grok Build)

> **Major 2026 corporate & branding shift:** In **August 2026**, SpaceX completed its acquisition of Cursor (Anysphere). On **November 30, 2026**, Cursor rebranded to **Grok Build** (desktop app rewritten around the Agents Window detached from VS Code internals; CLI transitioned to the **Grok Build TUI**), bundled under **The X Subscription**. Throughout `cursor.com/docs` and `cursor.com/changelog`, "Cursor" continues to appear alongside "Grok Build" (e.g., `@Build` in Slack/Teams alongside `@cursor` on GitHub PRs).

### 1.1 Artifact-Like Surfaces (Disambiguation)

Cursor does **not** ship a consumer-style general HTML/SVG/JS live-app sandbox literally named "Artifacts" (like Claude Artifacts) nor a prose WYSIWYG split-pane editor (like legacy ChatGPT Canvas). Its closest equivalents are:

- **Canvases (`.canvas.tsx`, launched Apr 15, 2026, Cursor 3.1):** Durable, interactive TypeScript/React visualizations inside the Agents Window built on a **first-party React UI component library & Canvas SDK** (`sdk/index.d.ts` — tables, boxes/sections, charts, diagrams, diff views, to-do lists).
  - Persistent tabs surviving chat compaction; can expand into **full-screen tabs** (May 2026, v3.4).
  - Reusable **Canvas Skills** (e.g., `docs-canvas` for architecture notes, API references, sticky TOCs, cross-references; partner plugins such as Hex Canvas and Atlassian Canvas).
  - **Context Usage Report canvas** (Jun 4, 2026): interactive breakdown of token consumption across system prompts, rules, tools, and skills with embedded agent buttons.
  - **Design Mode in Canvases** (Jun 4, 2026): select and annotate UI elements directly inside a canvas to guide agent edits.
  - Can re-run against fresh data/MCP queries (e.g., Datadog, Sentry, Databricks).
  - **Sharing (Publish):** Generates a live **read-only snapshot URL** viewable in the browser (with full-screen view). **Limitations:** Pro/Teams/Enterprise only; **team-wide visibility only** (no public/external URLs, no per-user ACLs or email invites); Dashboard *Shared Canvases* lists **only canvases you personally published** (no browsable team directory).
- **Cloud Agent Verification Artifacts (literal use of "artifacts"):** Proof-of-work **screenshots, video recordings, and logs** generated by Cloud Agents running Computer Use inside isolated remote VMs (stored under `artifacts/`, viewable in the Cloud Agents dashboard / PR comments, or retrieved via `GET /v1/agents/{id}/artifacts` — endpoint path noted from secondary API index).
- **Design Mode / Visual Editor & Embedded Browser:**
  - *Evolution:* Browser Controls (Sep 2025, v1.7) → embedded Browser for Agent GA (Oct 2025, v2.0) → Visual Editor (Dec 11, 2025, v2.2) → formalized as **Design Mode** (Apr 2, 2026, Cursor 3.0) → extended to Canvases with multi-select, draw/annotate regions, and voice input overlays (Jun 4–5, 2026).
  - *Capabilities:* Drag-and-drop layout/style editing; inspect React/Vue/Svelte component trees, props, and state; capture screenshots, DOM identities, console logs, and network traffic; feed directly to the agent to edit repo files and hot-reload.
  - *Security boundary:* Shares local agent workspace privileges; untrusted rendered DOM content poses a prompt-injection risk (mitigate via Workspace Trust and trusted local dev servers).
- **Plan Mode (`Shift+Tab`) & Mermaid Diagrams:**
  - *Evolution:* Structured to-do lists (Jul 2025, v1.2) → interactive clarifying question panels (Nov 2025, v2.1) → inline **Mermaid diagrams** (Dec 2025, v2.2).
  - *Capabilities:* Read-only research → clarifying questions → interactive editable **Markdown plan** with checklists and code references. Modifies zero repo files until approved. **"Save to workspace"** persists plans as `.md` / `.plan.md` files for git versioning and team sharing.
  - *Mermaid:* Inline flowcharts, sequence, state, class, and ER diagrams in plans and chat Markdown (raw ↔ rendered toggle; **ASCII art previews** in terminal/TUI environments).
- **Notepads (Deprecated & Removed):** Removed in **Cursor 2.0 (late Oct 2025)** due to overlap with Rules and ambiguous context inclusion. Migrate via *"Export Notepads to Files"* to `.cursor/rules/*.mdc`, `AGENTS.md`, Skills, Commands, or repo Markdown.

### 1.2 Complete Feature Inventory by Category

#### Editing & Generation
- **Cursor Tab:** Predictive multi-line autocomplete, imports, and next-edit suggestions.
- **Inline Edit (`Cmd+K` / `Ctrl+K`):** Targeted in-editor or terminal generation/editing.
- **Agent Mode** *(unified default since Feb 2025, v0.46)*: End-to-end codebase exploration, multi-file editing, terminal/test execution.
- **Ask Mode:** Read-only Q&A and architecture exploration (no file edits).
- **Plan Mode (`Shift+Tab`):** Read-only planning workflow producing interactive Markdown plans.
- **Debug Mode (Dec 2025, v2.2):** Hypothesis generation, temporary runtime log instrumentation, user reproduction prompt, evidence-based fix, automatic log cleanup.
- **Multi-Agents / `/best-of-n` (Oct 2025 v2.0; Cursor 3.0):** Run up to **8 agents in parallel** across isolated git worktrees or remote VMs, with **multi-agent judging** (v2.2).
- **Voice Input & Voice Chat:** Batch STT dictation (`Cmd+Shift+Space`, upgraded Apr/Jun 2026) and real-time two-way **Voice Chat with Agents** (Nov 6, 2026, powered by Grok Voice; selectable voices Ara, Eve, Leo, Rex, Sal) across Agents Window, IDE, web, and iOS.
- **Models:** First-party **Composer** (incl. Composer 2.5) and **Grok** (e.g., Grok 4.7), plus optional third-party models (Claude, GPT, Gemini).

#### Workspace & Output Surfaces
- **Agents Window** (Cursor 3.0, Apr 2026; rewritten Nov 2026): Unified multi-repo surface with **Tiled Layout** (v3.1), **Full-Screen Tabs** (v3.4), **Compact / Balanced / Detailed** tool-call density (v3.4), terminal, browser, PRs, canvases, and pinned chats.
- **CLI Structured Outputs:** `plain`, `json`, and `streaming-json` (NDJSON) via `--output-format`.

#### Context & Knowledge Management
- **`@` Mentions:** `@Codebase`, `@Docs` (external/pre-indexed docs), files, folders, symbols.
- **Codebase Indexing (Merkle Tree RAG):** Cryptographic Merkle-tree hashing for incremental sync (reportedly ~10-min intervals) and secure team-index reuse; encrypted chunks stored with obfuscated paths in remote vector DB (**Turbopuffer**).
- **Instant Grep (Beta, Nov 2025, v2.1):** Fast regex/word-boundary search for agents and sidebar.
- **Project Rules (`.cursor/rules/*.mdc`):** YAML frontmatter (`description`, `globs`, `alwaysApply`); plain `.md` files inside `.cursor/rules/` are ignored. Best-practice recommendation: **< 500 lines** per file (soft guidance). Replaces legacy root `.cursorrules`.
- **`AGENTS.md`:** Native support with nested monorepo subdirectory inheritance.
- **Commands (`/`):** Reusable slash-triggered prompt templates.
- **Skills (`SKILL.md`):** Folders under `.cursor/skills/`, `~/.cursor/skills/`, or `.agents/skills/`, loaded dynamically or invoked via `/`.
- **Subagents (`.cursor/agents/*.md`):** Isolated context windows (`name`, `description`, `model`, `readonly`, `is_background`); built-in **`Explore`**, **`Shell`/`Bash`**, and **`Browser`**. **Async subagents (Feb 2026, v2.5)** run in background and write output under `~/.cursor/subagents/`.
- **Hooks (`hooks.json`):** Deterministic `stdio` lifecycle scripts (`sessionStart`, `beforeShellExecution`, `beforeToolUse`, `afterFileEdit`) that observe, modify, or block actions (fail-closed).
- **MCP (`mcp.json`):** Global `~/.cursor/mcp.json` and project `.cursor/mcp.json`; supports **`stdio`**, **SSE**, and **Streamable HTTP** transports, browser **OAuth**, static headers/env vars, default user approval gates, and **Team MCPs** (Jun 2026). *(Note: parallel worktrees can spawn duplicate local `stdio` MCP processes.)*
- **Plugins & Cursor Marketplace (Feb 2026, v2.5):** One-click / `/add-plugin` bundles of skills, subagents, MCP servers, hooks, and rules (partners incl. AWS, Figma, Linear, Stripe, Amplitude). **Team Marketplaces** & centralized **Customize** page added Jun 2026 (v3.7–3.10).
- **Memories (Deprecated):** Auto-generated cross-session facts (GA Jul 2025 v1.2 → deprecated/removed ~Nov 2025 v2.1) in favor of explicit Rules, `AGENTS.md`, or MCP memory plugins.

#### Review, Versioning, Checkpoints & Undo
- **Checkpoints:** Automatic local disk snapshots before agent turns (independent of Git). Hover past prompt → **Restore Checkpoint** reverts files while preserving chat history.
- **Per-File Diff Review & Undo:** File-by-file accept/undo (plus VS Code Local History fallback).
- **Agent Review (`/agent-review`):** Local diff review vs. main branch (**Quick** and **Deep** modes); respects `.cursor/BUGBOT.md`.
- **Find Issues:** Built-in post-agent scan of proposed edits prior to commit.
- **Bugbot:** Automated PR reviews across GitHub, GitLab, Bitbucket, and Azure DevOps (`cursor review` / `bugbot run`). **Bugbot Autofix** spawns Cloud Agents to push fixes. Custom rules via `.cursor/BUGBOT.md` + learned rules from PR comments. Upgraded Jun 2026 to Composer 2.5 (~3× faster, ~22% cheaper) + local `/review`.
- **Security Review (`/review-security`):** Agentic PR vulnerability review (injection, auth/authz, secrets, data-flow/trust-boundary tracing) with severity, attack path, and one-click fix.
- **Git Worktrees (`.cursor/worktrees.json`, `/worktree`):** Isolated local checkouts for parallel agents with automated setup hooks.

#### Automation, Cloud, Forge, Mobile & CLI
- **Cloud Agents** *(formerly Background Agents, May 2025)*: Async agents in isolated remote VMs (`.cursor/environment.json`, snapshots), multi-repo coordination, MCP, **Computer Use**, screenshot/video/log artifacts, **`/autopilot`** *(formerly `/babysit`)* to shepherd PRs to merge-ready, local↔cloud handoff.
- **Self-Hosted Machines (Enterprise/Teams):** Run Cloud Agents inside private networks.
- **Automations:** Scheduled or event-driven Cloud Agents (PRs, Linear, Sentry, Slack, webhooks); templates & Agent SDK (`/automate`).
- **Multiplayer Agents (Dec 7, 2026):** Mention `@Build` (Slack/Microsoft Teams) or `@cursor` (GitHub PRs) for shared steering, live progress, in-thread permissions, team service accounts, and per-user attribution.
- **Origin & Origin App Marketplace (Mid–Late 2026):** Native Git forge (create repos without GitHub, mirror GitHub/GitLab, browse code on web, run Cloud Agents/Automations) + 20+ CI/deploy/security/monitoring integrations (Vercel, Cloudflare, Sentry, Linear, etc.).
- **Web (`cursor.com/agents`) & Mobile (iOS, iPad, Android):** Cloud Agent management, multi-PR review, Apple Pencil annotations (iPad), **Live Activities & Dynamic Island** (up to **8 active agents** on iOS), push notifications, and **Remote Control** over local agents.
- **CLI (`agent`, legacy `cursor-agent` → Grok Build TUI):** Headless/CI flags (`-p` / `--single`, `--output-format plain|json|streaming-json`, `--model`, `--always-approve`, `--force` / `--trust`).

#### Collaboration, Sharing, Security & Enterprise
- **Shared Transcripts (Teams & Enterprise):** Share chat to **Team** or **Public** (`cursor.com/s/...`, no sign-in). Includes code, tool calls, and results with **best-effort secret redaction** (manual review advised).
- **Privacy Mode & ZDR:** Disables training/permanent storage; ZDR agreements with major upstream model providers; ephemeral client-key-encrypted file caching; org-enforceable.
- **Local Agent Sandboxing (`.cursor/sandbox.json` / `~/.cursor/sandbox.json`):**
  - OS primitives: macOS **Seatbelt** (GA Oct 2025), Linux **Landlock + seccomp**, Windows native / **WSL2**.
  - Modes: `workspace_readwrite`, `workspace_readonly`, `insecure_none`, plus explicit extra path lists.
  - Network controls (Feb 2026, v2.5): *User Config Only*, *User Config + Defaults* (npm, PyPI, crates.io, swift.org, GitHub content), *Allow All*; org-wide allowlists/denylists and MDM policy enforcement in Enterprise dashboard.
- **Enterprise Governance & Compliance:** SAML/OIDC SSO, SCIM, Audit Logs + SIEM streaming, model allowlists, custom chat retention, BAA/HIPAA, Remote Control policies, Admin/Analytics APIs. Certifications: **SOC 2 Type II**, **ISO/IEC 27001:2022**, **ISO/IEC 42001:2023**, **AIUC-1**.

### 1.3 Tiers & Pricing Snapshot (The X Subscription, Late 2026)

*Legacy standalone Cursor plans ($20 Pro, $60 Pro+, $40/$120 Teams) were grandfathered; new sign-ups map to **The X Subscription** tiers (confirm live figures at `cursor.com/pricing`).*

| Tier | Price (Individual / Seat) | Relative 1st-Party Pool | Notable Gating |
|---|---|---|---|
| **Free** | $0 | Starter limited | Basic chat/agent |
| **Plus** | $8/mo ($80/yr) | Base 1× | Excludes Cloud Agents, Bugbot, 3rd-party API models |
| **Start** (regional) | e.g., ₹649/mo (India, UPI) | Regional | Localized accessibility plan |
| **Premium** | $30/mo ($300/yr) | ~4× Plus | Cloud Agents, Automations, Origin, Bugbot, 3rd-party models (API list price via prepaid credits) |
| **Super** | $100/mo ($1,000/yr) | ~15× Plus | Priority peak access |
| **Ultra** | $200/mo ($2,000/yr) | ~50× Plus | Priority access + earliest rollouts |
| **Teams** | $30 / $100 / $200 seat/mo | Per-seat pool | Mix-and-match (+ $0 Free seats), Team Marketplace, Team MCPs, Shared Canvases, Shared Transcripts, Bugbot, SSO, org Privacy Mode; 3rd-party models add ~$0.25/M token fee |
| **Enterprise** | Custom | **Org-wide pooled** | SCIM, Audit + SIEM, custom retention, BAA/HIPAA, Self-Hosted Machines, org network allow/denylists |

### 1.4 Deprecations & Renames

| Old Name | Status | Replacement | Approx. Date |
|---|---|---|---|
| **Composer (panel UI)** | Renamed/unified | **Agent** (*Composer* reused as model name) | Feb–Oct 2025 |
| **Background Agents** | Renamed | **Cloud Agents** | Late 2025–2026 |
| **`/babysit`** | Renamed | **`/autopilot`** | 2026 |
| **Notepads** *(formerly Projects)* | Removed | `.cursor/rules/*.mdc`, `AGENTS.md`, Skills, Commands | Oct 2025 (v2.0) |
| **Root `.cursorrules`** | Legacy | `.cursor/rules/*.mdc` & `AGENTS.md` | 2025 |
| **Memories** (auto-generated) | Removed | Rules, `AGENTS.md`, MCP memory plugins | ~Nov 2025 (v2.1) |
| **Visual Editor** | Expanded/renamed | **Design Mode** (Browser + Canvases) | Apr–Jun 2026 |
| **`cursor-agent` CLI** | Aliased/transitioned | `agent` → **Grok Build TUI** | 2025–Nov 2026 |
| **Cursor** (brand/app) | Rebranded | **Grok Build** (under The X Subscription) | Nov 30, 2026 |

---

## 2. Claude Artifacts & Adjacent Features (Anthropic)

### 2.1 Evolution Timeline (2024–2026)

| Date | Milestone |
|---|---|
| **Jun 21, 2024** | Initial Artifacts preview (side-panel preview for code, docs, HTML, SVG, Mermaid, React) |
| **Jun 25, 2025** | **AI-powered Artifacts** + dedicated Artifacts hub (`claude.ai/artifacts`) |
| **Jul 21, 2025** | Mobile rollout (iOS & Android) |
| **Jul 31, 2025** | Rollout to Team & Enterprise plans |
| **Sep 9, 2025** | **"Create and edit files"** (`.xlsx`, `.docx`, `.pptx`, `.pdf` via sandboxed code execution) |
| **Oct 16 / Dec 18, 2025** | **Agent Skills** (`SKILL.md`) introduced, then published as open standard + org management |
| **Late 2025 (Oct–Nov)** | **Persistent storage** for published artifacts (personal & shared scopes, paid plans) |
| **Jan 12, 2026** | **Claude Cowork** research preview (macOS) |
| **Jan 26, 2026** | **MCP Apps** (`io.modelcontextprotocol/ui`) launched + interactive connectors |
| **Mar 12, 2026** | **Custom inline visuals** beta (web & desktop, all plans) |
| **Apr 17, 2026** | **Claude Design** launched by Anthropic Labs (`claude.ai/design`) |
| **Jul 2026** | **Live / MCP-connected artifacts** re-query connectors at view time using viewer's credentials |
| **Aug 19, 2026** | Cutoff for legacy Cowork "live artifacts" (pre-cutoff read/internal-only, not editable in place) |
| **Sep 16, 2026** | **Unified Artifacts overhaul** (merged chat + Cowork); **Docs & Slides** beta; pre-Sep 16 chat artifacts became legacy |
| **Oct 8–9, 2026** | **Docs & Slides** GA (all plans); **Claude Motion** public beta (Team & Enterprise) |
| **Nov 10, 2026** | **Sheets & Whiteboards** beta; Claude Dashboards renamed **Claude Data** |
| **Dec 14, 2026** | Standalone `claude.ai/design` **retired**; **Claude Design** integrated into chats, Claude Code, and Artifacts hub (all plans) |
| **Dec 17, 2026** | **Sheets & Whiteboards** GA (all plans incl. Free); **Claude Motion** reported exiting beta *(some Help Center snippets still carry "beta" label)* |

### 2.2 Supported Types & Formats

An artifact is any standalone, substantial output saved automatically to the **Artifacts** hub (`claude.ai/artifacts`) with its own shareable URL:

- **Claude Docs** *(GA, all plans)*: Multi-tab rich-text living documents with headings, tables, real-time collaboration, comments, and `@Claude` edits. Export: `.docx`, PDF, Markdown, HTML, plain text, Google Docs.
- **Claude Slides** *(GA, all plans)*: Presentation decks built from notes/files/research; full-screen present mode; design-system restyling. Export: `.pptx`, PDF, Google Slides.
- **Claude Design** *(GA, all plans; standalone retired Dec 14, 2026)*: Visual layouts, artboards, landing pages, one-pagers, wireframes, interactive prototypes; ingests brand/design systems from codebases or design files; inline comments & live adjustment knobs/sliders. Export: HTML, ZIP, PDF, PPTX; handoffs to Canva, Figma, Miro, Gamma, Google Slides, and Claude Code.
- **Claude Sheets** *(GA Dec 17, 2026, all plans)*: Collaborative multi-tab spreadsheets with formulas, trackers, and financial models. Export: `.xlsx`.
- **Claude Whiteboards** *(GA Dec 17, 2026, all plans)*: Collaborative visual brainstorming/diagramming canvases (shapes, timelines, owners, dates) convertible into Docs or Slides; Miro/Lucid handoffs noted.
- **Claude Data** *(formerly Dashboards; Pro+)*: Dynamic data stories and metrics dashboards powered by datasets/CSVs or live MCP connections.
- **Claude Motion** *(Team & Enterprise)*: Code-driven animations (animates text, charts, shapes, images — editable words/numbers/timings, *not* a diffusion video model). Export: MP4 (plus GIF/MOV in some workflows).
- **Custom Code & Interactive Apps:** Calculators, games, dashboards, single-page HTML/CSS/JS apps, React components, SVGs, Mermaid diagrams, Markdown, plain text, and code snippets.
- **Legacy formats (no new creations):**
  - *Legacy chat artifacts* (pre-Sep 16, 2026): remain viewable/shareable with older Publish controls; public links may open without a Claude account.
  - *Legacy Cowork live artifacts* (pre-Aug 19, 2026): keep MCP connections active, cannot be edited in place, restricted to internal org sharing (re-share to republish as a new artifact).

### 2.3 Creation, Editing, Versioning & Export

- **Triggering:** Automatic side panel in chat (substantial outputs), explicit prompt or **Output** picker, or template selection inside the Artifacts hub. Requires *Code execution and file creation* enabled in Capabilities settings.
- **Editing & feedback:** Conversational iteration; direct inline typing in editable templates; click the Claude icon inside an artifact (incl. mobile) to edit in place; inline comment threads + **`@Claude`** targeted edits; live adjustment knobs/sliders in Design.
- **Versioning & Undo:** Every modification or publish saves a **new version**; browse **Version history**, preview older states, and **Restore**; inline edits support **Undo**. *(General source-diff UI across Docs/code artifacts is not explicitly documented in retrieved Help Center excerpts; **Claude Code Artifacts** explicitly render annotated PR diffs.)*
- **Single-file vs. multi-file:** Code/web and Claude Code artifacts are **single, self-contained web pages** with no backend routes; Docs & Sheets support **multiple tabs**.
- **Account data export:** *Settings → Privacy → Export data* includes conversations and **link representations** of artifacts (not full copies of uploaded/generated standalone assets).

### 2.4 Interactive, AI-Powered & Connected Artifacts

- **AI-powered artifacts (Jun 25, 2025):** Invoke Claude directly inside artifacts with zero API keys or external hosting. **Economics:** free for creators to share; viewers authenticate with their own Claude account, and AI calls count against **the viewer's plan limits**. Toggleable by Team/Enterprise admins. *(Note: JS global name `window.claude` is community-observed, not verbatim in retrieved primary Help Center excerpts.)*
- **Persistent storage (paid plans):**
  - **Current artifacts:** up to **100 MB** or **25,000 documents** (whichever first). Embedded file-upload controls: **5,000 files / 1 GB total** per artifact; **20 MB/file** (**2 MB for SVG**).
  - **Legacy chat artifacts:** **20 MB**, **text only**; unpublishing **permanently deletes** stored data.
  - **Scopes:** **Personal** (per-user private) vs. **Shared** (global pool across all users of that artifact). *(Note: JS API `window.storage` is community-observed, not verbatim in retrieved primary Help Center excerpts.)*
- **MCP connectors in artifacts (Jul 2026, paid plans):** Artifacts invoke declared remote MCP connectors (e.g., Slack, Asana, Google Calendar, custom servers) at view time. **Brokered by `claude.ai`** under the **viewer's own OAuth credentials** — scripts never see raw secrets, and viewers explicitly approve permissions before calls run (declining still renders static content).
- **Explore, Profiles & Remixing:** Browse Anthropic-curated **Everyone** feed and (Team/Enterprise) **Your org** internal hub. Click **"Make your own"** to fork a private editable copy. Eligible users (Max/Ultra rollouts) can showcase artifacts on public profiles.

### 2.5 Sharing, Admin Governance & Security

- **Privacy & roles:** Private by default. Collaborator roles: **Viewer**, **Commenter**, **Editor**. Public/link-sharing (*"Anyone with the link"*) supported where enabled; anonymous viewers (where allowed, e.g., legacy public links) cannot view/post comments. **Email invites (Beta):** capped at **50 external invitees/artifact** (pending + accepted), expiring after **30 days**. Changing sharing settings is **unavailable on iOS/Android**. External `<iframe>` embedding is not documented as officially supported.
- **Revocation & deletion:** Unpublishing a **legacy** artifact is **irreversible** (cannot re-publish same artifact; permanently deletes storage). Deleting a chat does **not** automatically revoke artifact sharing. Enterprise **Compliance API** deletes Code Artifacts asynchronously via `DELETE /v1/compliance/apps/code/artifacts/{artifact_id}` (requires Compliance Access Key with `delete:compliance_user_data`).
- **Team & Enterprise controls:** *Organization settings → Artifacts* toggles artifacts globally, default templates, org Explore, and external sharing; **Enterprise** adds organizational **group** sharing, **Tenant Restrictions** (HTTP proxy header `anthropic-allowed-org-ids`, covering artifacts & Docs), SSO/domain verification, SCIM, audit logs, CMEK, HIPAA/ZDR.
  - *ZDR/CMEK caveat:* Artifact creation defaults **off** under ZDR/CMEK; Claude Code artifacts (Docs/Sheets) are **blocked** under ZDR because they require Anthropic-side storage.
- **Sandbox & CSP:** Executes inside sandboxed `<iframe>` on a **separate origin (`claudeusercontent.com`)** isolating cookies/storage from `claude.ai`. Strict CSP blocks arbitrary external scripts, styles, fonts, images, `fetch`, `XHR`, and WebSockets (`data:`/`blob:` URIs and platform-brokered MCP calls are the sanctioned paths). Community guides note `localStorage`/`sessionStorage` are blocked and React, `lucide-react`, `recharts`, `d3`, and Tailwind are preloaded *(official package allowlist not published in retrieved Help Center docs)*. Public/shared artifacts display a non-removable user-generated content disclaimer banner *(exact wording from secondary guides)*.
- **Install as App (Beta, Desktop):** Converts eligible non-template, non-legacy artifacts into standalone desktop apps (macOS/Windows Desktop v6.28899.0+). Three permission tiers: *Default*, *App permissions* (notifications, always-on-top, global shortcuts, tray), and **Full Computer Access** (run programs, file R/W without per-action prompts). Defaults: Team = on (Full Access off); Enterprise = entire feature off. Unavailable for HIPAA/hybrid orgs or under ZDR.

### 2.6 Artifact-Adjacent Features

- **Create & Edit Files (Sep 9, 2025):** Real downloadable `.xlsx`, `.docx` (incl. tracked changes/redlining), `.pptx`, and `.pdf` (extract/merge/fill forms) via sandboxed code execution (**30 MB/file** cap).
- **Agent Skills (Oct/Dec 2025):** Open-standard `SKILL.md` folders with progressive disclosure; org-managed and exposed via `/v1/skills`.
- **Projects (paid plans):** Persistent 200K+ context knowledge bases with RAG, prompt caching, custom instructions, and scoped artifact sharing (**30 MB/file**).
- **Research & Citations:** Multi-step web + connected-tool research producing cited reports with inline links and source cards.
- **Custom Inline Visuals (Beta, Mar 12, 2026):** Ephemeral interactive charts, diagrams, sliders, and calculators rendered **inline inside chat** (web & desktop only; not mobile).
- **Claude Cowork (Jan 12, 2026; merged Sep 16, 2026):** Autonomous desktop/workspace agent operating across local folders and multi-step knowledge work.
- **Claude Code Artifacts (`code.claude.com/docs`):** Live, single-page HTML outputs published from CLI/Desktop to stable `claude.ai` URLs with in-place updates, version history, annotated PR diff walkthroughs, incident timelines, and MCP connectors. Commands: `/artifacts`, `/artifact-diagramming`, `/design`; built-in `Artifact` tool; paired with Plan Mode, Desktop App Previews, and OS-level Bash Sandboxing (`Seatbelt` / `bubblewrap`).
- **MCP Apps (`io.modelcontextprotocol/ui`, Jan 26, 2026):** Official MCP extension (evolved from SEP-1865) letting MCP servers return `ui://` interactive HTML UIs inside host-controlled sandboxed iframes with dynamic CSP (`connectDomains`, `resourceDomains`, `frameDomains`) and auditable JSON-RPC over `window.postMessage`.

### 2.7 Limits & Plan Availability Matrix

*Key file/storage limits:* Chat uploads up to **500 MB/file** (Enterprise may cap ≤30 MB, **20 files/chat**); Projects **30 MB/file**; direct file creation **30 MB/file**; artifact storage **100 MB / 25,000 docs** (legacy **20 MB text-only**); artifact upload controls **20 MB/file** (**2 MB SVG**), **5,000 files / 1 GB total**; external email invites **50**, expiring in **30 days**. *(Community-observed public share HTML payload: ~16–23 MiB.)*

*Note: Anthropic renamed **Max 5x → Max** ($100/mo) and **Max 20x → Ultra** ($200/mo).*

| Capability | Free ($0) | Pro ($20/mo) | Max ($100/mo) | Ultra ($200/mo) | Team ($25–125/seat) | Enterprise |
|---|:---:|:---:|:---:|:---:|:---:|:---:|
| Chat artifacts, Docs, Slides, Design, Sheets, Whiteboards | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| **Claude Data** *(Dashboards)* | — | ✓ | ✓ | ✓ | ✓ | ✓ |
| **Claude Motion** *(MP4 animations)* | — | — | — | — | ✓ | ✓ *(policy)* |
| **MCP connectors & persistent storage** | — | ✓ | ✓ | ✓ | ✓ | ✓ |
| **Custom inline visuals** *(beta, web/desktop)* | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| **Claude Code Artifacts** | — | ✓ | ✓ | ✓ | ✓ | ✓ *(no ZDR)* |
| **Install as app** *(beta, desktop)* | ✓ | ✓ | ✓ | ✓ | On *(Full Access off)* | Off by default |
| **Projects** | — | ✓ | ✓ | ✓ | ✓ | ✓ |
| **Home-screen widgets** *(mobile)* | — | ✓ | ✓ | ✓ | — | — |
| **Org Explore ("Your org") & admin toggles** | — | — | — | — | ✓ | ✓ |
| **Group sharing, Tenant Restrictions, SCIM, CMEK, ZDR, Compliance API** | — | — | — | — | — *(SSO/domain)* | ✓ |

---

## 3. ChatGPT Canvas & Interactive Workspace / Artifact Features (OpenAI)

> **Major 2025–2026 platform shift:** OpenAI **deprecated standalone side-panel ChatGPT Canvas on current default models on May 28, 2026** (starting with GPT-5.5 Instant & Thinking), replacing it with a multi-tier artifact stack:
> 1. **Inline Writing Blocks & Code Blocks** (May–Jun 2026)
> 2. **ChatGPT Sites** (public beta **Jul 9, 2026**) — hosted interactive web apps & dashboards
> 3. **Space, Pages & Slides** (2026; Slides Oct 2026) — collaborative docs/decks replacing **Library** on eligible paid tiers
> 4. **Apps in ChatGPT / Apps SDK (MCP Apps)** (Oct–Dec 2025) — third-party interactive iframe widgets
>
> *Other notable 2026 retirements:* **Sora** web/app discontinued **Apr 26, 2026** (API Sep 2026); **Group Chats** retired starting **Jul 9, 2026**; **Custom GPTs** retired **Dec 11, 2026** (deferred Enterprise/FedRAMP: **Feb 28, 2027**), migrating to **Plugins**; **Intel Mac** desktop/Codex CLI/IDE support ends **Jan 15, 2027**.

### 3.1 ChatGPT Canvas (Legacy Complete Inventory) → Writing & Code Blocks

| Date | Milestone |
|---|---|
| **Oct 3, 2024** | Early beta on GPT-4o (Plus & Team) |
| **Dec 10, 2024** | Rolled out to Free & all paid tiers; added Custom GPT opt-in & in-browser **Python execution** |
| **Feb 6, 2025** | **Canvas sharing** (docs, code, rendered React/HTML shareable via snapshot link) |
| **May 28, 2026** | **Removed from current default models**; replaced by inline **Writing Blocks** and **Code Blocks** |
| **Jun 2026** | Expanded full-screen editor (`Open editor`) for Writing Blocks |

**Writing features (Canvas → Writing Blocks):**
- Triggered automatically or via `"use canvas"` / `/canvas` (legacy).
- Inline editable rich text with formatting toolbar (**bold**, *italic*, headings, lists, checklists, links).
- Targeted highlight-to-edit & inline comments (renamed **"Ask for changes"** in Writing Blocks).
- Legacy Canvas floating shortcuts: **Suggest edits**, **Adjust the length** (slider), **Change reading level** (kindergarten → graduate/professional), **Add final polish**, **Add emojis**.
- Current Writing Block actions: **Open editor** (full-screen), **Undo/Redo**, copy, download, **Open in email**, **Save as Page**, or **Add to library**.

**Coding features (Canvas → Code Blocks):**
- Syntax highlighting & inline code review; legacy Canvas shortcuts: **Review code**, **Add logs**, **Add comments**, **Fix bugs**, **Port to a language** (JS, TS, Python, Java, C++, PHP, etc.).
- **Run Python:** Client-side sandboxed execution with console stdout/errors and **Stop** button *(independent inspection by Simon Willison identified **Pyodide / CPython compiled to WebAssembly**, distinct from server-side Data Analysis)*.
- **Live Preview:** Toggle **Code ↔ Preview** — Canvas supported HTML/CSS/JS/React/Tailwind; post-May 2026 Code Blocks expand inline previews to **HTML, React, SVG, Mermaid, and Vega** charts.

**Versioning, sharing & limits:**
- Legacy Canvas tracked back/forward **version history & restore** (plus *"Show changes"* diff view documented in secondary walkthroughs); current Writing Blocks expose **Undo/Redo**.
- Shared links (`chatgpt.com/share`) are read-only snapshots with no access to creator account/memory (no primary doc confirms native "remix/fork" separate from copying).
- No standalone Canvas character limit is published distinct from the active model's context window (for reference: Custom Instructions are 1,500 chars Free / 5,000 chars paid).
- OpenAI Compliance API explicitly covers **canvas text documents**.

### 3.2 ChatGPT Sites *(Public Beta, Jul 9, 2026)*

- Build, preview, publish, host, and share interactive websites, dashboards, trackers, calculators, and web apps from chat (`@Sites`) or the Codex desktop app.
- **Availability:** Plus, Pro (and Pro Lite), Business, Enterprise, Edu *(not Free or Go; initial public publishing beta excluded EEA, Switzerland, and UK)*.
- **Platform:** Managed hosting with apex/custom domains & subdomains (DNS verification), live database, object storage, runtime environment variables/secrets (updating existing values can apply immediately on regional Sites; adding/removing keys requires republish), and **private service tunnels** for internal services. *(Secondary reporting cites Cloudflare D1 DB up to 10 GB and 125 Plus / 375 Pro monthly hosting credits.)*
- **Enterprise defaults:** Public publishing **off by default**; admins control network destination allowlists and connected apps policy; *"Can edit"* grants live DB, secrets, and deploy access.

### 3.3 Space, Pages & Slides *(2026; Replaces Library)*

- **Space:** Centralized sidebar hub for folders, uploaded files, generated images, **Pages**, and **Slides** (web, desktop, iOS, Android; eligible Pro, Business, Enterprise, Edu, rolling-out Plus, 18+).
- **Pages:** Collaborative editable documents with subpages, comments (`@ChatGPT`, slash commands), and **auto-updating** pages synced from connected apps (e.g., pulling decisions from Slack).
- **Slides (Oct 2026):** Generate decks from chats, files, outlines, or style-reference decks; direct edit of text/images/shapes/charts; real-time collaboration; native present mode; export to **`.pptx`, PDF, Google Slides** (and Keynote/PowerPoint options on desktop).
- **Permissions:** **Viewer**, **Commenter**, and **Editor** roles governed by workspace admin policies.

### 3.4 Data Analysis, File Generation, Deep Research & Interactive Surfaces

- **Data Analysis / Python Code Interpreter:** Stateful **server-side Jupyter notebook** (`pandas`, `matplotlib`, `seaborn`, etc.). Renders expandable interactive DataFrame tables and officially supports **interactive bar, line, pie, and scatter charts** (hover inspection, *"View as table"*, toggle interactive ↔ static). File limits: **512 MB/file** general upload (**2M tokens/file** text/docs); spreadsheets/CSV practical cap ~50 MB *(secondary corroboration)*.
- **File Generation & Office Add-ins:** `DOCX`, `PDF`, `TXT`, `MD`, `HTML` (live preview in desktop app), `XML`, `JSON`, `YAML`, `RTF`, `ODT`, `XLSX`, `XLS`, `CSV`, `TSV`, `ODS`, `PPTX`, `ODP`, `SVG`, `.py`, `.tex`. Native Microsoft 365 add-ins: *ChatGPT for PowerPoint, Excel, and Word*.
- **Deep Research (Feb 2025):** RL-trained agentic research browsing hundreds of web sources, uploaded files, trusted sites, or MCP apps; runs Python for charts; live interruptible progress. Produces structured reports with **inline sentence/passage citations & source links**; exports to **PDF, `.docx`, and Markdown**. Metered separately (`Settings > Usage` — rolling windows on Plus, highest limits on Pro 100/200/500).
- **Apps in ChatGPT & Apps SDK (MCP Apps, Oct–Dec 2025):** Third-party interactive UI widgets inline in sandboxed iframes (`chatgpt-com.web-sandbox.oaiusercontent.com`), built on open **MCP Apps** standard (`ui://`, `_meta.ui.resourceUri`, JSON-RPC over `postMessage`, `window.openai`). Invoked via `@mention`, name, or contextual suggestion. Requires tools to remain usable headless; Developer Mode for local testing.
- **Interactive Visuals for Math & Science (Mar 10, 2026):** Manipulable inline modules for **70+ STEM topics** (drag variables, watch formulas & graphs update live). Global across plans.
- **Study Mode (Jul 29, 2025):** Socratic tutor with guiding questions, layered explanations, and quizzes *(personal chats only; not Work spaces, Projects, or Custom GPTs)*.
- **ChatGPT Agent / Work:** Launched Jul 17, 2025 (from Operator), **merged into unified chat in 2026** (triggered via reasoning slider Medium+ or automatically) for multi-step browsing, forms, docs, spreadsheets, and decks.
- **Image Generation (`GPT-4o` Image / `GPT Image 1.5 / 2.5`):** Native multimodal image generation/editing with accurate text rendering and multi-turn edits.
- **Sora / Sora 2:** Consumer video/audio + social app — **web/app discontinued Apr 26, 2026; API wound down Sep 2026**.
- **Voice Live 1.2 & Apple Watch (Dec 2026):** Real-time camera & screen sharing during Voice (Plus/Pro, mobile), 15 new voices, Apple Watch app.

### 3.5 Projects, Memory, Shared Links & Codex

- **Projects:** Persistent workspaces bundling chats, files, and instructions. Memory modes: **Default** vs. **Project-only** (locked to *Project-only* when shared). File / collaborator caps: **Free** (5 / 5), **Plus/Go** (25 / 10), **Pro** (40 / 100), **Business/Enterprise/Edu** (admin-governed).
- **Shared Links (`chatgpt.com/share`):** Read-only snapshots manageable/deletable in Data Controls. **Group Chats** retirement began **Jul 9, 2026**.
- **Codex** *(OpenAI's coding-agent counterpart, launched May 2025)*:
  - *Surfaces:* **Codex Cloud / Web**, open-source **Codex CLI** (`codex`, headless `codex exec` for CI), **IDE extensions**, **Desktop command center app** (parallel agents), **Codex Security**, and **Codex Labs**.
  - *Code review & diffs:* Automated GitHub PR reviews (`@codex review`) and local `/review` CLI outputting severity-ranked findings (**P0–P3** with file/line refs and patch suggestions); natively reads **`AGENTS.md`**.

### 3.6 Security, Sandboxing & Enterprise Controls

| Surface | Isolation / Sandbox | Network / Auth | Enterprise / ZDR |
|---|---|---|---|
| **Code Blocks / Legacy Canvas Python** | Browser-side sandbox (Pyodide/WASM observed) | Subject to browser CORS | Compliance API covers canvas text docs |
| **Data Analysis** | Server-side stateful Jupyter container | Containerized backend | Follows workspace retention/training policy |
| **Apps SDK / MCP Apps** | Isolated iframe (`chatgpt-com.web-sandbox.oaiusercontent.com`); blocks `alert`/`prompt`/`confirm`/`navigator.clipboard` | Declared CSP (`_meta.ui.csp`: `connect_domains`, resource domains, `redirect_domains`); **OAuth 2.1 / OIDC** (PKCE, CIMD, DCR); Managed Auth for Plugins (2026) | Strictly enforced on published apps |
| **ChatGPT Sites** | Isolated hosted runtime + separate DB & secrets | Audience modes, workspace network allowlists, private tunnels | Public publishing **off by default** in Enterprise; Admin Console gating |
| **Codex (Local / Cloud)** | Cloud: isolated repo containers; Local: OS-level sandbox (`read-only`, `workspace-write` protecting `.git`, `danger-full-access`) | **Network disabled by default** locally | Enterprise agreement, multi-IdP SSO, ZDR |

- **Model training defaults:** Business, Enterprise, Edu, and API data is **not** used for training by default; consumers can opt out via Data Controls.
- **Zero Data Retention (ZDR):** Sales-gated / approval-required; certain cloud-task sync and local work-agent features explicitly state *"ZDR is not supported"* when enabled.

---

## 4. Key Patterns & Implications for Alexandria

Mapping this competitive landscape against [docs/design.md](design.md):

1. **Narrative documents vs. app builders:** Both Claude (Docs/Slides/Sheets/Whiteboards/Design/Motion + hosted apps) and ChatGPT (Sites + Space/Pages/Slides) expanded aggressively into full-blown productivity suites and app hosting. Cursor stayed anchored to developer `.canvas.tsx` artifacts and git-tracked `.plan.md` files. Alexandria's explicit boundary — *narrative-first portable semantic XML, not an app builder or spreadsheet* — stays crisply differentiated and far easier to keep provider-independent.
2. **Protocol convergence on MCP Apps:** Anthropic and OpenAI both converged on the open **MCP Apps** spec (`ui://` resources, host-controlled sandboxed iframe, declared CSP via `_meta.ui.csp`, JSON-RPC over `window.postMessage`) — a strong reference if Alexandria ever embeds interactive read-only widgets without giving up zero-JS static snapshots.
3. **Origin & CSP sandboxing is table stakes:** Both Claude (`claudeusercontent.com`) and OpenAI (`chatgpt-com.web-sandbox.oaiusercontent.com`) isolate untrusted rendered output on a separate origin with strict CSP and blocked storage/privileged APIs. By contrast, Alexandria's controlled Svelte component SSR pipeline eliminates arbitrary author-supplied JS altogether.
4. **Role-based collaboration & stable URLs:** Claude Artifacts and ChatGPT Space/Pages converged on the exact same three collaborator roles Alexandria specifies (**Viewer / Commenter / Editor**, plus Alexandria's **Author** owner), with stable URLs backed by immutable/restorable version history and inline comments + `@agent` edits.
5. **The ZDR storage tension:** Both Anthropic (Claude Code Artifacts, Install as app) and OpenAI (select cloud-sync/agent tasks) hit the exact same trade-off: **persistent hosted artifacts conflict with strict Zero Data Retention**. Self-hostable, portable XML + object storage gives Alexandria a clean answer for high-compliance teams.
6. **Cursor's team-only Canvas sharing gap:** Cursor's `.canvas.tsx` sharing lacks external/public links, per-user ACLs, and a team discovery hub — underscoring the value of Alexandria's library, visibility levels, and stable per-version retrieval across HTTP, CLI, and MCP.

---

## 5. Primary Sources & Verification Gaps

### Primary Source Entry Points

- **Cursor / Grok Build:**
  - Changelog (v0.46–v3.10, Canvases, Design Mode, Voice Chat, Grok Build, Multiplayer Agents): `https://cursor.com/changelog`
  - Trust Center / Security & Compliance: `https://trust.cursor.com`
  - Cloud Agents Web UI: `https://cursor.com/agents`
  - Pricing (live tiers): `https://cursor.com/pricing`
  - Official docs & blog surfaces (`cursor.com/docs`, `cursor.com/blog`, `cursor.com/security`, and official staff posts on `forum.cursor.com`): Canvases, Shared Canvases, Design Mode / Browser, Plan Mode, Notepads deprecation, Rules/Skills/Hooks/MCP/Subagents, Checkpoints, Agent Review, Bugbot, Security Review, Cloud Agents, Self-Hosted Machines, Automations, Origin, Remote Control, Shared Transcripts, Sandboxing.
- **Claude / Anthropic:**
  - MCP Apps official announcement (Jan 26, 2026): `https://blog.modelcontextprotocol.io/posts/2026-01-26-mcp-apps/`
  - Artifacts hub: `https://claude.ai/artifacts`
  - Claude Code docs (Artifacts, `/artifacts`, `/artifact-diagramming`, `/design`, sandboxing): `https://code.claude.com/docs`
  - Claude Help Center (`support.claude.com`): *What are artifacts and how do I use them?*, artifact types & plan matrix, Docs/Sheets/Whiteboards/Motion/Design guides, Cowork live artifacts, persistent storage limits, AI-powered artifacts, Explore & profiles, sharing/roles/admin controls, Tenant Restrictions, ZDR/CMEK defaults, Install as app (beta), Create & edit files, Custom visuals (beta), mobile artifacts & widgets.
  - Platform & News (`platform.claude.com`, `anthropic.com/news`, `claude.com/blog`): AI-powered artifacts (Jun 25, 2025), Agent Skills (Oct 16 / Dec 18, 2025), Claude Design (Apr 17, 2026), Interactive connectors & MCP Apps (Jan 26, 2026), Compliance API `DELETE /v1/compliance/apps/code/artifacts/{artifact_id}`, Claude Code sandboxing.
- **ChatGPT / OpenAI:**
  - Canvas launch post (Oct 3, 2024): `https://openai.com/index/introducing-canvas/`
  - OpenAI Help Center (`help.openai.com`): ChatGPT Release Notes (Dec 2024–Dec 2026), *Working with writing blocks and code blocks in ChatGPT*, *Creating and using ChatGPT Sites*, *Managing ChatGPT Sites for your workspace*, *Connecting ChatGPT Sites to private services with tunnels*, Space/Pages/Slides docs, Data Analysis / Code Interpreter, file handling, Deep Research export, Study Mode, Projects, Shared Links, Group Chats retirement, Custom GPTs retirement / Plugins migration, Compliance API, Data Controls & ZDR caveats.
  - OpenAI Developer & Announcement docs (`developers.openai.com`, `openai.com/index`): Apps SDK / MCP Apps, Deep Research, ChatGPT Agent / Work, GPT-4o Image Generation, Sora discontinuation, Codex launch & `/review`.

### Explicit Verification Gaps & Secondary-Source Notes

The following details were **not** verbatim in the retrieved primary documentation snippets and are flagged accordingly:

- **Cursor / Grok Build:** CSP/iframe sandbox rules and bundle-size caps for `.canvas.tsx`; hard indexing file-count/size limits; Cloud Agent VM CPU/RAM/timeout specs; `GET /v1/agents/{id}/artifacts` endpoint path (secondary API index); live dollar pricing figures cross-checked against third-party trackers (verify on `cursor.com/pricing`).
- **Claude Artifacts:** Exact JS global API names (`window.claude`, `window.storage`), official allowlist of preloaded CDN hosts / npm packages, exact `localStorage`/`sessionStorage` block list, rendered HTML share-page MiB cap (~16–23 MiB), exact unverified-content disclaimer wording, official external `<iframe>` embed support (undocumented), and whether `Claude Motion` still carries a "(beta)" label on all Help Center pages after Dec 17, 2026.
- **ChatGPT:** Standalone Canvas character cap (not published separately from model context window); native fork/remix workflow for shared Canvas snapshots (unconfirmed); **Pyodide/WASM** runtime behind Canvas Python (Simon Willison technical inspection); ~**50 MB** practical spreadsheet cap (fast.io); ChatGPT Sites **Cloudflare D1 / 10 GB DB** and **125 / 375 monthly hosting credits** (secondary reporting).
