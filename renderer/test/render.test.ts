import { describe, expect, it } from 'vitest';
import { sanitizeMermaidSvg } from '../src/mermaid';
import { CONTENT_SECURITY_POLICY, renderDocument } from '../src/render';
import type { DocumentAST } from '../src/types';
import { istioMigrationAst } from './istio-fixture';

describe('renderDocument SSR', () => {
  it('renders the full Istio migration AST with strict CSP, inlined CSS, and zero scripts', () => {
    const result = renderDocument({
      ast: istioMigrationAst,
      manifest: {
        document_id: istioMigrationAst.id,
        version: 1,
        provenance: {
          agent: 'claude-code',
          model: 'sonnet-4',
          note: '<script>alert("xss")</script>',
        },
      },
      options: {
        asset_base_url: '/api/v1/documents/istio-migration-proposal/versions/1/assets/',
        interactive: false,
      },
    });

    expect(result.sha256).toMatch(/^[0-9a-f]{64}$/);
    const { html } = result;

    // Full HTML5 shell, strict CSP, no scripts, no external stylesheet links
    expect(html).toContain('<!DOCTYPE html>');
    expect(html).toContain('<html lang="en">');
    expect(html).toContain('<meta charset="utf-8">');
    expect(html).toContain(CONTENT_SECURITY_POLICY.replaceAll("'", '&#39;'));
    expect(html).toContain('<style>');
    expect(html).toContain('.doc-title');
    expect(html).not.toMatch(/<script\b/i);
    expect(html).not.toContain('<!--');
    expect(html).not.toMatch(/fonts\.googleapis\.com/i);

    // Header, metadata, TOC
    expect(html).toContain('Istio Migration Proposal');
    expect(html).toContain('Platform Engineering');
    expect(html).toContain('review');
    expect(html).toContain('aria-label="Table of contents"');

    // Sections & node IDs
    expect(html).toContain('id="overview" data-node-id="overview"');
    expect(html).toContain('id="ambient-mode" data-node-id="ambient-mode"');
    expect(html).toContain('Plain English');
    expect(html).toContain('Technical');
    expect(html).toContain('id="def-ambient" data-node-id="def-ambient"');
    expect(html).toContain('id="def-ztunnel" data-node-id="def-ztunnel"');
    expect(html).toContain('namespace.yaml');
    expect(html).toContain('istio.io/dataplane-mode: ambient');

    // Table, bar chart, ASCII figure, list, callout, quote, references
    expect(html).toContain('Observed proxy overhead per 50-pod worker node');
    expect(html).toContain('class="align-right"');
    expect(html).toContain('Steady-State Mesh Memory per Node');
    expect(html).toContain('<rect');
    expect(html).toContain('diagram-ascii');
    expect(html).toContain('<ol class="doc-list"');
    expect(html).toContain('callout-warning');
    expect(html).toContain('CNI ordering requirement');
    expect(html).toContain('Service Mesh Working Group, 2025');
    expect(html).toContain('id="ref-ref-ambient"');
    expect(html).toContain('href="#ref-ref-ambient"');
    expect(html).toContain('href="#def-ambient"');
    expect(html).toContain('rel="noopener noreferrer"');

    // Provenance footer escaped (Svelte escapes `<` and `&` in text nodes)
    expect(html).toContain('Provenance (untrusted metadata)');
    expect(html).toContain('&lt;script>alert("xss")&lt;/script>');
    expect(html).not.toContain('<script>alert("xss")</script>');
  });

  it('renders every block type, inline type, line chart, nested headings, and all callout kinds', () => {
    const richAst: DocumentAST = {
      version: '1.0',
      id: 'rich-test',
      lang: 'en" onload="alert(1)',
      title: 'XSS <script>Title</script>',
      subtitle: null,
      summary: [{ type: 'text', text: 'Summary text' }],
      sections: [
        {
          type: 'section',
          id: 's1',
          heading: 'Level 2',
          children: [
            {
              type: 'section',
              id: 's1-1',
              heading: 'Level 3',
              children: [
                {
                  type: 'section',
                  id: 's1-1-1',
                  heading: 'Level 4',
                  children: [
                    {
                      type: 'section',
                      id: 's1-1-1-1',
                      heading: 'Level 5',
                      children: [
                        {
                          type: 'section',
                          id: 's1-1-1-1-1',
                          heading: 'Level 6',
                          children: [
                            {
                              type: 'section',
                              id: 's1-1-1-1-1-1',
                              heading: 'Clamped Level 6',
                              children: [],
                            },
                          ],
                        },
                      ],
                    },
                  ],
                },
              ],
            },
            {
              type: 'paragraph',
              id: 'p-inlines',
              children: [
                { type: 'text', text: 'Start ' },
                {
                  type: 'strong',
                  children: [
                    { type: 'em', children: [{ type: 'text', text: 'bold-italic' }] },
                  ],
                },
                { type: 'code', text: '<img src=x onerror=alert(1)>' },
                {
                  type: 'link',
                  href: 'javascript:alert(1)',
                  title: 'evil',
                  text: 'Blocked Link',
                },
                {
                  type: 'link',
                  href: 'mailto:info@example.com',
                  title: null,
                  text: 'Email us',
                },
                { type: 'term', ref: null, text: 'Unlinked term' },
                { type: 'cite', ref: 'ref-1', text: '[1]' },
              ],
            },
            {
              type: 'list',
              id: 'ul-1',
              ordered: false,
              items: [[{ type: 'text', text: 'Bullet A' }]],
            },
            {
              type: 'figure',
              id: 'fig-safe',
              src: 'assets/arch.png',
              alt: 'Architecture image',
              caption: [{ type: 'text', text: 'Safe asset' }],
              diagram: null,
            },
            {
              type: 'figure',
              id: 'fig-unsafe',
              src: '../secret.png',
              alt: 'Blocked image',
              caption: null,
              diagram: null,
            },
            {
              type: 'figure',
              id: 'fig-mermaid',
              src: null,
              alt: 'Mermaid diagram',
              caption: null,
              diagram: {
                format: 'mermaid',
                content: 'graph TD; A-->B; <script>alert(1)</script>',
              },
            },
            {
              type: 'figure',
              id: 'fig-dot',
              src: null,
              alt: 'DOT diagram',
              caption: null,
              diagram: {
                format: 'dot',
                content: 'digraph G { A -> B }',
              },
            },
            {
              type: 'chart',
              id: 'line-chart',
              chart_type: 'line',
              title: 'Latency Over Time',
              caption: 'p99 latency',
              unit: 'ms',
              series: [
                {
                  name: 'Sidecar',
                  points: [
                    { label: 'T0', value: 4.1 },
                    { label: 'T1', value: 5.2 },
                    { label: 'T2', value: 4.8 },
                  ],
                },
                {
                  name: 'Ambient',
                  points: [
                    { label: 'T0', value: 3.1 },
                    { label: 'T1', value: 3.5 },
                    { label: 'T2', value: 3.2 },
                  ],
                },
              ],
            },
            {
              type: 'chart',
              id: 'empty-chart',
              chart_type: 'bar',
              title: 'Empty',
              caption: null,
              unit: null,
              series: [],
            },
            {
              type: 'callout',
              id: 'c-note',
              kind: 'note',
              title: null,
              paragraphs: [[{ type: 'text', text: 'Note body' }]],
            },
            {
              type: 'callout',
              id: 'c-tip',
              kind: 'tip',
              title: null,
              paragraphs: [[{ type: 'text', text: 'Tip body' }]],
            },
            {
              type: 'callout',
              id: 'c-caution',
              kind: 'caution',
              title: null,
              paragraphs: [[{ type: 'text', text: 'Caution body' }]],
            },
            {
              type: 'callout',
              id: 'c-important',
              kind: 'important',
              title: null,
              paragraphs: [[{ type: 'text', text: 'Important body' }]],
            },
          ],
        },
      ],
      references: [
        {
          id: 'ref-1',
          title: 'Unsafe Ref',
          url: 'data:text/html,<script>alert(1)</script>',
        },
      ],
    };

    const { html } = renderDocument({
      ast: richAst,
      options: { asset_base_url: '/api/v1/documents/rich-test/versions/2/assets/' },
    });

    // Shell escaping
    expect(html).toContain('<html lang="en&quot; onload=&quot;alert(1)">');
    expect(html).toContain('<title>XSS &lt;script&gt;Title&lt;/script&gt;</title>');
    expect(html).not.toMatch(/<script\b/i);

    // Heading depth clamped h2..h6
    expect(html).toContain('<h2 class="doc-heading">');
    expect(html).toContain('<h3 class="doc-heading">');
    expect(html).toContain('<h4 class="doc-heading">');
    expect(html).toContain('<h5 class="doc-heading">');
    expect(html).toContain('<h6 class="doc-heading">');
    expect(html).not.toContain('<h7');

    // Inlines & link sanitization
    expect(html).toContain('<strong><em>bold-italic</em></strong>');
    expect(html).toContain('&lt;img src=x onerror=alert(1)>');
    expect(html).not.toContain('<img src=x');
    expect(html).not.toContain('javascript:alert(1)');
    expect(html).toContain('class="unsafe-link"');
    expect(html).toContain('href="mailto:info@example.com"');
    expect(html).toContain('class="term-plain"');
    expect(html).toContain('<ul class="doc-list"');

    // Figures & diagrams
    expect(html).toContain(
      'src="/api/v1/documents/rich-test/versions/2/assets/assets/arch.png"',
    );
    expect(html).not.toContain('../secret.png');
    expect(html).toContain('Asset omitted: invalid or unsafe path');
    expect(html).toContain('diagram-mermaid');
    expect(html).toContain('diagram-dot');
    expect(html).toContain('&lt;script>alert(1)&lt;/script>');

    // Line chart SVG
    expect(html).toContain('<polyline');
    expect(html).toContain('<circle');
    expect(html).toContain('chart-legend');
    expect(html).toContain('No numeric data available');
    expect(html).not.toContain('NaN');

    // All callout kinds
    expect(html).toContain('callout-note');
    expect(html).toContain('callout-tip');
    expect(html).toContain('callout-caution');
    expect(html).toContain('callout-important');

    // Unsafe reference URL omitted
    expect(html).not.toContain('data:text/html');
    expect(html).toContain('Unsafe Ref');
  });

  it('produces deterministic output and sha256 when called with raw DocumentAST', () => {
    const a = renderDocument(istioMigrationAst);
    const b = renderDocument(istioMigrationAst);
    expect(a.html).toBe(b.html);
    expect(a.sha256).toBe(b.sha256);
  });

  it('omits reader_header completely when absent or null', () => {
    const absent = renderDocument({ ast: istioMigrationAst, options: {} });
    const explicitNull = renderDocument({
      ast: istioMigrationAst,
      options: { reader_header: null },
    });

    expect(absent.html).not.toContain('class="reader-header"');
    expect(absent.html).not.toContain('← Alexandria');
    expect(explicitNull.html).not.toContain('class="reader-header"');
    expect(explicitNull.html).not.toContain('← Alexandria');
  });

  it('renders a quiet, escaped reader_header with safe links only', () => {
    const { html } = renderDocument({
      ast: istioMigrationAst,
      options: {
        reader_header: {
          back_url: '/documents/istio-migration-proposal',
          annotations_url: '/documents/istio-migration-proposal#annotations',
          version: 2,
          visibility: 'shared',
          status: 'review <script>alert(1)</script>',
          annotations_count: 3,
          provenance_label: 'architecture-assistant',
        },
      },
    });

    expect(html).toContain('class="reader-header"');
    expect(html).toContain('aria-label="Document reader bar"');
    expect(html).toContain('href="/documents/istio-migration-proposal"');
    expect(html).toContain('← Alexandria');
    expect(html).toContain('>v2</span>');
    expect(html).toContain('reader-header-visibility-shared');
    expect(html).toContain('>shared</span>');
    expect(html).toContain('review &lt;script>alert(1)&lt;/script>');
    expect(html).toContain('architecture-assistant');
    expect(html).toContain('href="/documents/istio-migration-proposal#annotations"');
    expect(html).toContain('Annotations (3)');
    expect(html).toContain('.reader-header,');
    expect(html).not.toMatch(/<script\b/i);
    expect(html).not.toContain('<!--');

    const unsafe = renderDocument({
      ast: istioMigrationAst,
      options: {
        reader_header: {
          back_url: '//evil.com/phish',
          annotations_url: 'javascript:alert(1)',
          version: 1,
          visibility: 'private',
          annotations_count: 5,
        },
      },
    });

    expect(unsafe.html).toContain('class="reader-header"');
    expect(unsafe.html).toContain('>v1</span>');
    expect(unsafe.html).toContain('>private</span>');
    expect(unsafe.html).not.toContain('//evil.com');
    expect(unsafe.html).not.toContain('javascript:alert(1)');
    expect(unsafe.html).not.toContain('← Alexandria');
    expect(unsafe.html).not.toContain('Annotations (5)');
  });
});

