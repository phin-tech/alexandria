import type { JSONContent } from '@tiptap/core';
import type {
  Block,
  CalloutKind,
  ChartSeries,
  DiagramFormat,
  DocumentAST,
  DocumentMetaState,
  Inline,
  Reference,
  Section,
  TableAlign,
} from './types';

// ---------------------------------------------------------------------------
// Safe XML & ID utilities
// ---------------------------------------------------------------------------

const ALLOWED_CALLOUT_KINDS = new Set<CalloutKind>([
  'note',
  'tip',
  'warning',
  'caution',
  'important',
]);

const ALLOWED_DIAGRAM_FORMATS = new Set<DiagramFormat>(['ascii', 'mermaid', 'dot']);
const ALLOWED_ALIGNS = new Set<TableAlign>(['left', 'center', 'right']);
const ALLOWED_STATUSES = new Set(['draft', 'review', 'published', 'archived']);
const XS_ID_RE = /^[A-Za-z_][A-Za-z0-9._-]*$/;

export function escapeXml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

export function escapeXmlAttr(value: string): string {
  return escapeXml(value)
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

export function isSafeHref(href: string): boolean {
  const trimmed = href.trim();
  if (!trimmed) return false;
  if (trimmed.startsWith('#')) return true;
  if (trimmed.startsWith('/') && !trimmed.startsWith('//')) return true;
  try {
    const parsed = new URL(trimmed);
    return parsed.protocol === 'https:' || parsed.protocol === 'http:' || parsed.protocol === 'mailto:';
  } catch {
    return false;
  }
}

export function sanitizeAssetPath(src: string | null | undefined): string | null {
  if (!src || typeof src !== 'string') return null;
  const trimmed = src.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith('/') || trimmed.includes('..') || /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed)) {
    return null;
  }
  return trimmed;
}

function sanitizeIdCandidate(raw: string | null | undefined, fallbackPrefix: string, counter: () => number): string {
  if (raw && typeof raw === 'string') {
    const cleaned = raw.trim().replace(/[^A-Za-z0-9._-]/g, '-');
    if (cleaned && XS_ID_RE.test(cleaned)) {
      return cleaned;
    }
    if (cleaned && /^[0-9]/.test(cleaned)) {
      return `${fallbackPrefix}-${cleaned}`;
    }
  }
  return `${fallbackPrefix}-${counter()}`;
}

class IdAllocator {
  private used = new Set<string>();
  private seq = 1;

  nextCounter = (): number => this.seq++;

  claim(raw: string | null | undefined, fallbackPrefix: string): string {
    const base = sanitizeIdCandidate(raw, fallbackPrefix, this.nextCounter);
    if (!this.used.has(base)) {
      this.used.add(base);
      return base;
    }
    let suffix = 2;
    while (this.used.has(`${base}-${suffix}`)) {
      suffix++;
    }
    const unique = `${base}-${suffix}`;
    this.used.add(unique);
    return unique;
  }
}

// ---------------------------------------------------------------------------
// AST Inline[] <-> ProseMirror JSONContent[]
// ---------------------------------------------------------------------------

type PMMark = {
  type: string;
  attrs?: Record<string, unknown>;
};

