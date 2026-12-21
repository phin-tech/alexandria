import type { Block, DocumentAST, GlobalGlossaryEntry, Inline, ReaderAnnotation } from './types';

export interface GlossaryEntry {
  key: string;
  term: string;
  meaning: string;
  href: string | null;
  source: 'glossary' | 'accepted' | 'global';
}

export interface GlossaryIndex {
  byId: Map<string, GlossaryEntry>;
  byTerm: Map<string, GlossaryEntry>;
  entries: GlossaryEntry[];
  pattern: RegExp | null;
}

export const GLOSSARY_CONTEXT_KEY = 'alexandria:glossary';

export function flattenInlineText(nodes: Inline[]): string {
  let out = '';
  for (const node of nodes) {
    if (node.type === 'text' || node.type === 'code' || node.type === 'link' || node.type === 'cite' || node.type === 'term') {
      out += node.text;
    } else if (node.type === 'strong' || node.type === 'em') {
      out += flattenInlineText(node.children);
    }
  }
  return out.replace(/\s+/g, ' ').trim();
}

function collectDefinitions(blocks: Block[], out: GlossaryEntry[]): void {
  for (const block of blocks) {
    if (block.type === 'section') {
      collectDefinitions(block.children, out);
    } else if (block.type === 'definition') {
      const term = block.term.trim();
      const meaning = flattenInlineText(block.meaning);
      if (term.length >= 2 && meaning.length > 0) {
        out.push({
          key: block.id,
          term,
          meaning,
          href: `#${encodeURIComponent(block.id)}`,
          source: 'glossary',
        });
      }
    }
  }
}

function escapeRegex(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/**
 * Builds a glossary index from document `<definition>` blocks plus accepted/revised
 * definition annotations so both `<term>` nodes and plain narrative strings get
 * hover tooltips and links (zero JS, zero `{@html}`).
 */
export function buildGlossary(
  ast: DocumentAST,
  annotations: ReaderAnnotation[] | null | undefined,
  globalGlossary?: GlobalGlossaryEntry[] | null,
): GlossaryIndex {
  const byId = new Map<string, GlossaryEntry>();
  const byTerm = new Map<string, GlossaryEntry>();
  const defEntries: GlossaryEntry[] = [];

  for (const section of ast.sections) {
    collectDefinitions(section.children, defEntries);
  }

  for (const entry of defEntries) {
    byId.set(entry.key, entry);
    const lower = entry.term.toLowerCase();
    if (!byTerm.has(lower)) {
      byTerm.set(lower, entry);
    }
  }

  if (annotations) {
    for (const ann of annotations) {
      if (ann.kind !== 'definition') continue;
      if (ann.status !== 'accepted' && ann.status !== 'revised') continue;
      const term = ann.term?.trim();
      const meaning = ann.body.replace(/\s+/g, ' ').trim();
      if (!term || term.length < 2 || !meaning) continue;
      const lower = term.toLowerCase();
      // Prefer an already-incorporated AST `<definition>` anchor if one exists.
      if (!byTerm.has(lower)) {
        const entry: GlossaryEntry = {
          key: `ann-${ann.id}`,
          term,
          meaning,
          href: null,
          source: 'accepted',
        };
        byTerm.set(lower, entry);
      }
    }
  }

  // Global glossary terms are merged last so document-local definitions and
  // accepted annotations always take precedence.
  if (globalGlossary) {
    for (const g of globalGlossary) {
      const term = g.term?.trim();
      const meaning = g.definition?.replace(/\s+/g, ' ').trim();
      if (!term || term.length < 2 || !meaning) continue;
      const lower = term.toLowerCase();
      if (!byTerm.has(lower)) {
        const entry: GlossaryEntry = {
          key: `global-${g.id ?? lower}`,
          term,
          meaning,
          href: null,
          source: 'global',
        };
        byTerm.set(lower, entry);
      }
    }
  }

  const entries = Array.from(byTerm.values()).sort((a, b) => b.term.length - a.term.length);
  const pattern =
    entries.length > 0
      ? new RegExp(
          `(?<![A-Za-z0-9_-])(${entries.map((e) => escapeRegex(e.term)).join('|')})(?![A-Za-z0-9_-])`,
          'gi',
        )
      : null;

  return { byId, byTerm, entries, pattern };
}

export function lookupTerm(
  glossary: GlossaryIndex | null | undefined,
  text: string,
  ref?: string | null,
): GlossaryEntry | null {
  if (!glossary) return null;
  if (ref) {
    const byId = glossary.byId.get(ref);
    if (byId) return byId;
  }
  return glossary.byTerm.get(text.trim().toLowerCase()) ?? null;
}

export type TextSegment =
  | { type: 'text'; text: string }
  | { type: 'match'; text: string; entry: GlossaryEntry };

/**
 * Splits a plain string into raw text segments and matched glossary term segments.
 */
export function splitTextWithGlossary(
  text: string,
  glossary: GlossaryIndex | null | undefined,
): TextSegment[] {
  if (!glossary || !glossary.pattern || text.length < 2) {
    return [{ type: 'text', text }];
  }

  const segments: TextSegment[] = [];
  const regex = new RegExp(glossary.pattern.source, glossary.pattern.flags);
  let lastIndex = 0;
  let match: RegExpExecArray | null;

  while ((match = regex.exec(text)) !== null) {
    const matchedText = match[0];
    const start = match.index;
    const entry = glossary.byTerm.get(matchedText.toLowerCase());
    if (!entry) {
      continue;
    }
    if (start > lastIndex) {
      segments.push({ type: 'text', text: text.slice(lastIndex, start) });
    }
    segments.push({ type: 'match', text: matchedText, entry });
    lastIndex = start + matchedText.length;
  }

  if (lastIndex === 0) {
    return [{ type: 'text', text }];
  }
  if (lastIndex < text.length) {
    segments.push({ type: 'text', text: text.slice(lastIndex) });
  }
  return segments;
}