describe('renderDocument Mermaid SSR', () => {
  function mermaidAst(diagrams: Array<{ id: string; alt: string; content: string }>): DocumentAST {
    return {
      version: '1.0',
      id: 'mermaid-doc',
      lang: 'en',
      title: 'Mermaid Diagrams',
      sections: [
        {
          type: 'section',
          id: 'diagrams',
          heading: 'Diagrams',
          children: diagrams.map((d) => ({
            type: 'figure',
            id: d.id,
            src: null,
            alt: d.alt,
            caption: null,
            diagram: { format: 'mermaid', content: d.content },
          })),
        },
      ],
    };
  }

  it('renders valid flowchart and sequence diagrams as sanitized SVG with collapsible source', () => {
    const ast = mermaidAst([
      {
        id: 'fig-flow',
        alt: 'Request flow',
        content: 'graph LR\n  Client["Cost $100 $&"] --> Gateway[Envoy Gateway]\n  Gateway --> App',
      },
      {
        id: 'fig-seq',
        alt: 'Auth sequence',
        content: 'sequenceDiagram\n  Client->>Auth: Login\n  Auth-->>Client: Token',
      },
    ]);

    const first = renderDocument(ast);
    const second = renderDocument(ast);
    expect(first.html).toBe(second.html);
    expect(first.sha256).toBe(second.sha256);

    const { html } = first;
    expect(html).toContain('class="figure-diagram-svg"');
    expect(html).toContain('<svg xmlns="http://www.w3.org/2000/svg"');
    expect(html).toContain('Cost $100 $&amp;');
    expect(html).toContain('Envoy Gateway');
    expect(html).toContain('Login');
    expect(html).toContain('Token');
    expect(html).toContain('<details class="diagram-source-details">');
    expect(html).toContain('<summary class="diagram-source-summary">Mermaid source</summary>');
    expect(html).toContain('diagram-mermaid');
    expect(html).toContain('.figure-diagram-svg svg text {');
    expect(html).not.toMatch(/fonts\.googleapis\.com/i);
    expect(html).not.toMatch(/@import/i);
    expect(html).not.toMatch(/<script\b/i);
    expect(html).not.toMatch(/<foreignObject\b/i);
    expect(html).not.toContain('<!--');
    expect(html).not.toContain('ALEXANDRIA_MERMAID_');
  });

  it('falls back cleanly to escaped pre source for invalid or unsupported Mermaid diagrams', () => {
    const { html } = renderDocument(
      mermaidAst([
        {
          id: 'fig-invalid',
          alt: 'Broken diagram',
          content: 'not valid mermaid %%% <script>alert(1)</script>',
        },
        {
          id: 'fig-gantt',
          alt: 'Unsupported gantt',
          content: 'gantt\n  title Plan\n  section A\n  Task :a1, 2026-01-01, 5d',
        },
      ]),
    );

    expect(html).not.toContain('class="figure-diagram-svg"');
    expect(html).not.toContain('class="diagram-source-details"');
    expect(html).toContain('diagram-mermaid');
    expect(html).toContain('&lt;script>alert(1)&lt;/script>');
    expect(html).toContain('gantt');
    expect(html).not.toMatch(/<script\b/i);
  });

  it('escapes XSS payloads inside Mermaid node labels and never emits executable scripts', () => {
    const { html } = renderDocument(
      mermaidAst([
        {
          id: 'fig-xss',
          alt: 'XSS test',
          content: 'graph TD\n  A[<script>alert(1)</script>] --> B["onerror=alert(1)"]',
        },
      ]),
    );

    expect(html).toContain('class="figure-diagram-svg"');
    expect(html).not.toMatch(/<script\b/i);
    expect(html).not.toMatch(/<foreignObject\b/i);
    expect(html).toContain('&lt;script&gt;alert(1)&lt;/script&gt;');
  });

  it('sanitizeMermaidSvg rejects dangerous tags, event handlers, external URLs, and unsafe CSS', () => {
    const badSvgs = [
      '<svg><script>alert(1)</script></svg>',
      '<svg><foreignObject><div>x</div></foreignObject></svg>',
      '<svg><iframe src="https://evil.com"></iframe></svg>',
      '<svg onload="alert(1)"></svg>',
      '<svg><rect onclick="alert(1)" /></svg>',
      '<svg><a href="javascript:alert(1)"><text>x</text></a></svg>',
      '<svg><use xlink:href="https://evil.com/x.svg#a" /></svg>',
      '<svg><image href="https://evil.com/x.png" /></svg>',
      '<svg><rect style="fill: url(https://evil.com/x)" /></svg>',
      '<svg><style>rect { background: url(https://evil.com/x); }</style></svg>',
      '<svg><!-- comment --></svg>',
      '<div>not svg</div>',
    ];

    for (const candidate of badSvgs) {
      expect(sanitizeMermaidSvg(candidate), `expected null for ${candidate}`).toBeNull();
    }

    const safeSvg = sanitizeMermaidSvg(
      '<svg xmlns="http://www.w3.org/2000/svg"><style>@import url(\'https://fonts.googleapis.com/css2?family=Inter\');\ntext { font-family: \'Inter\', system-ui, sans-serif; }</style><g data-label="onerror=alert(1)"><rect width="10" height="10" fill="url(#grad)"/></g></svg>',
    );
    expect(safeSvg).not.toBeNull();
    expect(safeSvg).not.toContain('fonts.googleapis.com');
    expect(safeSvg).not.toContain('@import');
    expect(safeSvg).toContain('.figure-diagram-svg svg text {');
    expect(safeSvg).toContain('font-family: var(--font-sans);');
  });

  it('merges global glossary terms with local definitions taking precedence', () => {
    const ast: DocumentAST = {
      version: '1.0',
      id: 'global-glossary-test',
      lang: 'en',
      title: 'Global Glossary Test',
      sections: [
        {
          type: 'section',
          id: 's1',
          heading: 'Overview',
          children: [
            {
              type: 'definition',
              id: 'def-local',
              term: 'MCP',
              meaning: [{ type: 'text', text: 'Document-local MCP override.' }],
            },
            {
              type: 'paragraph',
              id: 'p1',
              children: [{ type: 'text', text: 'Using MCP with ztunnel across services.' }],
            },
          ],
        },
      ],
      references: [],
    };

    const { html } = renderDocument({
      ast,
      options: {
        global_glossary: [
          { id: 'g-1', term: 'ztunnel', definition: 'Zero-trust tunnel node proxy.' },
          { id: 'g-2', term: 'MCP', definition: 'Global MCP definition that should be overridden.' },
        ],
      },
    });

    expect(html).toContain('Zero-trust tunnel node proxy.');
    expect(html).toContain('term-tooltip-badge-global');
    expect(html).toContain('Document-local MCP override.');
    expect(html).not.toContain('Global MCP definition that should be overridden.');
  });
});
