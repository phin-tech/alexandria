import { describe, expect, it } from 'vitest';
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
});
