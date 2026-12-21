import type {
  Block,
  CalloutKind,
  ChartType,
  DiagramFormat,
  DocumentAST,
  GlobalGlossaryEntry,
  Inline,
  Manifest,
  ReaderAnnotation,
  ReaderHeaderOptions,
  RenderInput,
  RenderOptions,
  Section,
  TableAlign,
} from './types';

// eslint-disable-next-line no-control-regex
const CONTROL_CHAR_RE = /[\u0000-\u001f\u007f]/;
const WHITESPACE_RE = /\s/;
const SAFE_SEGMENT_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const SAFE_FRAGMENT_RE = /^#[A-Za-z0-9._~:/?#[\]@!$&'()*+,;=-]*$/;
const SAFE_LANG_CLASS_RE = /^[A-Za-z0-9_+.#-]+$/;

const ALLOWED_TOP_LEVEL_KEYS = new Set([
  'version',
  'id',
  'lang',
  'title',
  'subtitle',
  'summary',
  'meta',
  'sections',
  'references',
]);

const CALLOUT_KINDS = new Set<CalloutKind>([
  'note',
  'tip',
  'warning',
  'caution',
  'important',
]);

const DIAGRAM_FORMATS = new Set<DiagramFormat>(['ascii', 'mermaid', 'dot']);
const TABLE_ALIGNS = new Set<TableAlign>(['left', 'center', 'right']);
const CHART_TYPES = new Set<ChartType>(['bar', 'line', 'area', 'pie', 'scatter']);

const MAX_SECTION_DEPTH = 16;
const MAX_INLINE_DEPTH = 32;

export class ValidationError extends Error {
  readonly code: string;
  readonly path: string;

  constructor(message: string, path = '$', code = 'INVALID_AST') {
    super(`${path}: ${message}`);
    this.name = 'ValidationError';
    this.code = code;
    this.path = path;
  }
}

/**
 * Escapes HTML special characters for safe shell assembly (title, lang, CSP).
 */
export function escapeHtml(str: string): string {
  return str
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}

/**
 * Validates and sanitizes a hyperlink href.
 * Allows only https:, http:, mailto:, and #fragment.
 * Blocks javascript:, vbscript:, data:, control chars, whitespace obfuscation,
 * backslashes, and protocol-relative URLs.
 */
export function sanitizeHref(url: string | null | undefined): string | null {
  if (typeof url !== 'string') {
    return null;
  }
  if (CONTROL_CHAR_RE.test(url)) {
    return null;
  }

  const trimmed = url.trim();
  if (trimmed.length === 0) {
    return null;
  }
  if (trimmed.includes('\\')) {
    return null;
  }

  if (trimmed.startsWith('#')) {
    if (WHITESPACE_RE.test(trimmed)) {
      return null;
    }
    return SAFE_FRAGMENT_RE.test(trimmed) ? trimmed : null;
  }

  if (trimmed.startsWith('//')) {
    return null;
  }

  // Disallow whitespace inside the scheme portion (e.g. "java script:")
  const colonIdx = trimmed.indexOf(':');
  if (colonIdx === -1) {
    return null;
  }
  const schemePart = trimmed.slice(0, colonIdx);
  if (!/^[A-Za-z][A-Za-z0-9+.-]*$/.test(schemePart)) {
    return null;
  }

  const lowerScheme = schemePart.toLowerCase();
  if (lowerScheme !== 'https' && lowerScheme !== 'http' && lowerScheme !== 'mailto') {
    return null;
  }

  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return null;
  }

  if (parsed.protocol === 'https:' || parsed.protocol === 'http:') {
    if (parsed.hostname.length === 0) {
      return null;
    }
    return parsed.toString();
  }

  if (parsed.protocol === 'mailto:') {
    if (parsed.pathname.length === 0 || WHITESPACE_RE.test(trimmed)) {
      return null;
    }
    return parsed.toString();
  }

  return null;
}

/**
 * Validates and sanitizes a reader-header navigation href.
 * Allows https:, http:, or a single-leading-slash relative path starting with /
 * (and NOT //, no \, no control chars, no whitespace obfuscation).
 */
