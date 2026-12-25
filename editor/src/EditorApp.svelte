<script lang="ts">
  import { onMount, onDestroy, tick } from 'svelte';
  import { Editor, type JSONContent } from '@tiptap/core';
  import StarterKit from '@tiptap/starter-kit';
  import BubbleMenu from '@tiptap/extension-bubble-menu';
  import Collaboration from '@tiptap/extension-collaboration';
  import CollaborationCaret from '@tiptap/extension-collaboration-caret';
  import DragHandle from '@tiptap/extension-drag-handle';
  import * as Y from 'yjs';
  import { Awareness } from 'y-protocols/awareness';
  import { Socket } from 'phoenix';
  import { PhoenixChannelProvider } from 'y-phoenix-channel';
  import { astToProseMirror, isSafeHref, proseMirrorToXml } from './codec';
  import { CiteMark, InlineMathMark, TermMark } from './extensions/marks';
  import {
    AlexandriaBlockquote,
    AlexandriaTable,
    AlexandriaTableCell,
    AlexandriaTableHeader,
    AlexandriaTableRow,
    CalloutNode,
    ChartNode,
    ComparisonNode,
    ComparisonPlainNode,
    ComparisonTechnicalNode,
    DefinitionNode,
    MathBlockNode,
    MermaidFigureNode,
    createCodeBlockExtension,
    createUniqueIdExtension,
  } from './extensions/nodes';
  import { SlashCommand } from './extensions/slashCommand';
  import {
    CommentsExtension,
    captureAnchorFromSelection,
    commentPluginKey,
  } from './extensions/comments';
  import type {
    AnnotationRecord,
    CapturedAnchor,
    CollaboratorPresence,
    DocumentAST,
    DocumentMetaState,
    DraftState,
    EditorConfig,
    GlobalGlossaryEntry,
    Reference,
  } from './types';

  const DEFAULT_COLORS = ['#1d4ed8', '#0f766e', '#b45309', '#7c3aed', '#be123c', '#0369a1'];

  function pickUserColor(id: string, provided?: string): string {
    if (provided && /^#[0-9a-fA-F]{3,8}$/.test(provided)) return provided;
    let hash = 0;
    for (let i = 0; i < id.length; i++) {
      hash = (hash * 31 + id.charCodeAt(i)) >>> 0;
    }
    return DEFAULT_COLORS[hash % DEFAULT_COLORS.length]!;
  }

  let { config }: { config: EditorConfig } = $props();

  // Derived permissions
  const canEdit = $derived(config.role === 'author' || config.role === 'editor');
  const canComment = $derived(
    config.role === 'author' || config.role === 'editor' || config.role === 'commenter',
  );
  const userColor = $derived(pickUserColor(config.user.id, config.user.color));

  // DOM refs
  let mountEl: HTMLDivElement | undefined = $state();
  let bubbleMenuEl: HTMLDivElement | undefined = $state();
  let railEl: HTMLElement | undefined = $state();
  let titleEl: HTMLTextAreaElement | undefined = $state();
  let subtitleEl: HTMLTextAreaElement | undefined = $state();
  let imageInputEl: HTMLInputElement | undefined = $state();

  async function uploadAndInsertImage(file: File) {
    if (!editor || !canEdit) return;
    if (!config.onUploadImage) {
      showToast('Publish v1 first to upload images.', { error: true });
      return;
    }
    const lowerName = file.name.toLowerCase();
    const isAllowed =
      ['image/png', 'image/jpeg', 'image/webp', 'image/gif', 'image/svg+xml'].includes(file.type) ||
      lowerName.endsWith('.excalidraw') ||
      lowerName.endsWith('.svg');
    if (!isAllowed) {
      showToast('Supported files: PNG, JPEG, WebP, GIF, SVG, and .excalidraw.', { error: true });
      return;
    }
    try {
      showToast('Uploading image…');
      const uploaded = await config.onUploadImage(file);
      const cleanAlt = file.name.replace(/\.[^.]+$/, '').replace(/[-_]+/g, ' ').trim() || 'Image';
      editor
        .chain()
        .focus()
        .insertContent({
          type: 'mermaidFigure',
          attrs: {
            src: uploaded.name,
            alt: cleanAlt,
            caption: '',
            format: 'mermaid',
            code: '',
          },
        })
        .run();
      showToast('Image inserted');
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Image upload failed', { error: true });
    }
  }

  // Reactive UI state
  let syncStatus: 'synced' | 'syncing' | 'local' = $state('local');
  let docTitle = $state('');
  let docSubtitle = $state('');
  let currentVersion = $state(1);
  let publishing = $state(false);
  // Set while the draft lacks a newer published version; `keep` once the user chose the draft.
  let draftConflict: 'ask' | 'keep' | null = $state(null);
  let resettingDraft = $state(false);
  let toast: { message: string; url?: string; error?: boolean } | null = $state(null);
  let collaborators: CollaboratorPresence[] = $state([]);
  let annotations: AnnotationRecord[] = $state([]);
  let globalGlossary: GlobalGlossaryEntry[] = $state([]);
  let activeAnnotationId: string | null = $state(null);
  let showLinkInput = $state(false);
  let linkUrl = $state('');
  let isBold = $state(false);
  let isItalic = $state(false);
  let isCode = $state(false);
  let isLink = $state(false);
  let canUndo = $state(false);
  let canRedo = $state(false);

  // Comment composer state
  let composerAnchor: CapturedAnchor | null = $state(null);
  let composerKind: 'comment' | 'revision' | 'definition' = $state('comment');
  let composerTerm = $state('');
  let composerBody = $state('');
  let composerSaveGlobal = $state(false);
  let composerSubmitting = $state(false);
  let composerExpanded = $state(false);
  let composerTop: number | null = $state(null);
  let composerTextareaEl: HTMLTextAreaElement | undefined = $state();

  // Reply state
  let replyOpenFor: string | null = $state(null);
  let replyBody = $state('');
  let replyExpanded = $state(false);

  const activeReplyThread = $derived(
    replyOpenFor ? rootThreads.find((t) => t.id === replyOpenFor) ?? null : null,
  );

  // Right-margin vertical anchor offsets (thread id -> px top offset)
  let cardOffsets: Record<string, number> = $state({});
  let railMinHeight = $state(160);

  // Theme mode synced with window.AlexandriaTheme
  let themeMode: 'system' | 'light' | 'dark' = $state('system');
  const THEME_ICONS: Record<'system' | 'light' | 'dark', string> = {
    system: '◐',
    light: '☀',
    dark: '☾',
  };
  const THEME_LABELS: Record<'system' | 'light' | 'dark', string> = {
    system: 'System',
    light: 'Light',
    dark: 'Dark',
  };

  function cycleTheme() {
    const api = (window as unknown as { AlexandriaTheme?: { cycle: () => 'system' | 'light' | 'dark' } }).AlexandriaTheme;
    if (api) {
      themeMode = api.cycle();
    } else {
      const order: Array<'system' | 'light' | 'dark'> = ['system', 'light', 'dark'];
      themeMode = order[(order.indexOf(themeMode) + 1) % order.length]!;
      if (themeMode === 'system') delete document.documentElement.dataset.theme;
      else document.documentElement.dataset.theme = themeMode;
    }
  }

  // Non-reactive runtime references
  let editor: Editor | null = null;
  let ydoc: Y.Doc | null = null;
  let draft: DraftState = { revision: 0, stale: false };
  let metaMap: Y.Map<unknown> | null = null;
  let refsArray: Y.Array<Reference> | null = null;
  let awareness: Awareness | null = null;
  let phoenixSocket: Socket | null = null;
  let phoenixProvider: PhoenixChannelProvider | null = null;
  let seedTimer: ReturnType<typeof setTimeout> | null = null;
  let toastTimer: ReturnType<typeof setTimeout> | null = null;
  let layoutRaf: number | null = null;

  // Derived thread grouping: settled definitions live in the Glossary, not the Comments rail
  let railTab: 'comments' | 'glossary' | 'outline' = $state('comments');
  let outlineItems: { id: string; level: number; text: string; pos: number }[] = $state([]);

  function refreshOutline() {
    if (!editor) return;
    const next: { id: string; level: number; text: string; pos: number }[] = [];
    editor.state.doc.descendants((node, pos) => {
      if (node.type.name === 'heading' && node.textContent.trim()) {
        next.push({
          id: String(node.attrs.id ?? `h-${pos}`),
          level: Number(node.attrs.level ?? 2),
          text: node.textContent.trim(),
          pos,
        });
      }
    });
    outlineItems = next;
  }

  function jumpToHeading(pos: number) {
    if (!editor) return;
    editor.commands.focus(pos + 1);
    try {
      const coords = editor.view.coordsAtPos(pos + 1);
      window.scrollTo({ top: Math.max(0, window.scrollY + coords.top - 96), behavior: 'smooth' });
    } catch {
      // ignore scroll fallback
    }
  }

  function startAgentRequestFromSelection(preset?: string) {
    startCommentFromSelection();
    composerKind = 'revision';
    composerBody = preset ? `@agent ${preset}` : '@agent ';
  }

  function isSettledDefinition(a: AnnotationRecord): boolean {
    return a.kind === 'definition' && (a.status === 'accepted' || a.status === 'revised');
  }

  const allRootThreads = $derived(annotations.filter((a) => !a.parent_id));
  const glossaryThreads = $derived(allRootThreads.filter(isSettledDefinition));
  const rootThreads = $derived(allRootThreads.filter((a) => !isSettledDefinition(a)));
  const repliesByParent = $derived.by(() => {
    const map = new Map<string, AnnotationRecord[]>();
    for (const ann of annotations) {
      if (!ann.parent_id) continue;
      const list = map.get(ann.parent_id) ?? [];
      list.push(ann);
      map.set(ann.parent_id, list);
    }
    return map;
  });

  // Glossary lookup for <term> hover tooltips (from accepted/revised definition annotations + AST definition blocks + global glossary)
  type GlossaryEntry = { term: string; body: string; source: 'definition' | 'accepted' | 'global' };
  let hoveredTerm: { term: string; body: string; source: 'definition' | 'accepted' | 'global'; x: number; y: number } | null =
    $state(null);

  function flattenInlineText(inlines: unknown): string {
    if (!Array.isArray(inlines)) return '';
    return inlines
      .map((item) => {
        if (!item || typeof item !== 'object') return '';
        const node = item as { text?: string; children?: unknown };
        if (typeof node.text === 'string') return node.text;
        return flattenInlineText(node.children);
      })
      .join('');
  }

  function collectAstDefinitions(blocks: unknown, byRef: Map<string, GlossaryEntry>, byTerm: Map<string, GlossaryEntry>) {
    if (!Array.isArray(blocks)) return;
    for (const raw of blocks) {
      if (!raw || typeof raw !== 'object') continue;
      const blk = raw as { type?: string; id?: string; term?: string; meaning?: unknown; children?: unknown };
      if (blk.type === 'definition' && blk.term) {
        const entry: GlossaryEntry = {
          term: blk.term,
          body: flattenInlineText(blk.meaning),
          source: 'definition',
        };
        if (blk.id) byRef.set(blk.id, entry);
        byTerm.set(blk.term.trim().toLowerCase(), entry);
      }
      if (Array.isArray(blk.children)) {
        collectAstDefinitions(blk.children, byRef, byTerm);
      }
    }
  }

  const glossaryLookup = $derived.by(() => {
    const byRef = new Map<string, GlossaryEntry>();
    const byTerm = new Map<string, GlossaryEntry>();
    // Lowest precedence: global glossary terms
    for (const g of globalGlossary) {
      const term = g.term?.trim();
      if (!term) continue;
      const entry: GlossaryEntry = { term, body: g.definition, source: 'global' };
      byRef.set(`global-${g.id}`, entry);
      byTerm.set(term.toLowerCase(), entry);
    }
    collectAstDefinitions(config.initialAst.sections, byRef, byTerm);
    for (const ann of annotations) {
      if (ann.kind !== 'definition' || !ann.term) continue;
      if (ann.status !== 'accepted' && ann.status !== 'revised') continue;
      const entry: GlossaryEntry = {
        term: ann.term,
        body: ann.body,
        source: 'accepted',
      };
      byRef.set(ann.id, entry);
      byTerm.set(ann.term.trim().toLowerCase(), entry);
    }
    return { byRef, byTerm };
  });

  const globalTermSet = $derived(new Set(globalGlossary.map((g) => g.term.trim().toLowerCase())));

  async function promoteToGlobal(annotationId: string) {
    if (!config.onPromoteGlobal) return;
    const res = await config.onPromoteGlobal(annotationId);
    if (res?.ok) {
      showToast(res.proposed ? 'Proposed for the global glossary' : 'Added to global glossary');
    } else {
      showToast(res?.error || 'Could not promote definition', { error: true });
    }
  }

  function resolveGlossaryForEl(termEl: HTMLElement): GlossaryEntry | null {
    const ref = termEl.getAttribute('data-term-ref');
    if (ref && glossaryLookup.byRef.has(ref)) {
      return glossaryLookup.byRef.get(ref) ?? null;
    }
    const label = (termEl.textContent ?? '').replace(/\s+/g, ' ').trim().toLowerCase();
    if (label && glossaryLookup.byTerm.has(label)) {
      return glossaryLookup.byTerm.get(label) ?? null;
    }
    if (ref) {
      const normalizedRef = ref.replace(/^def-/, '').replace(/-/g, ' ').trim().toLowerCase();
      if (normalizedRef && glossaryLookup.byTerm.has(normalizedRef)) {
        return glossaryLookup.byTerm.get(normalizedRef) ?? null;
      }
    }
    // Fallback: resolve newly added live <definition> blocks in the open Y.Doc
    if (editor && !editor.isDestroyed && label) {
      let liveEntry: GlossaryEntry | null = null;
      editor.state.doc.descendants((node) => {
        if (liveEntry) return false;
        if (node.type.name === 'definition') {
          const term = typeof node.attrs?.term === 'string' ? node.attrs.term.trim() : '';
          if (term.toLowerCase() === label || (ref && node.attrs?.id === ref)) {
            liveEntry = {
              term: term || label,
              body: node.textContent.trim(),
              source: 'definition',
            };
            return false;
          }
        }
        return true;
      });
      if (liveEntry) return liveEntry;
    }
    return null;
  }

  function showToast(message: string, opts?: { url?: string; error?: boolean }) {
    if (toastTimer) clearTimeout(toastTimer);
    toast = { message, url: opts?.url, error: opts?.error };
    toastTimer = setTimeout(() => {
      toast = null;
    }, 4500);
  }

  function autoResize(el: HTMLTextAreaElement | undefined) {
    if (!el) return;
    el.style.height = 'auto';
    el.style.height = `${el.scrollHeight}px`;
  }

  function readMetaState(): DocumentMetaState {
    const astMeta = config.initialAst.meta ?? {};
    const m = metaMap;
    return {
      id: (typeof m?.get('id') === 'string' ? (m.get('id') as string) : config.initialAst.id) || config.docId,
      lang: (typeof m?.get('lang') === 'string' ? (m.get('lang') as string) : config.initialAst.lang) || 'en',
      title: docTitle || config.initialAst.title || 'Untitled Document',
      subtitle: docSubtitle.trim() ? docSubtitle : null,
      summary: config.initialAst.summary ?? null,
      authors: Array.isArray(m?.get('authors'))
        ? (m!.get('authors') as string[])
        : (astMeta.authors ?? []),
      tags: Array.isArray(m?.get('tags')) ? (m!.get('tags') as string[]) : (astMeta.tags ?? []),
      status:
        (typeof m?.get('status') === 'string' ? (m.get('status') as string) : astMeta.status) ??
        'draft',
      created:
        (typeof m?.get('created') === 'string' ? (m.get('created') as string) : astMeta.created) ??
        null,
      updated: new Date().toISOString(),
    };
  }

  function readReferences(): Reference[] {
    if (refsArray && refsArray.length > 0) {
      return refsArray.toArray();
    }
    return config.initialAst.references ?? [];
  }

  export function getXml(): string {
    if (!editor) return '';
    return proseMirrorToXml(editor.getJSON(), readMetaState(), readReferences());
  }

  /** The editor always keeps an empty paragraph at the end, which is not an edit. */
  function withoutTrailingBlanks(doc: JSONContent): JSONContent {
    const content = [...(doc.content ?? [])];
    while (content.at(-1)?.type === 'paragraph' && !content.at(-1)?.content?.length) content.pop();
    return { ...doc, content };
  }

  /** Whether the draft still equals `ast`, i.e. nobody edited it since it was started. */
  function draftEquals(ast: DocumentAST): boolean {
    if (!editor) return false;
    const updated = '';
    const meta: DocumentMetaState = {
      id: ast.id || config.docId,
      lang: ast.lang || 'en',
      title: ast.title || 'Untitled Document',
      subtitle: ast.subtitle?.trim() ? ast.subtitle : null,
      summary: null,
      authors: ast.meta?.authors ?? [],
      tags: ast.meta?.tags ?? [],
      status: ast.meta?.status ?? 'draft',
      created: ast.meta?.created ?? null,
      updated,
    };
    try {
      const base = editor.schema.nodeFromJSON(astToProseMirror(ast)).toJSON();
      const current = { ...readMetaState(), summary: null, updated };
      const refs = refsArray?.toArray() ?? [];
      return (
        proseMirrorToXml(withoutTrailingBlanks(base), meta, ast.references ?? []) ===
        proseMirrorToXml(withoutTrailingBlanks(editor.getJSON()), current, refs)
      );
    } catch {
      return false;
    }
  }

  /** Moves an untouched outdated draft to the latest version; asks if it has edits. */
  function resolveStaleDraft() {
    if (!draft.stale || !canEdit || syncStatus !== 'synced' || draftConflict) return;
    if (draft.base_ast && draftEquals(draft.base_ast)) {
      void resetDraft();
    } else {
      draftConflict = 'ask';
    }
  }

  async function resetDraft() {
    if (!config.onResetDraft || resettingDraft) return;
    resettingDraft = true;
    try {
      await config.onResetDraft(draft.revision); // the page reloads
    } catch (err) {
      draftConflict = 'ask';
      showToast(err instanceof Error ? err.message : 'Could not load the new version', { error: true });
    } finally {
      resettingDraft = false;
    }
  }

  export function setPublished(payload: { version: number; draft: DraftState }) {
    const isNew = payload.version > currentVersion;
    currentVersion = payload.version;
    draft = payload.draft;
    if (!draft.stale) {
      draftConflict = null;
    } else if (canEdit) {
      draftConflict = null; // an earlier choice did not cover this version
      resolveStaleDraft();
    } else if (isNew) {
      showToast(`Version ${payload.version} was published`, { url: window.location.pathname });
    }
  }

  export function setAnnotations(list: AnnotationRecord[]) {
    annotations = Array.isArray(list) ? list : [];
    pushAnnotationsToPlugin();
    scheduleLayoutCards();
  }

  export function setGlobalGlossary(list: GlobalGlossaryEntry[]) {
    globalGlossary = Array.isArray(list) ? list : [];
    pushAnnotationsToPlugin();
  }

  function pushAnnotationsToPlugin() {
    if (!editor || editor.isDestroyed) return;
    editor.view.dispatch(
      editor.state.tr.setMeta(commentPluginKey, {
        annotations,
        globalGlossary,
        activeId: activeAnnotationId,
      }),
    );
  }

  function scheduleLayoutCards() {
    if (layoutRaf !== null) cancelAnimationFrame(layoutRaf);
    layoutRaf = requestAnimationFrame(() => {
      layoutRaf = null;
      if (!railEl || !mountEl) return;
      const railRect = railEl.getBoundingClientRect();
      const next: Record<string, number> = {};
      const entries: Array<{ id: string; desiredTop: number; height: number; isComposer?: boolean }> = [];

      if (composerAnchor && composerTop !== null) {
        const compEl = railEl.querySelector('[data-composer-card]') as HTMLElement | null;
        const height = compEl ? compEl.offsetHeight : 185;
        entries.push({
          id: '__composer__',
          desiredTop: Math.max(28, composerTop),
          height,
          isComposer: true,
        });
      }

      for (const thread of rootThreads) {
        const highlight = mountEl.querySelector(
          `[data-annotation-id="${CSS.escape(thread.id)}"]`,
        ) as HTMLElement | null;
        const cardEl = railEl.querySelector(
          `[data-thread-card-id="${CSS.escape(thread.id)}"]`,
        ) as HTMLElement | null;
        const height = cardEl ? cardEl.offsetHeight : 110;
        let desiredTop = 36;
        if (highlight) {
          const rect = highlight.getBoundingClientRect();
          desiredTop = Math.max(28, rect.top - railRect.top);
        }
        entries.push({ id: thread.id, desiredTop, height });
      }

      entries.sort((a, b) => {
        if (a.desiredTop !== b.desiredTop) return a.desiredTop - b.desiredTop;
        if (a.isComposer) return -1;
        if (b.isComposer) return 1;
        return 0;
      });
      let cursor = 28;
      for (const entry of entries) {
        const top = Math.max(cursor, entry.desiredTop);
        if (entry.isComposer) {
          composerTop = top;
        } else {
          next[entry.id] = top;
        }
        cursor = top + entry.height + 10;
      }
      cardOffsets = next;
      railMinHeight = Math.max(160, cursor + 24);
    });
  }

  function seedMetaAndRefsIfEmpty() {
    if (!ydoc || !metaMap || !refsArray) return;
    ydoc.transact(() => {
      if (!metaMap!.has('title')) {
        metaMap!.set('id', config.initialAst.id);
        metaMap!.set('lang', config.initialAst.lang || 'en');
        metaMap!.set('title', config.initialAst.title || '');
        metaMap!.set('subtitle', config.initialAst.subtitle ?? '');
        metaMap!.set('authors', config.initialAst.meta?.authors ?? []);
        metaMap!.set('tags', config.initialAst.meta?.tags ?? []);
        metaMap!.set('status', config.initialAst.meta?.status ?? 'draft');
        if (config.initialAst.meta?.created) {
          metaMap!.set('created', config.initialAst.meta.created);
        }
      }
      if (refsArray!.length === 0 && (config.initialAst.references?.length ?? 0) > 0) {
        refsArray!.push(config.initialAst.references!);
      }
    }, 'alexandria-seed');
  }

  function isDocEffectivelyEmpty(fragment: Y.XmlFragment): boolean {
    if (fragment.length === 0) return true;
    if (fragment.length === 1 && !metaMap?.has('title')) {
      const first = fragment.get(0);
      if (first instanceof Y.XmlElement && first.nodeName === 'paragraph' && first.length === 0) {
        return true;
      }
    }
    return false;
  }

  function seedContentIfEmpty() {
    if (!editor || !ydoc || editor.isDestroyed) return;
    const fragment = ydoc.getXmlFragment('content');
    if (isDocEffectivelyEmpty(fragment)) {
      if (!canEdit && syncStatus === 'synced') {
        // Server Y.Doc hasn't been seeded by an editor yet — disconnect the
        // read-only sync provider and render the immutable published AST locally
        // so viewers never see a blank document (and never emit forbidden frames).
        phoenixProvider?.destroy();
        phoenixProvider = null;
        phoenixSocket?.disconnect();
        phoenixSocket = null;
        syncStatus = 'local';
      }
      const pmDoc = astToProseMirror(config.initialAst);
      editor.commands.setContent(pmDoc, { emitUpdate: false });
      seedMetaAndRefsIfEmpty();
      syncTitleFromMap();
      scheduleLayoutCards();
    } else {
      syncTitleFromMap();
    }
  }

  function syncTitleFromMap() {
    if (!metaMap) return;
    const nextTitle =
      typeof metaMap.get('title') === 'string'
        ? (metaMap.get('title') as string)
        : (config.initialAst.title || '');
    const nextSub =
      typeof metaMap.get('subtitle') === 'string'
        ? (metaMap.get('subtitle') as string)
        : (config.initialAst.subtitle ?? '');
    if (document.activeElement !== titleEl) {
      docTitle = nextTitle;
    }
    if (document.activeElement !== subtitleEl) {
      docSubtitle = nextSub;
    }
    void tick().then(() => {
      autoResize(titleEl);
      autoResize(subtitleEl);
    });
  }

  function handleTitleInput(e: Event) {
    if (!canEdit || !metaMap) return;
    const val = (e.currentTarget as HTMLTextAreaElement).value;
    docTitle = val;
    metaMap.set('title', val);
    autoResize(titleEl);
  }

  function handleSubtitleInput(e: Event) {
    if (!canEdit || !metaMap) return;
    const val = (e.currentTarget as HTMLTextAreaElement).value;
    docSubtitle = val;
    metaMap.set('subtitle', val);
    autoResize(subtitleEl);
  }

  function updateToolbarState(ed: Editor) {
    isBold = ed.isActive('bold');
    isItalic = ed.isActive('italic');
    isCode = ed.isActive('code');
    isLink = ed.isActive('link');
    canUndo = ed.can().undo();
    canRedo = ed.can().redo();
  }

  function openLinkEditor() {
    if (!editor || !canEdit) return;
    const prev = editor.getAttributes('link')?.href;
    linkUrl = typeof prev === 'string' ? prev : '';
    showLinkInput = true;
  }

  function applyLink() {
    if (!editor || !canEdit) return;
    const trimmed = linkUrl.trim();
    if (!trimmed) {
      editor.chain().focus().extendMarkRange('link').unsetLink().run();
    } else if (isSafeHref(trimmed)) {
      editor.chain().focus().extendMarkRange('link').setLink({ href: trimmed }).run();
    } else {
      showToast('Use https://, http://, mailto:, or a relative link.', { error: true });
    }
    showLinkInput = false;
  }

  function startCommentFromSelection() {
    if (!editor || !ydoc || !canComment) return;
    const { from, to } = editor.state.selection;
    if (to <= from) return;
    let desiredTop = 28;
    if (railEl) {
      const railRect = railEl.getBoundingClientRect();
      try {
        const coords = editor.view.coordsAtPos(from);
        desiredTop = Math.max(28, coords.top - railRect.top - 8);
      } catch {
        desiredTop = 28;
      }
    }
    railTab = 'comments';
    composerAnchor = captureAnchorFromSelection(editor, ydoc);
    composerTop = desiredTop;
    composerKind = 'comment';
    composerTerm = composerAnchor.anchor_quote.trim().slice(0, 120);
    composerBody = '';
    composerSaveGlobal = false;
    activeAnnotationId = null;
    pushAnnotationsToPlugin();
    void tick().then(() => {
      scheduleLayoutCards();
      composerTextareaEl?.focus({ preventScroll: true });
    });
  }

  async function submitComposer() {
    if (!composerAnchor || !composerBody.trim() || !config.onCreateAnnotation) {
      composerAnchor = null;
      composerTop = null;
      return;
    }
    composerSubmitting = true;
    try {
      const created = await config.onCreateAnnotation({
        node_id: composerAnchor.node_id,
        kind: composerKind,
        term: composerKind === 'definition' ? composerTerm.trim() : null,
        body: composerBody.trim(),
        anchor_quote: composerAnchor.anchor_quote,
        prefix: composerAnchor.prefix,
        suffix: composerAnchor.suffix,
        rel_start: composerAnchor.rel_start,
        rel_end: composerAnchor.rel_end,
        save_global: composerKind === 'definition' && canEdit && composerSaveGlobal,
      });
      let toastMsg = 'Comment added';
      if (created && typeof created === 'object' && 'id' in created) {
        const rec = created as AnnotationRecord;
        annotations = [...annotations.filter((a) => a.id !== rec.id), rec];
        activeAnnotationId = isSettledDefinition(rec) ? null : rec.id;
        pushAnnotationsToPlugin();
        if (rec.kind === 'definition') {
          toastMsg = rec.status === 'accepted' ? 'Definition added to glossary' : 'Definition proposed';
        } else if (rec.kind === 'revision') {
          toastMsg = rec.status === 'accepted' ? 'Revision added' : 'Revision proposed';
        }
      }
      composerAnchor = null;
      composerTop = null;
      composerExpanded = false;
      composerTerm = '';
      composerBody = '';
      showToast(toastMsg);
      scheduleLayoutCards();
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Failed to create comment', { error: true });
    } finally {
      composerSubmitting = false;
    }
  }

  async function reviewThread(id: string, status: string, extra?: Record<string, unknown>) {
    if (!config.onReviewAnnotation) return;
    try {
      await config.onReviewAnnotation(id, status, extra);
      annotations = annotations.map((a) => (a.id === id ? { ...a, status } : a));
      pushAnnotationsToPlugin();
      scheduleLayoutCards();
      if (extra?.promote_global) {
        showToast('Accepted & saved to global glossary');
      }
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Review action failed', { error: true });
    }
  }

  async function submitReply(parent: AnnotationRecord) {
    if (!replyBody.trim() || !config.onReplyAnnotation) return;
    try {
      const created = await config.onReplyAnnotation(parent.id, parent.node_id, replyBody.trim());
      if (created && typeof created === 'object' && 'id' in created) {
        const rec = created as AnnotationRecord;
        annotations = [...annotations, rec];
      }
      replyBody = '';
      replyOpenFor = null;
      replyExpanded = false;
      scheduleLayoutCards();
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Failed to post reply', { error: true });
    }
  }

  async function deleteThread(id: string) {
    if (!config.onDeleteAnnotation) return;
    try {
      await config.onDeleteAnnotation(id);
      annotations = annotations.filter((a) => a.id !== id && a.parent_id !== id);
      if (activeAnnotationId === id) activeAnnotationId = null;
      pushAnnotationsToPlugin();
      scheduleLayoutCards();
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Failed to delete comment', { error: true });
    }
  }

  async function handlePublish() {
    if (!canEdit || !config.onPublish || publishing) return;
    if (draftConflict === 'ask') {
      showToast('Choose above whether to keep the draft first.', { error: true });
      return;
    }
    publishing = true;
    try {
      const xml = getXml();
      const result = await config.onPublish(xml, draftConflict === 'keep');
      currentVersion = result.version;
      showToast(`Published v${result.version}`, { url: result.url });
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Publish failed', { error: true });
    } finally {
      publishing = false;
    }
  }

  function selectThread(id: string) {
    // Allow users to highlight & copy text inside comment/agent replies without collapsing the card.
    const sel = typeof window !== 'undefined' ? window.getSelection() : null;
    if (sel && !sel.isCollapsed && sel.toString().trim().length > 0) {
      return;
    }
    activeAnnotationId = activeAnnotationId === id ? null : id;
    if (activeAnnotationId !== id) {
      replyOpenFor = null;
    }
    pushAnnotationsToPlugin();
    if (activeAnnotationId && mountEl) {
      const el = mountEl.querySelector(`[data-annotation-id="${CSS.escape(activeAnnotationId)}"]`);
      el?.scrollIntoView({ block: 'center', behavior: 'smooth' });
    }
    void tick().then(() => {
      scheduleLayoutCards();
      requestAnimationFrame(() => scheduleLayoutCards());
    });
  }

  function refreshCollaborators() {
    if (!awareness) return;
    const states = Array.from(awareness.getStates().entries());
    const list: CollaboratorPresence[] = [];
    for (const [clientId, state] of states) {
      const user = (state as { user?: { id?: string; name?: string; color?: string; role?: string } })?.user;
      if (!user?.name) continue;
      list.push({
        clientId,
        id: user.id,
        name: user.name,
        color: user.color ?? pickUserColor(String(clientId)),
        role: user.role,
      });
    }
    collaborators = list;
  }

  function createDragHandleEl(): HTMLElement {
    const el = document.createElement('div');
    el.className = 'ax-drag-handle';
    el.setAttribute('aria-label', 'Drag block to reorder');
    el.title = 'Drag to reorder';
    el.textContent = '⋮⋮';
    return el;
  }

  function userInitials(name: string): string {
    return name
      .split(/\s+/)
      .filter(Boolean)
      .slice(0, 2)
      .map((part) => part[0]?.toUpperCase() ?? '')
      .join('');
  }

  onMount(() => {
    docTitle = config.initialAst.title || '';
    docSubtitle = config.initialAst.subtitle ?? '';
    currentVersion = config.version ?? 1;
    draft = config.draft ?? draft;
    annotations = Array.isArray(config.annotations) ? [...config.annotations] : [];
    globalGlossary = Array.isArray(config.globalGlossary) ? [...config.globalGlossary] : [];

    ydoc = new Y.Doc();
    metaMap = ydoc.getMap<unknown>('meta');
    refsArray = ydoc.getArray<Reference>('references');
    awareness = new Awareness(ydoc);
    awareness.setLocalStateField('user', {
      id: config.user.id,
      name: config.user.name,
      color: userColor,
      role: config.role,
    });
    awareness.on('change', refreshCollaborators);
    refreshCollaborators();

    metaMap.observe(() => {
      syncTitleFromMap();
    });

    // Optional live sync via y-phoenix-channel (graceful standalone fallback!)
    // Extensions subscribe to their provider, so the offline stand-in needs `on` and `off` too.
    let providerForCaret: Pick<PhoenixChannelProvider, 'awareness' | 'on' | 'off'> = {
      awareness,
      on: () => {},
      off: () => {},
    };
    // Readers get the published version rather than a draft that lags behind it.
    const shouldTrySocket =
      Boolean(config.socketToken || config.socketUrl) && !(draft.stale && !canEdit);
    if (shouldTrySocket) {
      syncStatus = 'syncing';
      try {
        const socketUrl = config.socketUrl ?? '/collab';
        const params: Record<string, string> = {};
        if (config.socketToken) {
          params.token = config.socketToken;
        }
        const csrfToken =
          config.csrfToken ??
          document.querySelector("meta[name='csrf-token']")?.getAttribute('content') ??
          '';
        if (csrfToken) {
          params._csrf_token = csrfToken;
        }
        phoenixSocket = new Socket(socketUrl, {
          params,
          reconnectAfterMs: (tries: number) => Math.min(10000, [1000, 2000, 5000][tries - 1] ?? 10000),
        });
        phoenixSocket.connect();

        phoenixProvider = new PhoenixChannelProvider(
          phoenixSocket,
          draft.revision > 0
            ? `doc:${config.docId}@${draft.revision}:collab`
            : `doc:${config.docId}:collab`,
          ydoc,
          {
            awareness,
            disableBc: false,
          },
        );
        providerForCaret = phoenixProvider;

        phoenixProvider.on('sync', (isSynced: boolean) => {
          if (isSynced) {
            syncStatus = 'synced';
            if (seedTimer) {
              clearTimeout(seedTimer);
              seedTimer = null;
            }
            seedContentIfEmpty();
            resolveStaleDraft();
          }
        });
        phoenixProvider.on('status', ({ status }: { status: string }) => {
          if (status === 'disconnected') {
            syncStatus = 'local';
            seedContentIfEmpty();
          } else if (status === 'connecting' && syncStatus !== 'synced') {
            syncStatus = 'syncing';
          }
        });

        // Graceful fallback if collab socket isn't live yet (e.g. Phase 1 standalone)
        seedTimer = setTimeout(() => {
          if (syncStatus !== 'synced') {
            syncStatus = 'local';
            seedContentIfEmpty();
          }
        }, 1200);
      } catch {
        syncStatus = 'local';
        seedContentIfEmpty();
      }
    } else {
      syncStatus = 'local';
    }

    const extensions = [
      StarterKit.configure({
        undoRedo: false,
        codeBlock: false,
        blockquote: false,
        heading: { levels: [2, 3, 4] },
        link: {
          openOnClick: false,
          autolink: true,
          validate: (href) => isSafeHref(href),
          HTMLAttributes: {
            rel: 'noopener noreferrer nofollow',
          },
        },
      }),
      CiteMark,
      InlineMathMark,
      TermMark,
      AlexandriaBlockquote,
      CalloutNode,
      DefinitionNode,
      ComparisonNode,
      ComparisonPlainNode,
      ComparisonTechnicalNode,
      MermaidFigureNode.configure({ pubId: config.pubId }),
      ChartNode,
      MathBlockNode,
      AlexandriaTable.configure({ resizable: false }),
      AlexandriaTableRow,
      AlexandriaTableHeader,
      AlexandriaTableCell,
      createCodeBlockExtension(),
      createUniqueIdExtension(),
      Collaboration.configure({
        document: ydoc,
        field: 'content',
      }),
      CollaborationCaret.configure({
        provider: providerForCaret,
        user: {
          id: config.user.id,
          name: config.user.name,
          color: userColor,
          role: config.role,
        },
      }),
      SlashCommand,
      CommentsExtension.configure({
        initialAnnotations: annotations,
        initialGlobalGlossary: globalGlossary,
        onSelectAnnotation: (id) => {
          activeAnnotationId = id;
          pushAnnotationsToPlugin();
          scheduleLayoutCards();
        },
      }),
    ];

    if (bubbleMenuEl && (canEdit || canComment)) {
      extensions.push(
        BubbleMenu.configure({
          element: bubbleMenuEl,
          updateDelay: 80,
          shouldShow: ({ state, from, to }) => {
            if (to <= from) return false;
            if (state.selection.empty) return false;
            return canEdit || canComment;
          },
          options: {
            placement: 'top',
            offset: 8,
            flip: true,
            shift: { padding: 10 },
          },
        }),
      );
    }

    if (canEdit) {
      extensions.push(
        DragHandle.configure({
          render: createDragHandleEl,
          computePositionConfig: {
            placement: 'left-start',
          },
        }),
      );
    }

    editor = new Editor({
      element: mountEl,
      editable: canEdit,
      extensions,
      onCreate: () => {
        if (!shouldTrySocket) {
          seedContentIfEmpty();
        }
        void tick().then(() => {
          autoResize(titleEl);
          autoResize(subtitleEl);
          scheduleLayoutCards();
        });
      },
      onSelectionUpdate: ({ editor: ed }) => {
        updateToolbarState(ed);
        if (showLinkInput && ed.state.selection.empty) {
          showLinkInput = false;
        }
      },
      onTransaction: ({ editor: ed }) => {
        updateToolbarState(ed);
        scheduleLayoutCards();
      },
    });

    const onResize = () => scheduleLayoutCards();
    const onTermOver = (e: MouseEvent) => {
      const target = e.target as HTMLElement | null;
      const termEl = target?.closest?.('.editor-term') as HTMLElement | null;
      if (!termEl) return;
      const entry = resolveGlossaryForEl(termEl);
      if (!entry) return;
      const rect = termEl.getBoundingClientRect();
      hoveredTerm = {
        ...entry,
        x: Math.max(16, Math.min(window.innerWidth - 316, rect.left + rect.width / 2 - 150)),
        y: Math.max(16, rect.top - 10),
      };
    };
    const onTermOut = (e: MouseEvent) => {
      const target = e.target as HTMLElement | null;
      if (target?.closest?.('.editor-term')) {
        hoveredTerm = null;
      }
    };
    const onScroll = () => {
      if (hoveredTerm) hoveredTerm = null;
    };
    const themeApi = (window as unknown as { AlexandriaTheme?: { get: () => 'system' | 'light' | 'dark' } }).AlexandriaTheme;
    if (themeApi) themeMode = themeApi.get();
    const onThemeChange = (e: Event) => {
      const detail = (e as CustomEvent<'system' | 'light' | 'dark'>).detail;
      if (detail === 'system' || detail === 'light' || detail === 'dark') {
        themeMode = detail;
      }
    };
    const onPickImage = () => {
      if (!canEdit) return;
      if (!config.onUploadImage) {
        showToast('Publish v1 first to upload images.', { error: true });
        return;
      }
      imageInputEl?.click();
    };
    const onPaste = (e: ClipboardEvent) => {
      if (!canEdit) return;
      const items = Array.from(e.clipboardData?.items ?? []);
      const imgItem = items.find((i) => i.kind === 'file' && i.type.startsWith('image/'));
      const file = imgItem?.getAsFile();
      if (file) {
        e.preventDefault();
        void uploadAndInsertImage(file);
      }
    };
    const onDrop = (e: DragEvent) => {
      if (!canEdit) return;
      const files = Array.from(e.dataTransfer?.files ?? []);
      const imgFile = files.find(
        (f) =>
          f.type.startsWith('image/') ||
          f.name.toLowerCase().endsWith('.excalidraw') ||
          f.name.toLowerCase().endsWith('.svg'),
      );
      if (imgFile) {
        e.preventDefault();
        void uploadAndInsertImage(imgFile);
      }
    };
    const onDragOver = (e: DragEvent) => {
      if (!canEdit) return;
      if (Array.from(e.dataTransfer?.items ?? []).some((i) => i.type.startsWith('image/'))) {
        e.preventDefault();
      }
    };
    window.addEventListener('alexandria-pick-image', onPickImage);
    window.addEventListener('alexandria-theme-change', onThemeChange);
    window.addEventListener('resize', onResize);
    window.addEventListener('scroll', onScroll, { passive: true });
    mountEl?.addEventListener('mouseover', onTermOver);
    mountEl?.addEventListener('mouseout', onTermOut);
    mountEl?.addEventListener('paste', onPaste);
    mountEl?.addEventListener('drop', onDrop);
    mountEl?.addEventListener('dragover', onDragOver);
    return () => {
      window.removeEventListener('alexandria-pick-image', onPickImage);
      window.removeEventListener('alexandria-theme-change', onThemeChange);
      window.removeEventListener('resize', onResize);
      window.removeEventListener('scroll', onScroll);
      mountEl?.removeEventListener('mouseover', onTermOver);
      mountEl?.removeEventListener('mouseout', onTermOut);
      mountEl?.removeEventListener('paste', onPaste);
      mountEl?.removeEventListener('drop', onDrop);
      mountEl?.removeEventListener('dragover', onDragOver);
    };
  });

  onDestroy(() => {
    if (seedTimer) clearTimeout(seedTimer);
    if (toastTimer) clearTimeout(toastTimer);
    if (layoutRaf !== null) cancelAnimationFrame(layoutRaf);
    phoenixProvider?.destroy();
    phoenixSocket?.disconnect();
    editor?.destroy();
    ydoc?.destroy();
    editor = null;
    ydoc = null;
  });
</script>

<div class="ax-editor-root" data-role={config.role}>
  <!-- Single Calm Top Bar -->
  <header class="ax-topbar">
    <div class="ax-topbar-left">
      {#if config.backUrl}
        <a class="ax-topbar-link" href={config.backUrl}>← Library</a>
      {/if}
      <span
        class={[
          'ax-status-pill',
          syncStatus === 'synced' && 'is-synced',
          syncStatus === 'syncing' && 'is-syncing',
          syncStatus === 'local' && 'is-local',
        ]}
        aria-live="polite"
      >
        <span class="ax-status-dot"></span>
        {#if syncStatus === 'synced'}
          Saved
        {:else if syncStatus === 'syncing'}
          Syncing…
        {:else}
          Local draft
        {/if}
      </span>
      <span class="ax-role-chip">{config.role}</span>
    </div>

    <div class="ax-topbar-right">
      {#if collaborators.length > 0}
        <div class="ax-avatars" aria-label="Active collaborators">
          {#each collaborators.slice(0, 5) as person (person.clientId)}
            <span
              class="ax-avatar"
              style="background: {person.color}"
              title="{person.name}{person.role ? ` (${person.role})` : ''}"
            >
              {userInitials(person.name)}
            </span>
          {/each}
        </div>
      {/if}

      {#if canEdit}
        <button
          type="button"
          class="ax-icon-btn"
          title="Undo (Cmd/Ctrl+Z)"
          aria-label="Undo"
          disabled={!canUndo}
          onclick={() => editor?.chain().focus().undo().run()}
        >
          ↶
        </button>
        <button
          type="button"
          class="ax-icon-btn"
          title="Redo (Cmd/Ctrl+Shift+Z)"
          aria-label="Redo"
          disabled={!canRedo}
          onclick={() => editor?.chain().focus().redo().run()}
        >
          ↷
        </button>
      {/if}

      {#if canEdit && config.onPublish}
        <button
          type="button"
          class="ax-publish-btn"
          disabled={publishing}
          onclick={handlePublish}
        >
          {publishing ? 'Publishing…' : `Publish v${currentVersion + 1}`}
        </button>
      {/if}

      {#if config.manageUrl}
        <a class="ax-topbar-link" href={config.manageUrl}>Manage →</a>
      {/if}

      <button
        type="button"
        class="ax-icon-btn ax-theme-btn"
        title="Theme: {THEME_LABELS[themeMode]} (click to switch)"
        aria-label="Theme: {THEME_LABELS[themeMode]}"
        onclick={cycleTheme}
      >
        {THEME_ICONS[themeMode]}
      </button>
    </div>
  </header>

  {#if draftConflict === 'ask'}
    <div class="ax-draft-notice" role="alert">
      <p>
        <strong>Version {currentVersion} was published outside this draft.</strong>
        The draft has changes of its own, so you need to pick one. Publishing the draft replaces
        what version {currentVersion} changed.
      </p>
      <div class="ax-draft-notice-actions">
        <a href={`/documents/${encodeURIComponent(config.pubId)}/v/${currentVersion}`} target="_blank" rel="noopener">
          View version {currentVersion}
        </a>
        <button type="button" class="ax-mini-btn" onclick={() => (draftConflict = 'keep')}>
          Keep the draft
        </button>
        <button type="button" class="ax-mini-btn" disabled={resettingDraft} onclick={resetDraft}>
          Discard the draft and load version {currentVersion}
        </button>
      </div>
    </div>
  {/if}

  <!-- Floating Bubble Menu (hidden until TipTap positions it on text selection) -->
  <div
    class="ax-bubble-menu"
    bind:this={bubbleMenuEl}
    style="visibility: hidden;"
    role="toolbar"
    aria-label="Text formatting and comment"
  >
    {#if showLinkInput && canEdit}
      <form
        class="ax-link-popover"
        onsubmit={(e) => {
          e.preventDefault();
          applyLink();
        }}
      >
        <input
          type="url"
          class="ax-link-input"
          placeholder="https://…"
          bind:value={linkUrl}
          aria-label="Link URL"
        />
        <button type="submit" class="ax-bubble-btn is-active">Apply</button>
        <button type="button" class="ax-bubble-btn" onclick={() => (showLinkInput = false)}>
          ✕
        </button>
      </form>
    {:else}
      {#if canEdit}
        <button
          type="button"
          class={['ax-bubble-btn', isBold && 'is-active']}
          title="Bold"
          onclick={() => editor?.chain().focus().toggleBold().run()}
        >
          <strong>B</strong>
        </button>
        <button
          type="button"
          class={['ax-bubble-btn', isItalic && 'is-active']}
          title="Italic"
          onclick={() => editor?.chain().focus().toggleItalic().run()}
        >
          <em>I</em>
        </button>
        <button
          type="button"
          class={['ax-bubble-btn', isCode && 'is-active']}
          title="Inline code"
          onclick={() => editor?.chain().focus().toggleCode().run()}
        >
          <code>&lt;/&gt;</code>
        </button>
        <button
          type="button"
          class={['ax-bubble-btn', isLink && 'is-active']}
          title="Link"
          onclick={openLinkEditor}
        >
          Link
        </button>
        <span class="ax-bubble-divider"></span>
      {/if}
      {#if canComment}
        <button
          type="button"
          class="ax-bubble-btn ax-bubble-comment"
          title="Add comment on selection"
          onclick={startCommentFromSelection}
        >
          💬 Comment
        </button>
        <button
          type="button"
          class="ax-bubble-btn"
          title="Ask @agent to edit or explain this selection"
          onclick={() => startAgentRequestFromSelection('Revise this passage: ')}
        >
          @agent
        </button>
        <button
          type="button"
          class="ax-bubble-btn"
          title="Ask @agent to simplify into plain English"
          onclick={() => startAgentRequestFromSelection('Simplify this passage into plain English')}
        >
          Simplify
        </button>
        <button
          type="button"
          class="ax-bubble-btn"
          title="Ask @agent to tighten and polish this selection"
          onclick={() => startAgentRequestFromSelection('Tighten and polish this passage for clarity')}
        >
          Polish
        </button>
      {/if}
    {/if}
  </div>

  <!-- Main Workspace: Editorial Paper Canvas + Right Margin Comment Rail -->
  <main class={['ax-workspace', !canComment && rootThreads.length === 0 && 'no-rail']}>
    <article class="ax-canvas-column">
      <div class="ax-doc-header">
        <textarea
          bind:this={titleEl}
          class="ax-doc-title-input"
          rows="1"
          placeholder="Untitled Document"
          value={docTitle}
          readonly={!canEdit}
          aria-label="Document title"
          oninput={handleTitleInput}
          onkeydown={(e) => {
            if (e.key === 'Enter') {
              e.preventDefault();
              subtitleEl?.focus();
            }
          }}
        ></textarea>
        <textarea
          bind:this={subtitleEl}
          class="ax-doc-subtitle-input"
          rows="1"
          placeholder={canEdit ? 'Add a subtitle…' : ''}
          value={docSubtitle}
          readonly={!canEdit}
          aria-label="Document subtitle"
          oninput={handleSubtitleInput}
          onkeydown={(e) => {
            if (e.key === 'Enter') {
              e.preventDefault();
              editor?.commands.focus('start');
            }
          }}
        ></textarea>
      </div>

      <div class="ax-editor-mount" bind:this={mountEl}></div>
      <input
        bind:this={imageInputEl}
        type="file"
        accept="image/png,image/jpeg,image/webp,image/gif,image/svg+xml,.svg,.excalidraw"
        hidden
        onchange={(e) => {
          const input = e.currentTarget as HTMLInputElement;
          const file = input.files?.[0];
          input.value = '';
          if (file) void uploadAndInsertImage(file);
        }}
      />
    </article>

    {#if canComment || allRootThreads.length > 0}
      <aside
        class="ax-margin-rail"
        bind:this={railEl}
        style={railTab === 'comments' ? `min-height: ${railMinHeight}px;` : ''}
        aria-label={railTab === 'glossary' ? 'Glossary' : 'Comments'}
      >
        <div class="ax-rail-header">
          <div class="ax-rail-tabs" role="tablist" aria-label="Sidebar view">
            <button
              type="button"
              role="tab"
              aria-selected={railTab === 'comments'}
              class={['ax-rail-tab', railTab === 'comments' && 'is-active']}
              onclick={() => (railTab = 'comments')}
            >
              Comments ({rootThreads.length})
            </button>
            {#if glossaryThreads.length > 0}
              <button
                type="button"
                role="tab"
                aria-selected={railTab === 'glossary'}
                class={['ax-rail-tab', railTab === 'glossary' && 'is-active']}
                onclick={() => (railTab = 'glossary')}
              >
                Glossary ({glossaryThreads.length})
              </button>
            {/if}
            <button
              type="button"
              role="tab"
              aria-selected={railTab === 'outline'}
              class={['ax-rail-tab', railTab === 'outline' && 'is-active']}
              onclick={() => {
                refreshOutline();
                railTab = 'outline';
              }}
            >
              Outline
            </button>
          </div>
        </div>

        {#if railTab === 'outline'}
          <nav class="ax-outline-list" aria-label="Document outline" style="display:flex;flex-direction:column;gap:0.25rem;padding:0.25rem 0;">
            {#if outlineItems.length === 0}
              <div class="ax-empty-rail">Add H2/H3 headings to build a live outline.</div>
            {:else}
              {#each outlineItems as item (item.id)}
                <button
                  type="button"
                  class="ax-mini-btn"
                  style={`text-align:left;justify-content:flex-start;padding-left:${item.level >= 3 ? '1.15' : '0.5'}rem;font-size:${item.level >= 3 ? '0.78' : '0.84'}rem;`}
                  onclick={() => jumpToHeading(item.pos)}
                >
                  {item.text}
                </button>
              {/each}
            {/if}
          </nav>
        {:else if railTab === 'glossary'}
          <div class="ax-glossary-list">
            {#each glossaryThreads as defItem (defItem.id)}
              {@const isGlobal = defItem.term ? globalTermSet.has(defItem.term.trim().toLowerCase()) : false}
              <div class="ax-glossary-card">
                <div class="ax-comment-card-head">
                  <span class="ax-comment-term" style="margin: 0;">{defItem.term || 'Term'}</span>
                  <span class="ax-comment-status is-accepted">{isGlobal ? 'global' : 'defined'}</span>
                </div>
                <p class="ax-comment-body">{defItem.body}</p>
                <div class="ax-comment-actions">
                  {#if config.onPromoteGlobal && !isGlobal && config.user.id !== 'anon'}
                    <button
                      type="button"
                      class="ax-mini-btn"
                      onclick={() => promoteToGlobal(defItem.id)}
                    >
                      Make global
                    </button>
                  {/if}
                  {#if canEdit && config.onDeleteAnnotation}
                    <button
                      type="button"
                      class="ax-mini-btn is-danger"
                      onclick={() => deleteThread(defItem.id)}
                    >
                      Remove
                    </button>
                  {/if}
                </div>
              </div>
            {/each}
            {#if globalGlossary.length > 0}
              <div style="margin-top:0.5rem;padding-top:0.65rem;border-top:1px solid var(--ax-border,#e2e8f0);">
                <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:0.45rem;">
                  <span style="font-size:0.72rem;font-weight:600;text-transform:uppercase;letter-spacing:0.05em;color:var(--ax-muted,#64748b);">
                    Global glossary ({globalGlossary.length})
                  </span>
                  <a href="/glossary" style="font-size:0.74rem;color:var(--ax-accent,#1d4ed8);text-decoration:none;">Manage →</a>
                </div>
                {#each globalGlossary as g (g.id)}
                  <div class="ax-glossary-card" style="opacity:0.92;">
                    <div class="ax-comment-card-head">
                      <span class="ax-comment-term" style="margin: 0;">{g.term}</span>
                      <span class="ax-comment-status">global</span>
                    </div>
                    <p class="ax-comment-body">{g.definition}</p>
                  </div>
                {/each}
              </div>
            {:else}
              <div style="margin-top:0.5rem;text-align:right;">
                <a href="/glossary" style="font-size:0.74rem;color:var(--ax-accent,#1d4ed8);text-decoration:none;">Global glossary →</a>
              </div>
            {/if}
          </div>
        {:else}

        {#if composerAnchor && !composerExpanded}
          <div
            class="ax-comment-card is-active"
            data-composer-card
            style={composerTop !== null ? `position: absolute; left: 0; right: 0; top: ${composerTop}px; z-index: 5;` : ''}
          >
            <div class="ax-comment-card-head">
              <span class="ax-comment-author">{config.user.name}</span>
              <span class="ax-comment-head-right">
                <select class="ax-kind-select" bind:value={composerKind} aria-label="Annotation kind">
                  <option value="comment">Comment</option>
                  <option value="revision">Revision</option>
                  <option value="definition">Definition</option>
                </select>
                <button
                  type="button"
                  class="ax-expand-btn"
                  title="Expand editor"
                  aria-label="Expand composer"
                  onclick={() => {
                    composerExpanded = true;
                    void tick().then(() => composerTextareaEl?.focus());
                  }}
                >⤢</button>
              </span>
            </div>
            {#if composerAnchor.anchor_quote}
              <blockquote class="ax-comment-quote">“{composerAnchor.anchor_quote}”</blockquote>
            {/if}
            {#if composerKind === 'definition'}
              <input
                type="text"
                class="ax-term-input"
                placeholder="Term to define…"
                bind:value={composerTerm}
                aria-label="Definition term"
              />
              {#if canEdit}
                <label style="display:flex;align-items:center;gap:0.4rem;font-size:0.78rem;color:var(--ax-muted,#64748b);margin:0.15rem 0 0.35rem;cursor:pointer;">
                  <input type="checkbox" bind:checked={composerSaveGlobal} />
                  Also save globally
                </label>
              {/if}
            {/if}
            <textarea
              bind:this={composerTextareaEl}
              class="ax-composer-textarea"
              placeholder={composerKind === 'definition' ? 'Write the definition…' : 'Write feedback or a suggested edit…'}
              bind:value={composerBody}
              aria-label="Comment text"
              onkeydown={(e) => {
                if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
                  e.preventDefault();
                  void submitComposer();
                }
              }}
            ></textarea>
            <div class="ax-comment-actions">
              <button
                type="button"
                class="ax-mini-btn is-primary"
                disabled={composerSubmitting || !composerBody.trim() || (composerKind === 'definition' && !composerTerm.trim())}
                onclick={submitComposer}
              >
                {composerSubmitting
                  ? 'Posting…'
                  : composerKind === 'definition'
                    ? 'Propose definition'
                    : composerKind === 'revision'
                      ? 'Propose revision'
                      : 'Comment'}
              </button>
              <button
                type="button"
                class="ax-mini-btn"
                onclick={() => {
                  composerAnchor = null;
                  composerTop = null;
                  composerExpanded = false;
                  composerTerm = '';
                  composerBody = '';
                }}
              >
                Cancel
              </button>
            </div>
          </div>
        {/if}

        {#if rootThreads.length === 0 && !composerAnchor}
          <div class="ax-empty-rail">
            Select any phrase to start a threaded comment or revision.
          </div>
        {/if}

        {#each rootThreads as thread (thread.id)}
          {@const isExpanded = activeAnnotationId === thread.id || replyOpenFor === thread.id}
          {@const threadReplies = repliesByParent.get(thread.id) ?? []}
          <div
            class={['ax-comment-card', isExpanded && 'is-active is-expanded', !isExpanded && 'is-collapsed']}
            data-thread-card-id={thread.id}
            style={cardOffsets[thread.id] ? `position: absolute; left: 0; right: 0; top: ${cardOffsets[thread.id]}px;${isExpanded ? ' z-index: 6;' : ''}` : ''}
            onclick={() => selectThread(thread.id)}
            role="button"
            tabindex="0"
            aria-expanded={isExpanded}
            onkeydown={(e) => {
              if (e.key === 'Enter' || e.key === ' ') {
                e.preventDefault();
                selectThread(thread.id);
              }
            }}
          >
            <div class="ax-comment-card-head">
              <span class="ax-comment-author">
                {thread.author_label ?? thread.origin_label ?? 'Reviewer'}
              </span>
              <span class="ax-comment-head-right">
                {#if thread.kind === 'comment'}
                  {#if thread.status === 'accepted'}
                    <span class="ax-comment-status is-accepted">resolved</span>
                  {/if}
                {:else}
                  <span class="ax-comment-status is-{thread.status || 'open'}">
                    {thread.status || 'open'}
                  </span>
                {/if}
                <span class="ax-comment-chevron" aria-hidden="true">{isExpanded ? '▾' : '▸'}</span>
              </span>
            </div>

            {#if thread.kind === 'definition' && thread.term}
              <div class="ax-comment-term">{thread.term}</div>
            {/if}

            {#if thread.anchor_quote}
              <blockquote class="ax-comment-quote">“{thread.anchor_quote}”</blockquote>
            {/if}

            <p class="ax-comment-body">{thread.body}</p>

            {#if !isExpanded && threadReplies.length > 0}
              <div class="ax-comment-meta-hint">
                {threadReplies.length} {threadReplies.length === 1 ? 'reply' : 'replies'}
              </div>
            {/if}

            {#if isExpanded}
              {#if threadReplies.length > 0}
                <div
                  class="ax-comment-replies"
                  role="presentation"
                  onclick={(e) => e.stopPropagation()}
                  onkeydown={(e) => e.stopPropagation()}
                >
                  {#each threadReplies as reply (reply.id)}
                    <div class="ax-comment-reply">
                      <div style="display:flex;align-items:center;justify-content:space-between;gap:0.4rem;">
                        <span class="ax-comment-author">
                          {reply.author_label ?? reply.origin_label ?? 'Reviewer'}
                        </span>
                        <button
                          type="button"
                          class="ax-mini-btn"
                          style="padding:0.08rem 0.35rem;font-size:0.7rem;"
                          title="Copy reply text"
                          onclick={() => {
                            void navigator.clipboard?.writeText(reply.body).then(() => showToast('Copied'));
                          }}
                        >
                          Copy
                        </button>
                      </div>
                      <p class="ax-comment-body">{reply.body}</p>
                    </div>
                  {/each}
                </div>
              {/if}

              {#if replyOpenFor === thread.id && !replyExpanded}
                <div
                  onclick={(e) => e.stopPropagation()}
                  onkeydown={(e) => e.stopPropagation()}
                  role="presentation"
                >
                  <textarea
                    class="ax-composer-textarea"
                    placeholder="Write a reply…"
                    bind:value={replyBody}
                    aria-label="Reply text"
                    onkeydown={(e) => {
                      if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
                        e.preventDefault();
                        void submitReply(thread);
                      }
                    }}
                  ></textarea>
                  <div class="ax-comment-actions">
                    <button
                      type="button"
                      class="ax-mini-btn is-primary"
                      disabled={!replyBody.trim()}
                      onclick={() => submitReply(thread)}
                    >
                      Reply
                    </button>
                    <button
                      type="button"
                      class="ax-mini-btn"
                      title="Expand reply editor"
                      onclick={() => (replyExpanded = true)}
                    >
                      ⤢ Expand
                    </button>
                    <button
                      type="button"
                      class="ax-mini-btn"
                      onclick={() => {
                        replyOpenFor = null;
                        replyExpanded = false;
                        replyBody = '';
                        void tick().then(() => scheduleLayoutCards());
                      }}
                    >
                      Cancel
                    </button>
                  </div>
                </div>
              {:else}
                <div
                  class="ax-comment-actions"
                  onclick={(e) => e.stopPropagation()}
                  onkeydown={(e) => e.stopPropagation()}
                  role="presentation"
                >
                  {#if canEdit && config.onReviewAnnotation && thread.kind === 'comment'}
                    {#if thread.status === 'open'}
                      <button
                        type="button"
                        class="ax-mini-btn"
                        onclick={() => reviewThread(thread.id, 'accepted')}
                      >
                        Resolve
                      </button>
                    {:else if thread.status === 'accepted'}
                      <button
                        type="button"
                        class="ax-mini-btn"
                        onclick={() => reviewThread(thread.id, 'open')}
                      >
                        Reopen
                      </button>
                    {/if}
                  {:else if canEdit && config.onReviewAnnotation && thread.status === 'open'}
                    <button
                      type="button"
                      class="ax-mini-btn is-primary"
                      onclick={() => reviewThread(thread.id, 'accepted')}
                    >
                      Accept
                    </button>
                    {#if thread.kind === 'definition' && config.onPromoteGlobal}
                      <button
                        type="button"
                        class="ax-mini-btn"
                        onclick={() => reviewThread(thread.id, 'accepted', { promote_global: true })}
                      >
                        Accept &amp; global
                      </button>
                    {/if}
                    <button
                      type="button"
                      class="ax-mini-btn"
                      onclick={() => reviewThread(thread.id, 'revised')}
                    >
                      Revise
                    </button>
                    <button
                      type="button"
                      class="ax-mini-btn is-danger"
                      onclick={() => reviewThread(thread.id, 'rejected')}
                    >
                      Reject
                    </button>
                  {/if}
                  {#if canComment && config.onReplyAnnotation}
                    <button
                      type="button"
                      class="ax-mini-btn"
                      onclick={() => {
                        replyOpenFor = thread.id;
                        replyBody = '';
                        void tick().then(() => scheduleLayoutCards());
                      }}
                    >
                      Reply
                    </button>
                  {/if}
                  {#if canEdit && config.onDeleteAnnotation}
                    <button
                      type="button"
                      class="ax-mini-btn is-danger"
                      onclick={() => deleteThread(thread.id)}
                    >
                      Delete
                    </button>
                  {/if}
                </div>
              {/if}
            {/if}
          </div>
        {/each}
        {/if}
      </aside>
    {/if}
  </main>

  {#if composerAnchor && composerExpanded}
    <div
      class="ax-modal-backdrop"
      role="presentation"
      onclick={() => {
        composerExpanded = false;
        void tick().then(() => scheduleLayoutCards());
      }}
      onkeydown={(e) => {
        if (e.key === 'Escape') {
          composerExpanded = false;
          void tick().then(() => scheduleLayoutCards());
        }
      }}
    >
      <div
        class="ax-composer-modal"
        role="dialog"
        aria-modal="true"
        aria-label="Expanded comment editor"
        tabindex="-1"
        onclick={(e) => e.stopPropagation()}
        onkeydown={(e) => {
          if (e.key === 'Escape') {
            composerExpanded = false;
            void tick().then(() => scheduleLayoutCards());
          }
        }}
      >
        <div class="ax-comment-card-head">
          <span class="ax-comment-author">{config.user.name}</span>
          <span class="ax-comment-head-right">
            <select class="ax-kind-select" bind:value={composerKind} aria-label="Annotation kind">
              <option value="comment">Comment</option>
              <option value="revision">Revision</option>
              <option value="definition">Definition</option>
            </select>
            <button
              type="button"
              class="ax-expand-btn"
              title="Dock back to margin"
              aria-label="Dock back to margin"
              onclick={() => {
                composerExpanded = false;
                void tick().then(() => scheduleLayoutCards());
              }}
            >⤡</button>
          </span>
        </div>

        {#if composerAnchor.anchor_quote}
          <blockquote class="ax-modal-quote">“{composerAnchor.anchor_quote}”</blockquote>
        {/if}

        {#if composerKind === 'definition'}
          <input
            type="text"
            class="ax-term-input ax-modal-term"
            placeholder="Term to define…"
            bind:value={composerTerm}
            aria-label="Definition term"
          />
          {#if canEdit}
            <label style="display:flex;align-items:center;gap:0.45rem;font-size:0.82rem;color:var(--ax-muted,#64748b);margin:0.1rem 0 0.45rem;cursor:pointer;">
              <input type="checkbox" bind:checked={composerSaveGlobal} />
              Also save to global glossary (auto-highlights across all docs)
            </label>
          {/if}
        {/if}

        <textarea
          bind:this={composerTextareaEl}
          class="ax-composer-textarea ax-modal-textarea"
          placeholder={composerKind === 'definition' ? 'Write the definition…' : 'Write feedback or a suggested edit…'}
          bind:value={composerBody}
          aria-label="Comment text"
          onkeydown={(e) => {
            if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
              e.preventDefault();
              void submitComposer();
            }
          }}
        ></textarea>

        <div class="ax-modal-footer">
          <span class="ax-modal-hint">⌘/Ctrl+Enter to submit · Esc to dock</span>
          <div class="ax-comment-actions" style="margin-top: 0;">
            <button
              type="button"
              class="ax-mini-btn"
              onclick={() => {
                composerAnchor = null;
                composerTop = null;
                composerExpanded = false;
                composerTerm = '';
                composerBody = '';
              }}
            >
              Cancel
            </button>
            <button
              type="button"
              class="ax-mini-btn is-primary"
              disabled={composerSubmitting || !composerBody.trim() || (composerKind === 'definition' && !composerTerm.trim())}
              onclick={submitComposer}
            >
              {composerSubmitting
                ? 'Posting…'
                : composerKind === 'definition'
                  ? 'Propose definition'
                  : composerKind === 'revision'
                    ? 'Propose revision'
                    : 'Comment'}
            </button>
          </div>
        </div>
      </div>
    </div>
  {/if}

  {#if activeReplyThread && replyExpanded}
    <div
      class="ax-modal-backdrop"
      role="presentation"
      onclick={() => {
        replyExpanded = false;
        void tick().then(() => scheduleLayoutCards());
      }}
      onkeydown={(e) => {
        if (e.key === 'Escape') {
          replyExpanded = false;
          void tick().then(() => scheduleLayoutCards());
        }
      }}
    >
      <div
        class="ax-composer-modal"
        role="dialog"
        aria-modal="true"
        aria-label="Expanded reply editor"
        tabindex="-1"
        onclick={(e) => e.stopPropagation()}
        onkeydown={(e) => {
          if (e.key === 'Escape') {
            replyExpanded = false;
            void tick().then(() => scheduleLayoutCards());
          }
        }}
      >
        <div class="ax-comment-card-head">
          <span class="ax-comment-author">Reply to {activeReplyThread.author_label ?? activeReplyThread.origin_label ?? 'Reviewer'}</span>
          <button
            type="button"
            class="ax-expand-btn"
            title="Dock back to margin"
            aria-label="Dock back to margin"
            onclick={() => {
              replyExpanded = false;
              void tick().then(() => scheduleLayoutCards());
            }}
          >⤡</button>
        </div>

        {#if activeReplyThread.anchor_quote}
          <blockquote class="ax-modal-quote">“{activeReplyThread.anchor_quote}”</blockquote>
        {/if}
        <p class="ax-modal-parent-body">{activeReplyThread.body}</p>

        <textarea
          class="ax-composer-textarea ax-modal-textarea"
          placeholder="Write a reply…"
          bind:value={replyBody}
          aria-label="Reply text"
          onkeydown={(e) => {
            if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
              e.preventDefault();
              void submitReply(activeReplyThread);
            }
          }}
        ></textarea>

        <div class="ax-modal-footer">
          <span class="ax-modal-hint">⌘/Ctrl+Enter to reply · Esc to dock</span>
          <div class="ax-comment-actions" style="margin-top: 0;">
            <button
              type="button"
              class="ax-mini-btn"
              onclick={() => {
                replyOpenFor = null;
                replyExpanded = false;
                replyBody = '';
                void tick().then(() => scheduleLayoutCards());
              }}
            >
              Cancel
            </button>
            <button
              type="button"
              class="ax-mini-btn is-primary"
              disabled={!replyBody.trim()}
              onclick={() => submitReply(activeReplyThread)}
            >
              Reply
            </button>
          </div>
        </div>
      </div>
    </div>
  {/if}

  {#if hoveredTerm}
    <div
      class="ax-term-tooltip"
      role="tooltip"
      style={`left: ${hoveredTerm.x}px; top: ${hoveredTerm.y}px;`}
    >
      <div class="ax-term-tooltip-head">
        <strong>{hoveredTerm.term}</strong>
        <span>{hoveredTerm.source === 'accepted' ? 'Accepted definition' : hoveredTerm.source === 'global' ? 'Global glossary' : 'Definition'}</span>
      </div>
      <p>{hoveredTerm.body}</p>
    </div>
  {/if}

  {#if toast}
    <div class={['ax-toast', toast.error && 'is-error']} role="status" aria-live="polite">
      <span>{toast.message}</span>
      {#if toast.url}
        <a href={toast.url}>View →</a>
      {/if}
    </div>
  {/if}
</div>
