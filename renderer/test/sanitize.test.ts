import { describe, expect, it } from 'vitest';
import {
  escapeHtml,
  normalizeRenderInput,
  sanitizeAssetSrc,
  sanitizeHeaderHref,
  sanitizeHref,
  validateAst,
  ValidationError,
} from '../src/sanitize';
import { istioMigrationAst } from './istio-fixture';

describe('sanitizeHref', () => {
  it('allows safe https, http, mailto, and fragment links', () => {
    expect(sanitizeHref('https://istio.io/latest/docs/ambient/')).toBe(
      'https://istio.io/latest/docs/ambient/',
    );
    expect(sanitizeHref('http://example.com/path?a=1#top')).toBe(
      'http://example.com/path?a=1#top',
    );
    expect(sanitizeHref('mailto:team@example.com')).toBe('mailto:team@example.com');
    expect(sanitizeHref('#overview')).toBe('#overview');
    expect(sanitizeHref('#ref-ambient')).toBe('#ref-ambient');
    expect(sanitizeHref('  https://example.org  ')).toBe('https://example.org/');
  });

  it('blocks XSS schemes, obfuscation, control chars, and protocol-relative URLs', () => {
    const unsafe = [
      'javascript:alert(1)',
      'JaVaScRiPt:alert(1)',
      'JAVASCRIPT:alert(document.domain)',
      '  javascript:alert(1)',
      'java\tscript:alert(1)',
      'java\nscript:alert(1)',
      'java\rscript:alert(1)',
      'java script:alert(1)',
      '\x00javascript:alert(1)',
      'vbscript:msgbox(1)',
      'data:text/html,<script>alert(1)</script>',
      'DATA:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==',
      'file:///etc/passwd',
      'ftp://example.com/file',
      '//evil.example/xss',
      'https:\\\\evil.example',
      '/relative/path',
      'relative/path',
      'mailto:user@example.com\ncc:evil@example.com',
      '',
      '   ',
      null,
      undefined,
    ];

    for (const candidate of unsafe) {
      expect(sanitizeHref(candidate), `expected null for ${String(candidate)}`).toBeNull();
    }
  });
});

describe('sanitizeAssetSrc', () => {
  it('allows safe relative asset paths and resolves against baseUrl', () => {
    expect(sanitizeAssetSrc('assets/arch.png')).toBe('assets/arch.png');
    expect(sanitizeAssetSrc('diagram_v2.svg')).toBe('diagram_v2.svg');
    expect(sanitizeAssetSrc('img/2026/fig-1.2x.webp')).toBe('img/2026/fig-1.2x.webp');

    expect(
      sanitizeAssetSrc('assets/arch.png', '/api/v1/documents/doc-1/versions/3/assets/'),
    ).toBe('/api/v1/documents/doc-1/versions/3/assets/assets/arch.png');

    expect(
      sanitizeAssetSrc('arch.png', '/api/v1/documents/doc-1/versions/3/assets'),
    ).toBe('/api/v1/documents/doc-1/versions/3/assets/arch.png');

    expect(
      sanitizeAssetSrc('arch.png', 'https://cdn.example.com/docs/v1/'),
    ).toBe('https://cdn.example.com/docs/v1/arch.png');

    expect(sanitizeAssetSrc('arch.png', 'media')).toBe('media/arch.png');
  });

  it('rejects path traversal, absolute paths, URLs, schemes, and unsafe characters', () => {
    const unsafe = [
      '../etc/passwd',
      'assets/../../etc/passwd',
      '..',
      './arch.png',
      'assets/./arch.png',
      '/etc/passwd',
      '//evil.com/img.png',
      'https://evil.com/img.png',
      'http://evil.com/img.png',
      'data:image/svg+xml,<svg onload=alert(1)>',
      'javascript:alert(1)',
      'assets/%2e%2e/secret.png',
      'assets/a\\b.png',
      'assets/img.png?token=1',
      'assets/img.png#frag',
      'assets/img with spaces.png',
      'assets/.hidden.png',
      'assets//double.png',
      'assets/',
      'assets/img.png\x00.txt',
      '',
      null,
      undefined,
    ];

    for (const candidate of unsafe) {
      expect(
        sanitizeAssetSrc(candidate, '/api/v1/assets/'),
        `expected null for ${String(candidate)}`,
      ).toBeNull();
    }
  });

  it('rejects unsafe baseUrl values', () => {
    expect(sanitizeAssetSrc('arch.png', 'javascript:alert(1)')).toBeNull();
    expect(sanitizeAssetSrc('arch.png', '//evil.com/assets/')).toBeNull();
    expect(sanitizeAssetSrc('arch.png', '/api/../secret/')).toBeNull();
    expect(sanitizeAssetSrc('arch.png', 'https://evil.com/a?q=1')).toBeNull();
  });
});