export function sanitizeHeaderHref(url: string | null | undefined): string | null {
  if (typeof url !== 'string') {
    return null;
  }
  if (CONTROL_CHAR_RE.test(url)) {
    return null;
  }

  const trimmed = url.trim();
  if (trimmed.length === 0 || trimmed.includes('\\') || WHITESPACE_RE.test(trimmed)) {
    return null;
  }

  if (trimmed.startsWith('/')) {
    if (trimmed.startsWith('//')) {
      return null;
    }
    try {
      const parsed = new URL(trimmed, 'https://alexandria.invalid');
      if (
        parsed.origin !== 'https://alexandria.invalid' ||
        !parsed.pathname.startsWith('/') ||
        parsed.pathname.startsWith('//')
      ) {
        return null;
      }
      return `${parsed.pathname}${parsed.search}${parsed.hash}`;
    } catch {
      return null;
    }
  }

  const colonIdx = trimmed.indexOf(':');
  if (colonIdx === -1) {
    return null;
  }
  const schemePart = trimmed.slice(0, colonIdx);
  if (!/^[A-Za-z][A-Za-z0-9+.-]*$/.test(schemePart)) {
    return null;
  }

  const lowerScheme = schemePart.toLowerCase();
  if (lowerScheme !== 'https' && lowerScheme !== 'http') {
    return null;
  }

  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return null;
  }

  if (
    (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') ||
    parsed.hostname.length === 0
  ) {
    return null;
  }

  return parsed.toString();
}

/**
 * Validates and resolves an asset src path against baseUrl.
 * Allows only safe relative paths (no .., no leading /, no scheme, safe characters).
 */