export function inlinesToPM(inlines: Inline[] | null | undefined, activeMarks: PMMark[] = []): JSONContent[] {
  if (!inlines || inlines.length === 0) return [];
  const out: JSONContent[] = [];

  for (const node of inlines) {
    if (!node) continue;
    switch (node.type) {
      case 'text': {
        if (node.text.length === 0) break;
        const item: JSONContent = { type: 'text', text: node.text };
        if (activeMarks.length > 0) {
          item.marks = activeMarks.map((m) => (m.attrs ? { type: m.type, attrs: { ...m.attrs } } : { type: m.type }));
        }
        out.push(item);
        break;
      }
      case 'strong': {
        out.push(...inlinesToPM(node.children, [...activeMarks, { type: 'bold' }]));
        break;
      }
      case 'em': {
        out.push(...inlinesToPM(node.children, [...activeMarks, { type: 'italic' }]));
        break;
      }
      case 'strike': {
        out.push(...inlinesToPM(node.children, [...activeMarks, { type: 'strike' }]));
        break;
      }
      case 'code': {
        if (node.text.length === 0) break;
        // XSD <inline-code> is xs:string (no nested marks) — keep code mark alone.
        out.push({
          type: 'text',
          text: node.text,
          marks: [{ type: 'code' }],
        });
        break;
      }
      case 'math': {
        if (node.text.length === 0) break;
        // XSD <inline-math> holds only the LaTeX source, but can be inside <strong> or <em>.
        out.push({
          type: 'text',
          text: node.text,
          marks: [...activeMarks, { type: 'inlineMath' }],
        });
        break;
      }
      default: {
        // A type error here means an inline type is not handled above. At run time,
        // keep the words of one this version does not know.
        const { text } = node satisfies never as { text?: unknown };
        if (typeof text === 'string' && text) out.push({ type: 'text', text });
      }
      case 'link': {
        if (node.text.length === 0) break;
        const linkMark: PMMark = {
          type: 'link',
          attrs: {
            href: node.href,
            title: node.title ?? null,
          },
        };
        out.push({
          type: 'text',
          text: node.text,
          marks: [...activeMarks, linkMark].map((m) =>
            m.attrs ? { type: m.type, attrs: { ...m.attrs } } : { type: m.type },
          ),
        });
        break;
      }
      case 'cite': {
        if (!node.text && !node.ref) break;
        const citeMark: PMMark = {
          type: 'cite',
          attrs: {
            ref: node.ref,
          },
        };
        out.push({
          type: 'text',
          text: node.text || `[${node.ref}]`,
          marks: [...activeMarks, citeMark].map((m) =>
            m.attrs ? { type: m.type, attrs: { ...m.attrs } } : { type: m.type },
          ),
        });
        break;
      }
      case 'term': {
        if (node.text.length === 0) break;
        const termMark: PMMark = {
          type: 'term',
          attrs: {
            ref: node.ref ?? null,
          },
        };
        out.push({
          type: 'text',
          text: node.text,
          marks: [...activeMarks, termMark].map((m) =>
            m.attrs ? { type: m.type, attrs: { ...m.attrs } } : { type: m.type },
          ),
        });
        break;
      }
    }
  }

  return out;
}

function paragraphContent(inlines: Inline[] | null | undefined, id?: string): JSONContent {
  const content = inlinesToPM(inlines);
  const node: JSONContent = {
    type: 'paragraph',
    attrs: id ? { id } : {},
  };
  if (content.length > 0) {
    node.content = content;
  }
  return node;
}

function extractPlainText(inlines: Inline[] | null | undefined): string {
  if (!inlines) return '';
  return inlines
    .map((n) => {
      return 'children' in n ? extractPlainText(n.children) : n.text;
    })
    .join('');
}

// ---------------------------------------------------------------------------
// AST -> ProseMirror JSONContent
// ---------------------------------------------------------------------------