describe('sanitizeHeaderHref', () => {
  it('allows safe https, http, and single-leading-slash relative paths', () => {
    expect(sanitizeHeaderHref('/documents/foo')).toBe('/documents/foo');
    expect(sanitizeHeaderHref('/documents/foo#annotations')).toBe(
      '/documents/foo#annotations',
    );
    expect(sanitizeHeaderHref('/documents/foo?tab=notes#top')).toBe(
      '/documents/foo?tab=notes#top',
    );
    expect(sanitizeHeaderHref('/')).toBe('/');
    expect(sanitizeHeaderHref('https://alexandria.example/documents/foo')).toBe(
      'https://alexandria.example/documents/foo',
    );
    expect(sanitizeHeaderHref('http://localhost:4000/documents/foo')).toBe(
      'http://localhost:4000/documents/foo',
    );
  });

  it('blocks protocol-relative URLs, dangerous schemes, backslashes, control chars, and whitespace obfuscation', () => {
    const unsafe = [
      '//evil.com',
      '//evil.com/documents/foo',
      '///evil.com',
      '/\\evil.com',
      'javascript:alert(1)',
      'JaVaScRiPt:alert(1)',
      'java\tscript:alert(1)',
      'java\nscript:alert(1)',
      'java script:alert(1)',
      'vbscript:msgbox(1)',
      'data:text/html,<script>alert(1)</script>',
      'mailto:team@example.com',
      'file:///etc/passwd',
      'relative/path',
      '#annotations',
      '/documents/foo bar',
      '/ /evil.com',
      '/documents/foo\x00',
      'https://example.com/a b',
      'https:\\\\evil.com',
      '',
      '   ',
      null,
      undefined,
    ];

    for (const candidate of unsafe) {
      expect(
        sanitizeHeaderHref(candidate),
        `expected null for ${String(candidate)}`,
      ).toBeNull();
    }
  });
});

describe('normalizeRenderInput reader_header', () => {
  it('defaults reader_header to null when absent', () => {
    expect(normalizeRenderInput(istioMigrationAst).options?.reader_header).toBeNull();
    expect(
      normalizeRenderInput({ ast: istioMigrationAst, options: {} }).options
        ?.reader_header,
    ).toBeNull();
  });

  it('normalizes valid fields, drops unsafe URLs, and validates non-negative ints', () => {
    const normalized = normalizeRenderInput({
      ast: istioMigrationAst,
      options: {
        reader_header: {
          back_url: '/documents/istio-migration-proposal',
          annotations_url: 'javascript:alert(1)',
          version: 2,
          visibility: 'shared',
          status: 'review',
          annotations_count: 0,
          provenance_label: '  architecture-assistant  ',
        },
      },
    });

    expect(normalized.options?.reader_header).toEqual({
      back_url: '/documents/istio-migration-proposal',
      annotations_url: null,
      version: 2,
      visibility: 'shared',
      status: 'review',
      annotations_count: 0,
      provenance_label: 'architecture-assistant',
    });

    const clamped = normalizeRenderInput({
      ast: istioMigrationAst,
      options: {
        reader_header: {
          back_url: '//evil.com',
          annotations_url: 'https://example.com/notes',
          version: -1,
          annotations_count: 2.5,
          visibility: '   ',
        },
      },
    });

    expect(clamped.options?.reader_header).toEqual({
      back_url: null,
      annotations_url: 'https://example.com/notes',
      version: null,
      visibility: null,
      status: null,
      annotations_count: null,
      provenance_label: null,
    });

    expect(
      normalizeRenderInput({
        ast: istioMigrationAst,
        options: {
          reader_header: {
            version: Number.NaN,
            annotations_count: Number.POSITIVE_INFINITY,
          },
        },
      }).options?.reader_header,
    ).toMatchObject({ version: null, annotations_count: null });

    expect(() =>
      normalizeRenderInput({
        ast: istioMigrationAst,
        options: { reader_header: 'invalid' },
      }),
    ).toThrow(ValidationError);
  });
});

describe('escapeHtml', () => {
  it('escapes HTML special characters', () => {
    expect(escapeHtml(`<script>alert("x" & 'y')</script>`)).toBe(
      '&lt;script&gt;alert(&quot;x&quot; &amp; &#39;y&#39;)&lt;/script&gt;',
    );
  });
});

describe('validateAst', () => {
  it('accepts a complete valid AST v1.0 document', () => {
    const validated = validateAst(istioMigrationAst);
    expect(validated.id).toBe('istio-migration-proposal');
    expect(validated.sections).toHaveLength(3);
  });

  it('rejects malformed documents cleanly with ValidationError', () => {
    expect(() => validateAst(null)).toThrow(ValidationError);
    expect(() => validateAst({ ...istioMigrationAst, version: '2.0' })).toThrow(
      ValidationError,
    );
    expect(() => validateAst({ ...istioMigrationAst, id: '' })).toThrow(ValidationError);
    expect(() => validateAst({ ...istioMigrationAst, extra: true })).toThrow(
      ValidationError,
    );

    const badChart = structuredClone(istioMigrationAst);
    const evalSection = badChart.sections[1];
    if (!evalSection) throw new Error('missing fixture section');
    evalSection.children.push({
      type: 'chart',
      id: 'bad-chart',
      chart_type: 'bar',
      title: 'Bad',
      caption: null,
      unit: null,
      series: [{ name: 's', points: [{ label: 'a', value: Number.NaN }] }],
    });
    expect(() => validateAst(badChart)).toThrow(ValidationError);

    const badCallout = structuredClone(istioMigrationAst);
    badCallout.sections[0]?.children.push({
      type: 'callout',
      id: 'c-bad',
      // @ts-expect-error testing invalid runtime enum
      kind: 'danger',
      title: null,
      paragraphs: [],
    });
    expect(() => validateAst(badCallout)).toThrow(ValidationError);

    const badDiagram = structuredClone(istioMigrationAst);
    badDiagram.sections[0]?.children.push({
      type: 'figure',
      id: 'f-bad',
      src: null,
      alt: 'svg',
      caption: null,
      // @ts-expect-error testing disallowed raw svg format
      diagram: { format: 'svg', content: '<svg></svg>' },
    });
    expect(() => validateAst(badDiagram)).toThrow(ValidationError);
  });
});