export function sanitizeAssetSrc(
  src: string | null | undefined,
  baseUrl = '',
): string | null {
  if (typeof src !== 'string' || src.length === 0) {
    return null;
  }
  if (CONTROL_CHAR_RE.test(src) || WHITESPACE_RE.test(src)) {
    return null;
  }
  if (src.startsWith('/') || src.endsWith('/') || src.includes('\\') || src.includes(':')) {
    return null;
  }
  if (src.includes('?') || src.includes('#') || src.includes('%')) {
    return null;
  }

  const segments = src.split('/');
  if (segments.length === 0) {
    return null;
  }
  for (const segment of segments) {
    if (segment === '' || segment === '.' || segment === '..') {
      return null;
    }
    if (!SAFE_SEGMENT_RE.test(segment)) {
      return null;
    }
  }

  const cleanSrc = segments.join('/');
  if (typeof baseUrl !== 'string' || baseUrl.length === 0) {
    return cleanSrc;
  }

  if (CONTROL_CHAR_RE.test(baseUrl) || WHITESPACE_RE.test(baseUrl)) {
    return null;
  }
  if (baseUrl.includes('\\') || baseUrl.includes('?') || baseUrl.includes('#')) {
    return null;
  }

  const normalizedBase = baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`;

  // Root-relative base URL (e.g., /api/v1/documents/doc_id/versions/1/assets/)
  if (normalizedBase.startsWith('/')) {
    if (normalizedBase.startsWith('//') || normalizedBase.includes(':')) {
      return null;
    }
    const baseSegments = normalizedBase.slice(1, -1).split('/');
    if (baseSegments.length === 1 && baseSegments[0] === '') {
      return `/${cleanSrc}`;
    }
    for (const seg of baseSegments) {
      if (seg === '' || seg === '.' || seg === '..' || !SAFE_SEGMENT_RE.test(seg)) {
        return null;
      }
    }
    return `${normalizedBase}${cleanSrc}`;
  }

  // Absolute http/https base URL
  if (normalizedBase.includes(':')) {
    let parsedBase: URL;
    let resolved: URL;
    try {
      parsedBase = new URL(normalizedBase);
      if (parsedBase.protocol !== 'https:' && parsedBase.protocol !== 'http:') {
        return null;
      }
      if (parsedBase.hostname.length === 0 || parsedBase.search || parsedBase.hash) {
        return null;
      }
      resolved = new URL(cleanSrc, parsedBase);
    } catch {
      return null;
    }
    if (
      resolved.origin !== parsedBase.origin ||
      !resolved.pathname.startsWith(parsedBase.pathname)
    ) {
      return null;
    }
    return resolved.toString();
  }

  // Relative base URL
  const relSegments = normalizedBase.slice(0, -1).split('/');
  for (const seg of relSegments) {
    if (seg === '' || seg === '.' || seg === '..' || !SAFE_SEGMENT_RE.test(seg)) {
      return null;
    }
  }
  return `${normalizedBase}${cleanSrc}`;
}

/**
 * Sanitizes a code block language identifier for safe use in CSS class names.
 */
export function sanitizeLanguageClass(lang: string | null | undefined): string | null {
  if (typeof lang !== 'string') {
    return null;
  }
  const trimmed = lang.trim();
  if (trimmed.length === 0 || !SAFE_LANG_CLASS_RE.test(trimmed)) {
    return null;
  }
  return trimmed.toLowerCase();
}

/**
 * Builds a safe fragment href for internal document references (e.g., cite/term).
 */
export function safeFragmentHref(id: string, prefix = ''): string {
  return `#${prefix}${encodeURIComponent(id)}`;
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function assertString(value: unknown, path: string): string {
  if (typeof value !== 'string') {
    throw new ValidationError('expected string', path);
  }
  return value;
}

function assertNonEmptyString(value: unknown, path: string): string {
  const s = assertString(value, path);
  if (s.trim().length === 0) {
    throw new ValidationError('expected non-empty string', path);
  }
  return s;
}

function assertNullableString(value: unknown, path: string): string | null {
  if (value === null || value === undefined) {
    return null;
  }
  return assertString(value, path);
}

function assertStringArray(value: unknown, path: string): string[] {
  if (!Array.isArray(value)) {
    throw new ValidationError('expected array of strings', path);
  }
  return value.map((item, idx) => assertString(item, `${path}[${idx}]`));
}

function validateInlineArray(value: unknown, path: string, depth: number): Inline[] {
  if (!Array.isArray(value)) {
    throw new ValidationError('expected array of inline nodes', path);
  }
  if (depth > MAX_INLINE_DEPTH) {
    throw new ValidationError('inline nesting exceeds maximum depth', path);
  }
  return value.map((item, idx) => validateInline(item, `${path}[${idx}]`, depth));
}

function validateInline(value: unknown, path: string, depth: number): Inline {
  if (!isPlainObject(value)) {
    throw new ValidationError('expected inline node object', path);
  }
  const type = value.type;
  switch (type) {
    case 'text':
      return { type: 'text', text: assertString(value.text, `${path}.text`) };
    case 'code':
      return { type: 'code', text: assertString(value.text, `${path}.text`) };
    case 'math':
      return { type: 'math', text: assertString(value.text, `${path}.text`) };
    case 'strong':
      return {
        type: 'strong',
        children: validateInlineArray(value.children, `${path}.children`, depth + 1),
      };
    case 'em':
      return {
        type: 'em',
        children: validateInlineArray(value.children, `${path}.children`, depth + 1),
      };
    case 'strike':
      return {
        type: 'strike',
        children: validateInlineArray(value.children, `${path}.children`, depth + 1),
      };
    case 'link':
      return {
        type: 'link',
        href: assertString(value.href, `${path}.href`),
        title: assertNullableString(value.title, `${path}.title`),
        text: assertString(value.text, `${path}.text`),
      };
    case 'cite':
      return {
        type: 'cite',
        ref: assertString(value.ref, `${path}.ref`),
        text: assertString(value.text, `${path}.text`),
      };
    case 'term':
      return {
        type: 'term',
        ref: assertNullableString(value.ref, `${path}.ref`),
        text: assertString(value.text, `${path}.text`),
      };
    default:
      throw new ValidationError(`unknown inline type: ${String(type)}`, `${path}.type`);
  }
}

function validateInlineParagraphList(value: unknown, path: string): Inline[][] {
  if (!Array.isArray(value)) {
    throw new ValidationError('expected array of inline arrays', path);
  }
  return value.map((para, idx) => validateInlineArray(para, `${path}[${idx}]`, 0));
}

function validateSection(value: unknown, path: string, depth: number): Section {
  if (depth > MAX_SECTION_DEPTH) {
    throw new ValidationError('section nesting exceeds maximum depth', path);
  }
  if (!isPlainObject(value)) {
    throw new ValidationError('expected section object', path);
  }
  if (value.type !== 'section') {
    throw new ValidationError('expected type "section"', `${path}.type`);
  }
  if (!Array.isArray(value.children)) {
    throw new ValidationError('expected children array', `${path}.children`);
  }
  return {
    type: 'section',
    id: assertString(value.id, `${path}.id`),
    heading: assertString(value.heading, `${path}.heading`),
    children: value.children.map((child, idx) =>
      validateBlock(child, `${path}.children[${idx}]`, depth + 1),
    ),
  };
}

function validateBlock(value: unknown, path: string, sectionDepth: number): Block {
  if (!isPlainObject(value)) {
    throw new ValidationError('expected block object', path);
  }
  const type = value.type;
  const id = assertString(value.id, `${path}.id`);

  switch (type) {
    case 'section':
      return validateSection(value, path, sectionDepth);

    case 'paragraph':
      return {
        type: 'paragraph',
        id,
        children: validateInlineArray(value.children, `${path}.children`, 0),
      };

    case 'list':
      if (typeof value.ordered !== 'boolean') {
        throw new ValidationError('expected boolean', `${path}.ordered`);
      }
      return {
        type: 'list',
        id,
        ordered: value.ordered,
        items: validateInlineParagraphList(value.items, `${path}.items`),
      };

    case 'comparison':
      return {
        type: 'comparison',
        id,
        label: assertNullableString(value.label, `${path}.label`),
        plain: validateInlineArray(value.plain, `${path}.plain`, 0),
        technical: validateInlineArray(value.technical, `${path}.technical`, 0),
      };

    case 'code':
      return {
        type: 'code',
        id,
        language: assertNullableString(value.language, `${path}.language`),
        filename: assertNullableString(value.filename, `${path}.filename`),
        caption: assertNullableString(value.caption, `${path}.caption`),
        content: assertString(value.content, `${path}.content`),
      };

    case 'figure': {
      let diagram: { format: DiagramFormat; content: string } | null = null;
      if (value.diagram !== null && value.diagram !== undefined) {
        if (!isPlainObject(value.diagram)) {
          throw new ValidationError('expected diagram object or null', `${path}.diagram`);
        }
        const format = value.diagram.format;
        if (typeof format !== 'string' || !DIAGRAM_FORMATS.has(format as DiagramFormat)) {
          throw new ValidationError(
            `invalid diagram format: ${String(format)}`,
            `${path}.diagram.format`,
          );
        }
        diagram = {
          format: format as DiagramFormat,
          content: assertString(value.diagram.content, `${path}.diagram.content`),
        };
      }
      const caption =
        value.caption === null || value.caption === undefined
          ? null
          : validateInlineArray(value.caption, `${path}.caption`, 0);
      return {
        type: 'figure',
        id,
        src: assertNullableString(value.src, `${path}.src`),
        alt: assertString(value.alt, `${path}.alt`),
        caption,
        diagram,
      };
    }

    case 'table': {
      if (!Array.isArray(value.columns)) {
        throw new ValidationError('expected columns array', `${path}.columns`);
      }
      const columns = value.columns.map((col, idx) => {
        if (!isPlainObject(col)) {
          throw new ValidationError('expected column object', `${path}.columns[${idx}]`);
        }
        const align = col.align;
        if (typeof align !== 'string' || !TABLE_ALIGNS.has(align as TableAlign)) {
          throw new ValidationError(
            `invalid column align: ${String(align)}`,
            `${path}.columns[${idx}].align`,
          );
        }
        return {
          label: assertString(col.label, `${path}.columns[${idx}].label`),
          align: align as TableAlign,
        };
      });
      if (!Array.isArray(value.rows)) {
        throw new ValidationError('expected rows array', `${path}.rows`);
      }
      const rows = value.rows.map((row, rIdx) => {
        if (!Array.isArray(row)) {
          throw new ValidationError('expected row array', `${path}.rows[${rIdx}]`);
        }
        return row.map((cell, cIdx) =>
          validateInlineArray(cell, `${path}.rows[${rIdx}][${cIdx}]`, 0),
        );
      });
      return {
        type: 'table',
        id,
        caption: assertNullableString(value.caption, `${path}.caption`),
        columns,
        rows,
      };
    }

    case 'chart': {
      const chartType = value.chart_type;
      if (typeof chartType !== 'string' || !CHART_TYPES.has(chartType as ChartType)) {
        throw new ValidationError(
          `invalid chart_type: ${String(chartType)}`,
          `${path}.chart_type`,
        );
      }
      if (!Array.isArray(value.series)) {
        throw new ValidationError('expected series array', `${path}.series`);
      }
      const series = value.series.map((s, sIdx) => {
        if (!isPlainObject(s)) {
          throw new ValidationError('expected series object', `${path}.series[${sIdx}]`);
        }
        if (!Array.isArray(s.points)) {
          throw new ValidationError(
            'expected points array',
            `${path}.series[${sIdx}].points`,
          );
        }
        const points = s.points.map((pt, pIdx) => {
          if (!isPlainObject(pt)) {
            throw new ValidationError(
              'expected point object',
              `${path}.series[${sIdx}].points[${pIdx}]`,
            );
          }
          if (typeof pt.value !== 'number' || !Number.isFinite(pt.value)) {
            throw new ValidationError(
              'expected finite number',
              `${path}.series[${sIdx}].points[${pIdx}].value`,
            );
          }
          return {
            label: assertString(pt.label, `${path}.series[${sIdx}].points[${pIdx}].label`),
            value: pt.value,
          };
        });
        return {
          name: assertString(s.name, `${path}.series[${sIdx}].name`),
          points,
        };
      });
      return {
        type: 'chart',
        id,
        chart_type: chartType as ChartType,
        title: assertNullableString(value.title, `${path}.title`),
        caption: assertNullableString(value.caption, `${path}.caption`),
        unit: assertNullableString(value.unit, `${path}.unit`),
        series,
      };
    }

    case 'callout': {
      const kind = value.kind;
      if (typeof kind !== 'string' || !CALLOUT_KINDS.has(kind as CalloutKind)) {
        throw new ValidationError(`invalid callout kind: ${String(kind)}`, `${path}.kind`);
      }
      return {
        type: 'callout',
        id,
        kind: kind as CalloutKind,
        title: assertNullableString(value.title, `${path}.title`),
        paragraphs: validateInlineParagraphList(value.paragraphs, `${path}.paragraphs`),
      };
    }

    case 'definition':
      return {
        type: 'definition',
        id,
        term: assertString(value.term, `${path}.term`),
        meaning: validateInlineArray(value.meaning, `${path}.meaning`, 0),
      };

    case 'quote':
      return {
        type: 'quote',
        id,
        paragraphs: validateInlineParagraphList(value.paragraphs, `${path}.paragraphs`),
        attribution: assertNullableString(value.attribution, `${path}.attribution`),
      };

    case 'math': {
      const display = value.display === 'inline' ? 'inline' : 'block';
      return {
        type: 'math',
        id,
        content: assertString(value.content, `${path}.content`),
        caption: assertNullableString(value.caption, `${path}.caption`),
        display,
      };
    }

    default:
      throw new ValidationError(`unknown block type: ${String(type)}`, `${path}.type`);
  }
}

/**
 * Validates an untrusted value against the Alexandria AST v1.0 schema.
 * Throws ValidationError if malformed.
 */
export function validateAst(input: unknown): DocumentAST {
  if (!isPlainObject(input)) {
    throw new ValidationError('expected document object', '$');
  }

  for (const key of Object.keys(input)) {
    if (!ALLOWED_TOP_LEVEL_KEYS.has(key)) {
      throw new ValidationError(`unexpected property "${key}"`, `$.${key}`);
    }
  }

  if (input.version !== '1.0') {
    throw new ValidationError('expected version "1.0"', '$.version');
  }

  const id = assertNonEmptyString(input.id, '$.id');
  const lang = assertString(input.lang, '$.lang');
  const title = assertString(input.title, '$.title');
  const subtitle = assertNullableString(input.subtitle, '$.subtitle');

  const summary =
    input.summary === null || input.summary === undefined
      ? null
      : validateInlineArray(input.summary, '$.summary', 0);

  let meta: DocumentAST['meta'];
  if (input.meta !== undefined) {
    if (!isPlainObject(input.meta)) {
      throw new ValidationError('expected meta object', '$.meta');
    }
    meta = {
      authors:
        input.meta.authors === undefined
          ? undefined
          : assertStringArray(input.meta.authors, '$.meta.authors'),
      tags:
        input.meta.tags === undefined
          ? undefined
          : assertStringArray(input.meta.tags, '$.meta.tags'),
      status:
        input.meta.status === undefined
          ? undefined
          : assertNullableString(input.meta.status, '$.meta.status'),
      created:
        input.meta.created === undefined
          ? undefined
          : assertNullableString(input.meta.created, '$.meta.created'),
      updated:
        input.meta.updated === undefined
          ? undefined
          : assertNullableString(input.meta.updated, '$.meta.updated'),
    };
  }

  if (!Array.isArray(input.sections)) {
    throw new ValidationError('expected sections array', '$.sections');
  }
  const sections = input.sections.map((section, idx) =>
    validateSection(section, `$.sections[${idx}]`, 0),
  );

  let references: DocumentAST['references'];
  if (input.references !== undefined) {
    if (!Array.isArray(input.references)) {
      throw new ValidationError('expected references array', '$.references');
    }
    references = input.references.map((ref, idx) => {
      if (!isPlainObject(ref)) {
        throw new ValidationError('expected reference object', `$.references[${idx}]`);
      }
      return {
        id: assertString(ref.id, `$.references[${idx}].id`),
        title: assertString(ref.title, `$.references[${idx}].title`),
        authors:
          ref.authors === undefined
            ? undefined
            : assertNullableString(ref.authors, `$.references[${idx}].authors`),
        url:
          ref.url === undefined
            ? undefined
            : assertNullableString(ref.url, `$.references[${idx}].url`),
        year:
          ref.year === undefined
            ? undefined
            : assertNullableString(ref.year, `$.references[${idx}].year`),
        note:
          ref.note === undefined
            ? undefined
            : assertNullableString(ref.note, `$.references[${idx}].note`),
      };
    });
  }

  return {
    version: '1.0',
    id,
    lang,
    title,
    subtitle,
    summary,
    meta,
    sections,
    references,
  };
}

function normalizeNonNegativeInt(value: unknown): number | null {
  if (typeof value !== 'number' || !Number.isFinite(value) || !Number.isInteger(value)) {
    return null;
  }
  return value >= 0 ? value : null;
}

function normalizeOptionalLabel(value: unknown): string | null {
  if (typeof value !== 'string') {
    return null;
  }
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
}

function normalizeReaderHeader(value: unknown, path: string): ReaderHeaderOptions | null {
  if (value === undefined || value === null) {
    return null;
  }
  if (!isPlainObject(value)) {
    throw new ValidationError('expected reader_header object or null', path);
  }
  return {
    back_url: sanitizeHeaderHref(
      typeof value.back_url === 'string' ? value.back_url : null,
    ),
    annotations_url: sanitizeHeaderHref(
      typeof value.annotations_url === 'string' ? value.annotations_url : null,
    ),
    version: normalizeNonNegativeInt(value.version),
    visibility: normalizeOptionalLabel(value.visibility),
    status: normalizeOptionalLabel(value.status),
    annotations_count: normalizeNonNegativeInt(value.annotations_count),
    provenance_label: normalizeOptionalLabel(value.provenance_label),
  };
}

function normalizeReaderAnnotations(value: unknown, path: string): ReaderAnnotation[] {
  if (value === undefined || value === null) {
    return [];
  }
  if (!Array.isArray(value)) {
    throw new ValidationError('expected annotations array or null', path);
  }
  const out: ReaderAnnotation[] = [];
  for (let i = 0; i < value.length; i += 1) {
    const item = value[i];
    if (!isPlainObject(item)) {
      continue;
    }
    const id = normalizeOptionalLabel(item.id);
    const nodeId = normalizeOptionalLabel(item.node_id);
    const body = typeof item.body === 'string' ? item.body.trim() : '';
    if (!id || !nodeId || !body) {
      continue;
    }
    out.push({
      id,
      node_id: nodeId,
      kind: normalizeOptionalLabel(item.kind) ?? 'comment',
      status: normalizeOptionalLabel(item.status) ?? 'open',
      term: normalizeOptionalLabel(item.term),
      title: normalizeOptionalLabel(item.title),
      body,
      anchor_quote: normalizeOptionalLabel(item.anchor_quote),
      author_label: normalizeOptionalLabel(item.author_label),
      origin_label: normalizeOptionalLabel(item.origin_label),
      incorporated_version: normalizeNonNegativeInt(item.incorporated_version),
      created_at: normalizeOptionalLabel(item.created_at),
    });
  }
  return out;
}

/**
 * Normalizes either a RenderInput wrapper ({ ast, manifest, options })
 * or a raw DocumentAST into a validated RenderInput.
 */
function normalizeGlobalGlossary(value: unknown, path: string): GlobalGlossaryEntry[] {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) {
    throw new ValidationError('expected global_glossary array or null', path);
  }
  const out: GlobalGlossaryEntry[] = [];
  for (let i = 0; i < Math.min(value.length, 500); i++) {
    const item = value[i];
    if (!isPlainObject(item)) continue;
    const term = typeof item.term === 'string' ? item.term.trim() : '';
    const definition = typeof item.definition === 'string' ? item.definition.trim() : '';
    if (term.length < 2 || !definition) continue;
    out.push({
      id: typeof item.id === 'string' ? item.id.slice(0, 120) : null,
      term: term.slice(0, 200),
      definition: definition.slice(0, 4000),
    });
  }
  return out;
}