function blockToPM(block: Block, headingLevel: number): JSONContent[] {
  switch (block.type) {
    case 'section': {
      const clampedLevel = Math.min(4, Math.max(2, headingLevel));
      const nodes: JSONContent[] = [
        {
          type: 'heading',
          attrs: { level: clampedLevel, id: block.id },
          content: block.heading ? [{ type: 'text', text: block.heading }] : undefined,
        },
      ];
      for (const child of block.children ?? []) {
        nodes.push(...blockToPM(child, clampedLevel + 1));
      }
      return nodes;
    }

    case 'paragraph':
      return [paragraphContent(block.children, block.id)];

    case 'list': {
      const items: JSONContent[] = (block.items ?? []).map((itemInlines) => ({
        type: 'listItem',
        content: [paragraphContent(itemInlines)],
      }));
      return [
        {
          type: block.ordered ? 'orderedList' : 'bulletList',
          attrs: { id: block.id },
          content: items.length > 0 ? items : [{ type: 'listItem', content: [{ type: 'paragraph' }] }],
        },
      ];
    }

    case 'comparison': {
      const plainContent = inlinesToPM(block.plain);
      const techContent = inlinesToPM(block.technical);
      return [
        {
          type: 'comparison',
          attrs: {
            id: block.id,
            label: block.label ?? null,
          },
          content: [
            {
              type: 'comparisonPlain',
              ...(plainContent.length > 0 ? { content: plainContent } : {}),
            },
            {
              type: 'comparisonTechnical',
              ...(techContent.length > 0 ? { content: techContent } : {}),
            },
          ],
        },
      ];
    }

    case 'code':
      return [
        {
          type: 'codeBlock',
          attrs: {
            id: block.id,
            language: block.language ?? null,
            filename: block.filename ?? null,
            caption: block.caption ?? null,
          },
          content: block.content ? [{ type: 'text', text: block.content }] : undefined,
        },
      ];

    case 'figure':
      return [
        {
          type: 'mermaidFigure',
          attrs: {
            id: block.id,
            src: block.src ?? null,
            alt: block.alt ?? '',
            caption: extractPlainText(block.caption),
            format: block.diagram?.format ?? 'mermaid',
            code: block.diagram?.content ?? '',
          },
        },
      ];

    case 'table': {
      const headerCells: JSONContent[] = (block.columns ?? []).map((col) => ({
        type: 'tableHeader',
        attrs: { align: col.align ?? 'left' },
        content: [
          {
            type: 'paragraph',
            content: col.label ? [{ type: 'text', text: col.label }] : undefined,
          },
        ],
      }));

      const bodyRows: JSONContent[] = (block.rows ?? []).map((row) => ({
        type: 'tableRow',
        content: row.map((cellInlines, idx) => ({
          type: 'tableCell',
          attrs: { align: block.columns?.[idx]?.align ?? 'left' },
          content: [paragraphContent(cellInlines)],
        })),
      }));

      return [
        {
          type: 'table',
          attrs: {
            id: block.id,
            caption: block.caption ?? null,
          },
          content: [
            {
              type: 'tableRow',
              content: headerCells.length > 0 ? headerCells : [{ type: 'tableHeader', content: [{ type: 'paragraph' }] }],
            },
            ...bodyRows,
          ],
        },
      ];
    }

    case 'chart':
      return [
        {
          type: 'chart',
          attrs: {
            id: block.id,
            chartType: block.chart_type ?? 'bar',
            title: block.title ?? null,
            caption: block.caption ?? null,
            unit: block.unit ?? null,
            series: block.series ?? [],
          },
        },
      ];

    case 'callout': {
      const paras = (block.paragraphs ?? []).map((p) => paragraphContent(p));
      return [
        {
          type: 'callout',
          attrs: {
            id: block.id,
            kind: ALLOWED_CALLOUT_KINDS.has(block.kind) ? block.kind : 'note',
            title: block.title ?? null,
          },
          content: paras.length > 0 ? paras : [{ type: 'paragraph' }],
        },
      ];
    }

    case 'definition': {
      const meaningContent = inlinesToPM(block.meaning);
      return [
        {
          type: 'definition',
          attrs: {
            id: block.id,
            term: block.term ?? '',
          },
          ...(meaningContent.length > 0 ? { content: meaningContent } : {}),
        },
      ];
    }

    case 'math': {
      return [
        {
          type: 'mathBlock',
          attrs: {
            id: block.id,
            content: block.content ?? '',
            caption: block.caption ?? null,
          },
        },
      ];
    }

    case 'quote': {
      const paras = (block.paragraphs ?? []).map((p) => paragraphContent(p));
      return [
        {
          type: 'blockquote',
          attrs: {
            id: block.id,
            attribution: block.attribution ?? null,
          },
          content: paras.length > 0 ? paras : [{ type: 'paragraph' }],
        },
      ];
    }
  }
}

export function astToProseMirror(ast: DocumentAST): JSONContent {
  const content: JSONContent[] = [];

  for (const section of ast.sections ?? []) {
    content.push(...blockToPM(section, 2));
  }

  if (content.length === 0) {
    content.push(
      {
        type: 'heading',
        attrs: { level: 2, id: 'overview' },
        content: [{ type: 'text', text: 'Overview' }],
      },
      {
        type: 'paragraph',
        attrs: { id: 'p-1' },
      },
    );
  }

  return {
    type: 'doc',
    content,
  };
}

// ---------------------------------------------------------------------------
// ProseMirror JSONContent -> Alexandria XML v1.0
// ---------------------------------------------------------------------------

function markKey(mark: PMMark): string {
  const attrs = mark.attrs ?? {};
  switch (mark.type) {
    case 'link':
      return `link:${String(attrs.href ?? '')}:${String(attrs.title ?? '')}`;
    case 'cite':
      return `cite:${String(attrs.ref ?? '')}`;
    case 'term':
      return `term:${String(attrs.ref ?? '')}`;
    default:
      return mark.type;
  }
}

/**
 * Serializes ProseMirror inline content to Alexandria XML v1.0 inline content.
 *
 * Groups adjacent text nodes sharing the same outermost mark so consecutive
 * text fragments with overlapping marks serialize cleanly (e.g.
 * `<strong>foo <em>bar</em></strong>` instead of duplicate tags) while
 * preserving exact whitespace between and around inline marks.
 */
