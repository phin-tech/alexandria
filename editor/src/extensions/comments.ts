import { Extension, type Editor } from '@tiptap/core';
import { Plugin, PluginKey, type EditorState } from '@tiptap/pm/state';
import { Decoration, DecorationSet } from '@tiptap/pm/view';
import {
  absolutePositionToRelativePosition,
  relativePositionToAbsolutePosition,
  ySyncPluginKey,
} from '@tiptap/y-tiptap';
import * as Y from 'yjs';
import type { AnnotationRecord, CapturedAnchor, GlobalGlossaryEntry } from '../types';

export const commentPluginKey = new PluginKey<CommentPluginState>('alexandriaComments');

interface CommentPluginState {
  annotations: AnnotationRecord[];
  globalGlossary: GlobalGlossaryEntry[];
  activeId: string | null;
  decorations: DecorationSet;
}

// ---------------------------------------------------------------------------
// Base64 helpers for Y.RelativePosition binary / JSON serialization
// ---------------------------------------------------------------------------

function uint8ToBase64(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]!);
  }
  return btoa(binary);
}

function base64ToUint8(b64: string): Uint8Array {
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function decodeRelPos(encoded: string): Y.RelativePosition | null {
  if (!encoded || typeof encoded !== 'string') return null;
  // Support JSON-encoded RelativePosition first (when passed as JSON object string)
  const trimmed = encoded.trim();
  if (trimmed.startsWith('{')) {
    try {
      return Y.createRelativePositionFromJSON(JSON.parse(trimmed));
    } catch {
      return null;
    }
  }
  // Support base64-encoded JSON RelativePosition OR binary Y.encodeRelativePosition
  try {
    const bytes = base64ToUint8(trimmed);
    // Try decoding as binary Yjs relative position first
    try {
      return Y.decodeRelativePosition(bytes);
    } catch {
      // Fallback: base64-wrapped JSON string
      const asText = new TextDecoder().decode(bytes);
      return Y.createRelativePositionFromJSON(JSON.parse(asText));
    }
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Block lookup & W3C TextQuoteSelector fallback matching
// ---------------------------------------------------------------------------

interface BlockSpan {
  id: string;
  start: number; // start of content inside block (pos + 1)
  end: number;   // end of content inside block
}

function findEnclosingBlockWithId(state: EditorState, pos: number): BlockSpan | null {
  const $pos = state.doc.resolve(Math.max(0, Math.min(pos, state.doc.content.size)));
  for (let d = $pos.depth; d >= 1; d--) {
    const node = $pos.node(d);
    const id = node.attrs?.id;
    if (typeof id === 'string' && id.length > 0) {
      return {
        id,
        start: $pos.start(d),
        end: $pos.end(d),
      };
    }
  }
  return null;
}

function findBlockById(doc: EditorState['doc'], nodeId: string): BlockSpan | null {
  if (!nodeId) return null;
  let found: BlockSpan | null = null;
  doc.descendants((node, pos) => {
    if (found) return false;
    if (node.attrs?.id === nodeId) {
      found = {
        id: nodeId,
        start: pos + 1,
        end: pos + node.nodeSize - 1,
      };
      return false;
    }
    return true;
  });
  return found;
}

/**
 * Maps a character offset within a ProseMirror node's flattened text back to
 * an absolute ProseMirror document position.
 */
function textOffsetToPmPos(
  doc: EditorState['doc'],
  rangeStart: number,
  rangeEnd: number,
  targetStart: number,
  targetEnd: number,
): { from: number; to: number } | null {
  let cursor = 0;
  let pmFrom: number | null = null;
  let pmTo: number | null = null;

  doc.nodesBetween(rangeStart, rangeEnd, (node, pos) => {
    if (pmFrom !== null && pmTo !== null) return false;
    if (node.isText && node.text) {
      const len = node.text.length;
      const segStart = cursor;
      const segEnd = cursor + len;
      if (pmFrom === null && targetStart >= segStart && targetStart <= segEnd) {
        pmFrom = pos + (targetStart - segStart);
      }
      if (pmTo === null && targetEnd >= segStart && targetEnd <= segEnd) {
        pmTo = pos + (targetEnd - segStart);
      }
      cursor = segEnd;
    }
    return true;
  });

  if (pmFrom !== null && pmTo !== null && pmTo > pmFrom) {
    return { from: pmFrom, to: pmTo };
  }
  return null;
}

function matchQuoteInRange(
  doc: EditorState['doc'],
  rangeStart: number,
  rangeEnd: number,
  quote: string,
  prefix?: string | null,
  suffix?: string | null,
): { from: number; to: number } | null {
  const q = quote.trim();
  if (!q) return null;

  // Build exact flat text without extra separators so character offsets align 1:1
  let flat = '';
  doc.nodesBetween(rangeStart, rangeEnd, (node) => {
    if (node.isText && node.text) flat += node.text;
    return true;
  });

  if (!flat) return null;

  const candidates: number[] = [];
  let idx = flat.indexOf(q);
  while (idx !== -1) {
    candidates.push(idx);
    idx = flat.indexOf(q, idx + 1);
  }
  if (candidates.length === 0) return null;

  let bestIdx = candidates[0]!;
  if (candidates.length > 1 && (prefix || suffix)) {
    const pNorm = (prefix ?? '').trim();
    const sNorm = (suffix ?? '').trim();
    let bestScore = -1;
    for (const c of candidates) {
      let score = 0;
      if (pNorm) {
        const before = flat.slice(Math.max(0, c - pNorm.length - 8), c);
        if (before.endsWith(pNorm)) score += 3;
        else if (before.includes(pNorm)) score += 1;
      }
      if (sNorm) {
        const after = flat.slice(c + q.length, c + q.length + sNorm.length + 8);
        if (after.startsWith(sNorm)) score += 3;
        else if (after.includes(sNorm)) score += 1;
      }
      if (score > bestScore) {
        bestScore = score;
        bestIdx = c;
      }
    }
  }

  return textOffsetToPmPos(doc, rangeStart, rangeEnd, bestIdx, bestIdx + q.length);
}

// ---------------------------------------------------------------------------
// Public Anchor Resolution & Capture API
// ---------------------------------------------------------------------------

export function resolveAnnotationRange(
  state: EditorState,
  ann: AnnotationRecord,
): { from: number; to: number } | null {
  const yState = ySyncPluginKey.getState(state);

  // 1. Primary: Yjs RelativePosition (survives concurrent character edits)
  if (yState && ann.rel_start && ann.rel_end) {
    const relStart = decodeRelPos(ann.rel_start);
    const relEnd = decodeRelPos(ann.rel_end);
    if (relStart && relEnd) {
      try {
        const start = relativePositionToAbsolutePosition(
          yState.doc,
          yState.type,
          relStart,
          yState.binding.mapping,
        );
        const end = relativePositionToAbsolutePosition(
          yState.doc,
          yState.type,
          relEnd,
          yState.binding.mapping,
        );
        if (
          typeof start === 'number' &&
          typeof end === 'number' &&
          end > start &&
          start >= 0 &&
          end <= state.doc.content.size
        ) {
          return { from: start, to: end };
        }
      } catch { // swallowed-ok
        // Fall through to exact quote fallback
      }
    }
  }

  // 2. Fallback: exact quote match inside target node_id, then whole document
  if (ann.anchor_quote && ann.anchor_quote.trim().length > 0) {
    const block = ann.node_id ? findBlockById(state.doc, ann.node_id) : null;
    if (block) {
      const inBlock = matchQuoteInRange(
        state.doc,
        block.start,
        block.end,
        ann.anchor_quote,
        ann.prefix,
        ann.suffix,
      );
      if (inBlock) return inBlock;
    }

    // Whole-document quote fallback (handles moved/re-ID'd blocks)
    return matchQuoteInRange(
      state.doc,
      0,
      state.doc.content.size,
      ann.anchor_quote,
      ann.prefix,
      ann.suffix,
    );
  }

  return null;
}

/**
 * Captures dual anchor coordinates from the current editor selection WITHOUT
 * mutating the Y.Doc (safe for `commenter` role users).
 */
export function captureAnchorFromSelection(editor: Editor, _ydoc?: Y.Doc): CapturedAnchor {
  const { state } = editor;
  const { from, to } = state.selection;
  const block = findEnclosingBlockWithId(state, from);
  const blockStart = block?.start ?? 0;
  const blockEnd = block?.end ?? state.doc.content.size;

  const anchor_quote = state.doc.textBetween(from, to, ' ').slice(0, 1000);
  const prefix = state.doc.textBetween(Math.max(blockStart, from - 32), from, ' ');
  const suffix = state.doc.textBetween(to, Math.min(blockEnd, to + 32), ' ');

  let rel_start: string | null = null;
  let rel_end: string | null = null;

  const yState = ySyncPluginKey.getState(state);
  if (yState && to > from) {
    try {
      const startRel = absolutePositionToRelativePosition(
        from,
        yState.type,
        yState.binding.mapping,
      );
      const endRel = absolutePositionToRelativePosition(
        to,
        yState.type,
        yState.binding.mapping,
      );
      rel_start = uint8ToBase64(Y.encodeRelativePosition(startRel));
      rel_end = uint8ToBase64(Y.encodeRelativePosition(endRel));
    } catch {
      rel_start = null;
      rel_end = null;
    }
  }

  return {
    node_id: block?.id ?? 'overview',
    anchor_quote,
    prefix,
    suffix,
    rel_start,
    rel_end,
  };
}

// ---------------------------------------------------------------------------
// Decoration Builder & TipTap Extension
// ---------------------------------------------------------------------------

function escapeRegex(str: string): string {
  return str.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

interface AutoGlossaryEntry {
  term: string;
  ref: string;
}

function collectGlossaryTerms(
  state: EditorState,
  annotations: AnnotationRecord[],
  globalGlossary: GlobalGlossaryEntry[],
): AutoGlossaryEntry[] {
  const byLower = new Map<string, AutoGlossaryEntry>();

  // 1. Global glossary terms (lowest precedence; doc-local terms override)
  for (const g of globalGlossary) {
    const term = (g.term ?? '').trim();
    if (term.length >= 2) {
      byLower.set(term.toLowerCase(), { term, ref: `global-${g.id}` });
    }
  }

  // 2. Live <definition> blocks inside the editor document
  state.doc.descendants((node) => {
    if (node.type.name === 'definition') {
      const term = typeof node.attrs?.term === 'string' ? node.attrs.term.trim() : '';
      if (term.length >= 2) {
        const key = term.toLowerCase();
        byLower.set(key, {
          term,
          ref: typeof node.attrs?.id === 'string' && node.attrs.id ? node.attrs.id : key,
        });
      }
      return false;
    }
    return true;
  });

  // 3. Settled (accepted/revised) definition annotations
  for (const ann of annotations) {
    if (ann.parent_id) continue;
    if (ann.kind !== 'definition') continue;
    if (!isSettled(ann)) continue;
    const term = (ann.term ?? '').trim();
    if (term.length >= 2) {
      byLower.set(term.toLowerCase(), { term, ref: ann.id });
    }
  }

  return Array.from(byLower.values()).sort((a, b) => b.term.length - a.term.length);
}

function isWordChar(ch: string | undefined): boolean {
  if (!ch) return false;
  return /[a-zA-Z0-9_]/.test(ch);
}

interface Range {
  from: number;
  to: number;
}

const isSettled = (ann: AnnotationRecord) => ann.status === 'accepted' || ann.status === 'revised';

/** The replacement text to show inline for a pending revision, if it has any. */
function inlineSuggestion(ann: AnnotationRecord): string | null {
  if (ann.kind !== 'revision' || (ann.status !== 'open' && ann.status !== 'revised')) return null;
  const text = (ann.resolution_body ?? ann.body ?? '').trim();
  // A request to the agent is not replacement text.
  return text && !/^\s*@agent\b/i.test(text) ? text : null;
}

function suggestionWidget(pos: number, id: string, text: string, isActive: boolean): Decoration {
  const display = text.length > 220 ? `${text.slice(0, 219)}…` : text;
  return Decoration.widget(
    pos,
    () => {
      const span = document.createElement('span');
      span.className = isActive ? 'alexandria-redline-ins is-active' : 'alexandria-redline-ins';
      span.setAttribute('data-annotation-id', id);
      span.setAttribute('title', 'Proposed revision (click to review)');
      span.setAttribute('contenteditable', 'false');
      span.textContent = display;
      return span;
    },
    { side: 1, key: `redline-${id}-${display.length}` },
  );
}

function annotationDecorations(ann: AnnotationRecord, range: Range, isActive: boolean): Decoration[] {
  if (ann.kind === 'definition' && isSettled(ann)) {
    // Settled definitions live inline as glossary terms (with hover tooltips),
    // not as amber comment highlights.
    return [
      Decoration.inline(range.from, range.to, {
        class: isActive ? 'editor-term is-glossary-active' : 'editor-term',
        'data-term-ref': ann.id,
        'data-glossary-id': ann.id,
      }),
    ];
  }

  const suggestion = inlineSuggestion(ann);
  const classes = [
    'alexandria-comment-highlight',
    `is-status-${ann.status || 'open'}`,
    `is-kind-${ann.kind || 'comment'}`,
  ];
  if (isActive) classes.push('is-active');
  if (suggestion) classes.push('alexandria-redline-del');

  const highlight = Decoration.inline(range.from, range.to, {
    class: classes.join(' '),
    'data-annotation-id': ann.id,
    'data-annotation-status': ann.status || 'open',
  });
  return suggestion
    ? [highlight, suggestionWidget(range.to, ann.id, suggestion, isActive)]
    : [highlight];
}

/** Matches of `pattern` in `text` that do not start or end inside a word. */
function wholeWordMatches(text: string, pattern: RegExp): Array<{ index: number; text: string }> {
  return Array.from(text.matchAll(pattern), (m) => ({ index: m.index, text: m[0] })).filter(
    ({ index, text: found }) => {
      const end = index + found.length;
      const startsInWord = isWordChar(found[0]) && isWordChar(text[index - 1]);
      const endsInWord = isWordChar(found[found.length - 1]) && isWordChar(text[end]);
      return !startsInWord && !endsInWord;
    },
  );
}

const UNLINKED_BLOCKS = new Set(['codeBlock', 'mermaidFigure', 'chart', 'heading', 'definition']);
const UNLINKED_MARKS = new Set(['term', 'code', 'inlineMath', 'link']);

/** Links occurrences of defined terms across the prose, without changing the document. */
function glossaryDecorations(
  doc: EditorState['doc'],
  terms: AutoGlossaryEntry[],
  occupied: Range[],
): Decoration[] {
  if (terms.length === 0) return [];
  const decos: Decoration[] = [];
  const pattern = new RegExp(terms.map((t) => escapeRegex(t.term)).join('|'), 'gi');
  const refByLower = new Map(terms.map((t) => [t.term.toLowerCase(), t.ref]));

  doc.descendants((node, pos) => {
    if (UNLINKED_BLOCKS.has(node.type.name)) return false;
    if (!node.isText || !node.text) return true;
    if (node.marks.some((m) => UNLINKED_MARKS.has(m.type.name))) return false;

    for (const match of wholeWordMatches(node.text, pattern)) {
      const from = pos + match.index;
      const to = from + match.text.length;
      const ref = refByLower.get(match.text.toLowerCase());
      if (!ref || occupied.some((r) => from < r.to && to > r.from)) continue;
      decos.push(
        Decoration.inline(from, to, { class: 'editor-term editor-term-auto', 'data-term-ref': ref }),
      );
    }
    return false;
  });
  return decos;
}

function buildDecorations(
  state: EditorState,
  annotations: AnnotationRecord[],
  globalGlossary: GlobalGlossaryEntry[],
  activeId: string | null,
): DecorationSet {
  const decos: Decoration[] = [];
  const occupied: Range[] = [];

  for (const ann of annotations) {
    // Replies share their thread's highlight; rejected ones would only distract.
    if (ann.parent_id || ann.status === 'rejected') continue;
    const range = resolveAnnotationRange(state, ann);
    if (!range) continue;
    occupied.push(range);
    decos.push(...annotationDecorations(ann, range, ann.id === activeId));
  }

  const terms = collectGlossaryTerms(state, annotations, globalGlossary);
  decos.push(...glossaryDecorations(state.doc, terms, occupied));
  return DecorationSet.create(state.doc, decos);
}

export interface CommentsExtensionOptions {
  initialAnnotations?: AnnotationRecord[];
  initialGlobalGlossary?: GlobalGlossaryEntry[];
  onSelectAnnotation?: (id: string) => void;
}

export const CommentsExtension = Extension.create<CommentsExtensionOptions>({
  name: 'alexandriaComments',

  addOptions() {
    return {
      initialAnnotations: [],
      initialGlobalGlossary: [],
      onSelectAnnotation: undefined,
    };
  },

  addProseMirrorPlugins() {
    const extensionOptions = this.options;

    return [
      new Plugin<CommentPluginState>({
        key: commentPluginKey,
        state: {
          init(_config, state) {
            const initial = extensionOptions.initialAnnotations ?? [];
            const initialGlobal = extensionOptions.initialGlobalGlossary ?? [];
            return {
              annotations: initial,
              globalGlossary: initialGlobal,
              activeId: null,
              decorations: buildDecorations(state, initial, initialGlobal, null),
            };
          },
          apply(tr, value, _oldState, newState) {
            const meta = tr.getMeta(commentPluginKey) as
              | {
                  annotations?: AnnotationRecord[];
                  globalGlossary?: GlobalGlossaryEntry[];
                  activeId?: string | null;
                }
              | undefined;
            const annotations = meta?.annotations ?? value.annotations;
            const globalGlossary = meta?.globalGlossary ?? value.globalGlossary;
            const activeId = meta && 'activeId' in meta ? (meta.activeId ?? null) : value.activeId;

            if (meta || tr.docChanged || tr.getMeta(ySyncPluginKey)) {
              return {
                annotations,
                globalGlossary,
                activeId,
                decorations: buildDecorations(newState, annotations, globalGlossary, activeId),
              };
            }
            return value;
          },
        },
        props: {
          decorations(state) {
            return commentPluginKey.getState(state)?.decorations ?? DecorationSet.empty;
          },
          handleClick(_view, _pos, event) {
            const target = event.target as HTMLElement | null;
            const match = target?.closest?.('[data-annotation-id]') as HTMLElement | null;
            if (match) {
              const id = match.getAttribute('data-annotation-id');
              if (id) {
                extensionOptions.onSelectAnnotation?.(id);
                return false;
              }
            }
            return false;
          },
        },
      }),
    ];
  },
});