export function normalizeRenderInput(input: unknown): RenderInput {
  if (!isPlainObject(input)) {
    throw new ValidationError('expected object input', '$');
  }

  if ('ast' in input) {
    const ast = validateAst(input.ast);
    let manifest: Manifest | null = null;
    if (input.manifest !== undefined && input.manifest !== null) {
      if (!isPlainObject(input.manifest)) {
        throw new ValidationError('expected manifest object or null', '$.manifest');
      }
      manifest = input.manifest as Manifest;
    }
    let options: RenderOptions = {
      asset_base_url: '',
      interactive: false,
      reader_header: null,
      annotations: [],
      global_glossary: [],
    };
    if (input.options !== undefined && input.options !== null) {
      if (!isPlainObject(input.options)) {
        throw new ValidationError('expected options object', '$.options');
      }
      options = {
        asset_base_url:
          input.options.asset_base_url === undefined
            ? ''
            : assertString(input.options.asset_base_url, '$.options.asset_base_url'),
        interactive:
          input.options.interactive === undefined
            ? false
            : Boolean(input.options.interactive),
        reader_header: normalizeReaderHeader(
          input.options.reader_header,
          '$.options.reader_header',
        ),
        annotations: normalizeReaderAnnotations(
          input.options.annotations,
          '$.options.annotations',
        ),
        global_glossary: normalizeGlobalGlossary(
          input.options.global_glossary,
          '$.options.global_glossary',
        ),
      };
    }
    return { ast, manifest, options };
  }

  return {
    ast: validateAst(input),
    manifest: null,
    options: { asset_base_url: '', interactive: false, reader_header: null, annotations: [], global_glossary: [] },
  };
}