function pmInlinesToXml(nodes: JSONContent[] | undefined): string {
  if (!nodes || nodes.length === 0) return '';

  // Normalize to flat segments (text + marks, or hardBreak -> newline)
  const segments: Array<{ text: string; marks: PMMark[] }> = [];
  for (const node of nodes) {
    if (!node) continue;
    if (node.type === 'text') {
      const text = node.text ?? '';
      if (!text) continue;
      // Preserve `code` exclusively if present (XSD <inline-code> allows no nested elements)
      // and filter out unsafe link marks / empty cite refs up front.
      const rawMarks = (node.marks ?? []).filter((m) => {
        if (!['bold', 'strong', 'italic', 'em', 'code', 'inlineMath', 'link', 'cite', 'term'].includes(m.type)) {
          return false;
        }
        if (m.type === 'link' && !isSafeHref(String(m.attrs?.href ?? ''))) {
          return false;
        }
        if (m.type === 'cite' && !String(m.attrs?.ref ?? '').trim()) {
          return false;
        }
        return true;
      });
      const codeMark = rawMarks.find((m) => m.type === 'code');
      const marks = codeMark
        ? [codeMark]
        : rawMarks.slice().sort((a, b) => markPriority(a.type) - markPriority(b.type));
      segments.push({ text, marks });
    } else if (node.type === 'hardBreak') {
      segments.push({ text: '\n', marks: [] });
    } else if (node.content) {
      // Unexpected nested inline container — flatten recursively
      const nested = pmInlinesToXml(node.content);
      if (nested) return segmentsToXml(segments) + nested;
    }
  }

  return segmentsToXml(segments);
}

function markPriority(type: string): number {
  switch (type) {
    case 'link':
      return 0;
    case 'cite':
      return 1;
    case 'term':
      return 2;
    case 'bold':
    case 'strong':
      return 3;
    case 'italic':
    case 'em':
      return 4;
    case 'code':
    case 'inlineMath':
      return 5;
    default:
      return 10;
  }
}

function segmentsToXml(segments: Array<{ text: string; marks: PMMark[] }>): string {
  if (segments.length === 0) return '';

  let result = '';
  let openMarks: PMMark[] = [];

  const commonPrefixLen = (a: PMMark[], b: PMMark[]): number => {
    let i = 0;
    const min = Math.min(a.length, b.length);
    while (i < min && markKey(a[i]!) === markKey(b[i]!)) {
      i++;
    }
    return i;
  };

  for (const seg of segments) {
    const shared = commonPrefixLen(openMarks, seg.marks);

    // Close marks no longer active (LIFO)
    for (let i = openMarks.length - 1; i >= shared; i--) {
      result += closeMarkTag(openMarks[i]!);
    }

    // Open newly active marks
    for (let i = shared; i < seg.marks.length; i++) {
      const m = seg.marks[i]!;
      // Drop unsafe link marks gracefully
      if (m.type === 'link' && !isSafeHref(String(m.attrs?.href ?? ''))) {
        continue;
      }
      if (m.type === 'cite' && !String(m.attrs?.ref ?? '').trim()) {
        continue;
      }
      result += openMarkTag(m);
    }

    openMarks = seg.marks;
    result += escapeXml(seg.text);
  }

  for (let i = openMarks.length - 1; i >= 0; i--) {
    result += closeMarkTag(openMarks[i]!);
  }

  return result;
}

function openMarkTag(mark: PMMark): string {
  const attrs = mark.attrs ?? {};
  switch (mark.type) {
    case 'bold':
    case 'strong':
      return '<strong>';
    case 'italic':
    case 'em':
      return '<em>';
    case 'code':
      return '<inline-code>';
    case 'inlineMath':
      return '<inline-math>';
    case 'link': {
      const href = String(attrs.href ?? '');
      const title =
        typeof attrs.title === 'string' && attrs.title.trim()
          ? ` title="${escapeXmlAttr(attrs.title)}"`
          : '';
      return `<link href="${escapeXmlAttr(href)}"${title}>`;
    }
    case 'cite':
      return `<cite ref="${escapeXmlAttr(String(attrs.ref ?? '').trim())}">`;
    case 'term': {
      const ref =
        typeof attrs.ref === 'string' && attrs.ref.trim()
          ? ` ref="${escapeXmlAttr(attrs.ref.trim())}"`
          : '';
      return `<term${ref}>`;
    }
    default:
      return '';
  }
}

function closeMarkTag(mark: PMMark): string {
  switch (mark.type) {
    case 'bold':
    case 'strong':
      return '</strong>';
    case 'italic':
    case 'em':
      return '</em>';
    case 'code':
      return '</inline-code>';
    case 'inlineMath':
      return '</inline-math>';
    case 'link':
      return isSafeHref(String(mark.attrs?.href ?? '')) ? '</link>' : '';
    case 'cite':
      return String(mark.attrs?.ref ?? '').trim() ? '</cite>' : '';
    case 'term':
      return '</term>';
    default:
      return '';
  }
}

function pmTextContent(node: JSONContent | undefined): string {
  if (!node) return '';
  if (node.type === 'text') return node.text ?? '';
  if (node.type === 'hardBreak') return '\n';
  if (!node.content) return '';
  return node.content.map(pmTextContent).join('');
}

function serializeBlock(node: JSONContent, ids: IdAllocator, indent: string): string {
  const attrs = node.attrs ?? {};

  switch (node.type) {
    case 'paragraph': {
      const id = ids.claim(attrs.id as string | undefined, 'p');
      const body = pmInlinesToXml(node.content);
      return `${indent}<paragraph id="${escapeXmlAttr(id)}">${body}</paragraph>`;
    }

    case 'bulletList':
    case 'orderedList': {
      const id = ids.claim(attrs.id as string | undefined, 'list');
      const ordered = node.type === 'orderedList';
      const items = (node.content ?? [])
        .map((li) => {
          const itemXml = (li.content ?? [])
            .map((child) => pmInlinesToXml(child.content))
            .join(' ');
          return `${indent}  <item>${itemXml}</item>`;
        })
        .join('\n');
      const inner = items || `${indent}  <item></item>`;
      return `${indent}<list id="${escapeXmlAttr(id)}" ordered="${ordered}">\n${inner}\n${indent}</list>`;
    }

    case 'comparison': {
      const id = ids.claim(attrs.id as string | undefined, 'cmp');
      const labelAttr =
        typeof attrs.label === 'string' && attrs.label.trim()
          ? ` label="${escapeXmlAttr(attrs.label.trim())}"`
          : '';
      const plainNode = node.content?.find((c) => c.type === 'comparisonPlain');
      const techNode = node.content?.find((c) => c.type === 'comparisonTechnical');
      const plainXml = pmInlinesToXml(plainNode?.content);
      const techXml = pmInlinesToXml(techNode?.content);
      return (
        `${indent}<comparison id="${escapeXmlAttr(id)}"${labelAttr}>\n` +
        `${indent}  <plain>${plainXml}</plain>\n` +
        `${indent}  <technical>${techXml}</technical>\n` +
        `${indent}</comparison>`
      );
    }

    case 'codeBlock': {
      const id = ids.claim(attrs.id as string | undefined, 'code');
      const langAttr =
        typeof attrs.language === 'string' && attrs.language.trim()
          ? ` language="${escapeXmlAttr(attrs.language.trim())}"`
          : '';
      const fileAttr =
        typeof attrs.filename === 'string' && attrs.filename.trim()
          ? ` filename="${escapeXmlAttr(attrs.filename.trim())}"`
          : '';
      const capAttr =
        typeof attrs.caption === 'string' && attrs.caption.trim()
          ? ` caption="${escapeXmlAttr(attrs.caption.trim())}"`
          : '';
      const code = pmTextContent(node);
      return `${indent}<code id="${escapeXmlAttr(id)}"${langAttr}${fileAttr}${capAttr}>${escapeXml(code)}</code>`;
    }

    case 'mermaidFigure': {
      const id = ids.claim(attrs.id as string | undefined, 'fig');
      const safeSrc = sanitizeAssetPath(attrs.src as string | undefined);
      const srcAttr = safeSrc ? ` src="${escapeXmlAttr(safeSrc)}"` : '';
      const alt = typeof attrs.alt === 'string' && attrs.alt.trim() ? attrs.alt.trim() : 'Diagram';
      const rawFormat = String(attrs.format ?? 'mermaid') as DiagramFormat;
      const format: DiagramFormat = ALLOWED_DIAGRAM_FORMATS.has(rawFormat) ? rawFormat : 'mermaid';
      const code = typeof attrs.code === 'string' ? attrs.code : '';
      const caption = typeof attrs.caption === 'string' ? attrs.caption.trim() : '';

      const innerLines: string[] = [];
      if (code.trim().length > 0 || !safeSrc) {
        innerLines.push(`${indent}  <diagram format="${format}">${escapeXml(code)}</diagram>`);
      }
      if (caption) {
        innerLines.push(`${indent}  <caption>${escapeXml(caption)}</caption>`);
      }
      if (innerLines.length === 0) {
        return `${indent}<figure id="${escapeXmlAttr(id)}"${srcAttr} alt="${escapeXmlAttr(alt)}"/>`;
      }
      return (
        `${indent}<figure id="${escapeXmlAttr(id)}"${srcAttr} alt="${escapeXmlAttr(alt)}">\n` +
        `${innerLines.join('\n')}\n` +
        `${indent}</figure>`
      );
    }

    case 'table': {
      const id = ids.claim(attrs.id as string | undefined, 'tbl');
      const caption =
        typeof attrs.caption === 'string' && attrs.caption.trim()
          ? `${indent}  <caption>${escapeXml(attrs.caption.trim())}</caption>\n`
          : '';
      const rows = node.content ?? [];
      if (rows.length === 0) return '';

      const firstRow = rows[0]!;
      const hasHeaderRow = (firstRow.content ?? []).some((c) => c.type === 'tableHeader');
      const headerCells = hasHeaderRow ? (firstRow.content ?? []) : (firstRow.content ?? []);
      const bodyRows = hasHeaderRow ? rows.slice(1) : rows;

      const columnsXml = headerCells
        .map((cell) => {
          const rawAlign = String(cell.attrs?.align ?? 'left') as TableAlign;
          const align: TableAlign = ALLOWED_ALIGNS.has(rawAlign) ? rawAlign : 'left';
          const text = (cell.content ?? []).map((p) => pmTextContent(p)).join(' ');
          return `${indent}    <column align="${align}">${escapeXml(text)}</column>`;
        })
        .join('\n');

      const bodyXml = bodyRows
        .map((row) => {
          const cellsXml = (row.content ?? [])
            .map((cell) => {
              const inner = (cell.content ?? []).map((p) => pmInlinesToXml(p.content)).join(' ');
              return `${indent}    <cell>${inner}</cell>`;
            })
            .join('\n');
          return `${indent}  <row>\n${cellsXml}\n${indent}  </row>`;
        })
        .join('\n');

      return (
        `${indent}<table id="${escapeXmlAttr(id)}">\n` +
        caption +
        `${indent}  <columns>\n${columnsXml}\n${indent}  </columns>\n` +
        (bodyXml ? `${bodyXml}\n` : '') +
        `${indent}</table>`
      );
    }

    case 'chart': {
      const id = ids.claim(attrs.id as string | undefined, 'chart');
      const allowedTypes = ['bar', 'line', 'area', 'pie', 'scatter'];
      const rawType = String(attrs.chartType ?? 'bar');
      const chartType = allowedTypes.includes(rawType) ? rawType : 'bar';
      const unitAttr =
        typeof attrs.unit === 'string' && attrs.unit.trim()
          ? ` unit="${escapeXmlAttr(attrs.unit.trim())}"`
          : '';
      const lines: string[] = [];
      if (typeof attrs.title === 'string' && attrs.title.trim()) {
        lines.push(`${indent}  <title>${escapeXml(attrs.title.trim())}</title>`);
      }
      if (typeof attrs.caption === 'string' && attrs.caption.trim()) {
        lines.push(`${indent}  <caption>${escapeXml(attrs.caption.trim())}</caption>`);
      }
      const series = Array.isArray(attrs.series) ? (attrs.series as ChartSeries[]) : [];
      for (const s of series) {
        const points = (s.points ?? [])
          .map(
            (pt) =>
              `${indent}    <point label="${escapeXmlAttr(String(pt.label ?? ''))}" value="${escapeXmlAttr(String(pt.value ?? 0))}"/>`,
          )
          .join('\n');
        if (points) {
          lines.push(
            `${indent}  <series name="${escapeXmlAttr(String(s.name ?? 'Series'))}">\n${points}\n${indent}  </series>`,
          );
        }
      }
      if (series.length === 0) {
        lines.push(
          `${indent}  <series name="Series">\n${indent}    <point label="A" value="0"/>\n${indent}  </series>`,
        );
      }
      return (
        `${indent}<chart id="${escapeXmlAttr(id)}" type="${chartType}"${unitAttr}>\n` +
        `${lines.join('\n')}\n` +
        `${indent}</chart>`
      );
    }

    case 'callout': {
      const id = ids.claim(attrs.id as string | undefined, 'callout');
      const rawKind = String(attrs.kind ?? 'note') as CalloutKind;
      const kind: CalloutKind = ALLOWED_CALLOUT_KINDS.has(rawKind) ? rawKind : 'note';
      const titleLine =
        typeof attrs.title === 'string' && attrs.title.trim()
          ? `${indent}  <title>${escapeXml(attrs.title.trim())}</title>\n`
          : '';
      const paras = (node.content ?? [])
        .filter((c) => c.type === 'paragraph')
        .map((p) => `${indent}  <paragraph>${pmInlinesToXml(p.content)}</paragraph>`);
      if (paras.length === 0) {
        paras.push(`${indent}  <paragraph></paragraph>`);
      }
      return (
        `${indent}<callout id="${escapeXmlAttr(id)}" kind="${kind}">\n` +
        titleLine +
        `${paras.join('\n')}\n` +
        `${indent}</callout>`
      );
    }

    case 'definition': {
      const id = ids.claim(attrs.id as string | undefined, 'def');
      const term = typeof attrs.term === 'string' ? attrs.term : '';
      const meaningXml = pmInlinesToXml(node.content);
      return (
        `${indent}<definition id="${escapeXmlAttr(id)}">\n` +
        `${indent}  <term>${escapeXml(term)}</term>\n` +
        `${indent}  <meaning>${meaningXml}</meaning>\n` +
        `${indent}</definition>`
      );
    }

    case 'mathBlock': {
      const id = ids.claim(attrs.id as string | undefined, 'math');
      const capAttr =
        typeof attrs.caption === 'string' && attrs.caption.trim()
          ? ` caption="${escapeXmlAttr(attrs.caption.trim())}"`
          : '';
      return `${indent}<math id="${escapeXmlAttr(id)}"${capAttr}>${escapeXml(String(attrs.content ?? ''))}</math>`;
    }

    case 'blockquote': {
      const id = ids.claim(attrs.id as string | undefined, 'quote');
      const paras = (node.content ?? [])
        .filter((c) => c.type === 'paragraph')
        .map((p) => `${indent}  <paragraph>${pmInlinesToXml(p.content)}</paragraph>`);
      if (paras.length === 0) {
        const inline = pmInlinesToXml(node.content);
        paras.push(`${indent}  <paragraph>${inline}</paragraph>`);
      }
      const attrLine =
        typeof attrs.attribution === 'string' && attrs.attribution.trim()
          ? `\n${indent}  <attribution>${escapeXml(attrs.attribution.trim())}</attribution>`
          : '';
      return `${indent}<quote id="${escapeXmlAttr(id)}">\n${paras.join('\n')}${attrLine}\n${indent}</quote>`;
    }

    default:
      return '';
  }
}

interface SectionBucket {
  id: string;
  level: number;
  heading: string;
  blocks: JSONContent[];
  subsections: SectionBucket[];
}

function serializeSection(sec: SectionBucket, ids: IdAllocator, indent: string): string {
  const id = ids.claim(sec.id, 'section');
  const lines: string[] = [`${indent}<section id="${escapeXmlAttr(id)}">`];
  lines.push(`${indent}  <heading>${escapeXml(sec.heading)}</heading>`);

  for (const blk of sec.blocks) {
    const xml = serializeBlock(blk, ids, `${indent}  `);
    if (xml) lines.push(xml);
  }
  for (const sub of sec.subsections) {
    lines.push(serializeSection(sub, ids, `${indent}  `));
  }

  lines.push(`${indent}</section>`);
  return lines.join('\n');
}

function groupIntoSections(topLevel: JSONContent[]): SectionBucket[] {
  const roots: SectionBucket[] = [];
  const stack: SectionBucket[] = [];

  for (const node of topLevel) {
    if (!node) continue;
    if (node.type === 'heading') {
      const rawLevel = Number(node.attrs?.level ?? 2);
      const level = Math.min(4, Math.max(2, Number.isFinite(rawLevel) ? rawLevel : 2));
      const heading = pmTextContent(node).trim() || 'Untitled Section';
      const bucket: SectionBucket = {
        id: typeof node.attrs?.id === 'string' ? node.attrs.id : '',
        level,
        heading,
        blocks: [],
        subsections: [],
      };

      while (stack.length > 0 && stack[stack.length - 1]!.level >= level) {
        stack.pop();
      }
      if (stack.length === 0) {
        roots.push(bucket);
      } else {
        stack[stack.length - 1]!.subsections.push(bucket);
      }
      stack.push(bucket);
    } else {
      if (stack.length === 0) {
        const implicit: SectionBucket = {
          id: 'overview',
          level: 2,
          heading: 'Overview',
          blocks: [],
          subsections: [],
        };
        roots.push(implicit);
        stack.push(implicit);
      }
      stack[stack.length - 1]!.blocks.push(node);
    }
  }

  if (roots.length === 0) {
    roots.push({
      id: 'overview',
      level: 2,
      heading: 'Overview',
      blocks: [{ type: 'paragraph', attrs: { id: 'p-1' } }],
      subsections: [],
    });
  }

  return roots;
}

export function proseMirrorToXml(
  doc: JSONContent,
  meta: DocumentMetaState,
  references: Reference[] = [],
): string {
  const ids = new IdAllocator();
  const docId = meta.id ? ids.claim(meta.id, 'doc') : '';
  const lang = meta.lang?.trim() || 'en';
  const idAttr = docId ? ` id="${escapeXmlAttr(docId)}"` : '';

  const lines: string[] = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    `<document version="1.0"${idAttr} lang="${escapeXmlAttr(lang)}">`,
    `  <title>${escapeXml(meta.title?.trim() || 'Untitled Document')}</title>`,
  ];

  if (meta.subtitle && meta.subtitle.trim()) {
    lines.push(`  <subtitle>${escapeXml(meta.subtitle.trim())}</subtitle>`);
  }

  if (meta.summary && meta.summary.length > 0) {
    const summaryPm = inlinesToPM(meta.summary);
    const summaryXml = pmInlinesToXml(summaryPm);
    if (summaryXml) {
      lines.push(`  <summary>${summaryXml}</summary>`);
    }
  }

  const metaLines: string[] = [];
  for (const author of meta.authors ?? []) {
    if (author.trim()) metaLines.push(`    <author>${escapeXml(author.trim())}</author>`);
  }
  for (const tag of meta.tags ?? []) {
    if (tag.trim()) metaLines.push(`    <tag>${escapeXml(tag.trim())}</tag>`);
  }
  if (meta.status && ALLOWED_STATUSES.has(meta.status)) {
    metaLines.push(`    <status>${escapeXml(meta.status)}</status>`);
  }
  if (meta.created && meta.created.trim()) {
    metaLines.push(`    <created>${escapeXml(meta.created.trim())}</created>`);
  }
  if (meta.updated && meta.updated.trim()) {
    metaLines.push(`    <updated>${escapeXml(meta.updated.trim())}</updated>`);
  }
  if (metaLines.length > 0) {
    lines.push('  <meta>', ...metaLines, '  </meta>');
  }

  const sections = groupIntoSections(doc.content ?? []);
  for (const sec of sections) {
    lines.push(serializeSection(sec, ids, '  '));
  }

  if (references.length > 0) {
    const refsId = ids.claim('refs', 'refs');
    lines.push(`  <references id="${escapeXmlAttr(refsId)}">`);
    for (const ref of references) {
      const refId = ids.claim(ref.id, 'ref');
      lines.push(`    <reference id="${escapeXmlAttr(refId)}">`);
      lines.push(`      <title>${escapeXml(ref.title || refId)}</title>`);
      if (ref.authors && ref.authors.trim()) {
        lines.push(`      <authors>${escapeXml(ref.authors.trim())}</authors>`);
      }
      if (ref.url && isSafeHref(ref.url)) {
        lines.push(`      <url>${escapeXml(ref.url.trim())}</url>`);
      }
      if (ref.year && ref.year.trim()) {
        lines.push(`      <year>${escapeXml(ref.year.trim())}</year>`);
      }
      if (ref.note && ref.note.trim()) {
        lines.push(`      <note>${escapeXml(ref.note.trim())}</note>`);
      }
      lines.push('    </reference>');
    }
    lines.push('  </references>');
  }

  lines.push('</document>');
  return lines.join('\n');
}

// Re-export unused types helper for external clarity
export type { Section };
