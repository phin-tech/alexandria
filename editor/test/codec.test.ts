import { getSchema } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import { describe, expect, it } from 'vitest';
import { astToProseMirror, proseMirrorToXml } from '../src/codec';
import { renderMermaidSafe, sanitizeMermaidSvg } from '../src/mermaid';
import { CiteMark, InlineMathMark, TermMark } from '../src/extensions/marks';
import type { DocumentAST, DocumentMetaState, Inline } from '../src/types';

/**
 * Exact AST representation of spec/examples/istio-migration.xml
 */
const ISTIO_AST: DocumentAST = {
  version: '1.0',
  id: 'istio-migration-proposal',
  lang: 'en',
  title: 'Istio Migration Proposal',
  subtitle: 'Adopting Ambient Mode for cluster service-to-service communication',
  summary: [
    { type: 'text', text: 'This proposal outlines a phased migration from legacy sidecar proxies to ' },
    { type: 'term', ref: 'def-ambient', text: 'Istio Ambient Mode' },
    { type: 'text', text: ', cutting memory overhead while preserving mutual TLS and Layer 7 policy enforcement.' },
  ],
  meta: {
    authors: ['Platform Engineering'],
    tags: ['networking', 'istio', 'architecture'],
    status: 'review',
    created: '2026-12-20T10:00:00Z',
    updated: null,
  },
  sections: [
    {
      type: 'section',
      id: 'overview',
      heading: 'Architecture Overview',
      children: [
        {
          type: 'paragraph',
          id: 'p-intro',
          children: [
            { type: 'text', text: 'Refer to the ' },
            {
              type: 'link',
              href: 'https://istio.io/latest/docs/ambient/',
              title: 'Istio Ambient Docs',
              text: 'official documentation',
            },
            { type: 'text', text: ' and ' },
            { type: 'cite', ref: 'ref-ambient', text: '[1]' },
            { type: 'text', text: ' for upstream design rationale.' },
          ],
        },
        {
          type: 'comparison',
          id: 'ambient-mode',
          label: 'Dataplane architecture',
          plain: [
            {
              type: 'text',
              text: 'Ambient mode removes the need to run a dedicated proxy container inside every application pod.',
            },
          ],
          technical: [
            { type: 'text', text: 'Ambient mode splits the dataplane into ' },
            { type: 'term', ref: 'def-ztunnel', text: 'ztunnel' },
            { type: 'text', text: ' and optional ' },
            { type: 'code', text: 'waypoint' },
            { type: 'text', text: ' Envoy proxies for L7 policy.' },
          ],
        },
        {
          type: 'definition',
          id: 'def-ambient',
          term: 'Istio Ambient Mode',
          meaning: [
            {
              type: 'text',
              text: 'A sidecar-less Istio dataplane architecture with opt-in L7 waypoint proxies.',
            },
          ],
        },
        {
          type: 'code',
          id: 'ns-label',
          language: 'yaml',
          filename: 'namespace.yaml',
          caption: 'Enroll a namespace in Ambient Mode',
          content: 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: payments',
        },
      ],
    },
    {
      type: 'section',
      id: 'evaluation',
      heading: 'Performance & Resource Evaluation',
      children: [
        {
          type: 'paragraph',
          id: 'p-bench',
          children: [
            { type: 'text', text: 'In staging benchmarks across ' },
            { type: 'strong', children: [{ type: 'text', text: '50 stateless pods per node' }] },
            { type: 'text', text: ', ambient mode reduced steady-state proxy memory by ' },
            { type: 'em', children: [{ type: 'text', text: 'over 85%' }] },
            { type: 'text', text: ' while maintaining comparable tail latency.' },
          ],
        },
        {
          type: 'table',
          id: 'overhead-table',
          caption: 'Observed proxy overhead per 50-pod worker node',
          columns: [
            { label: 'Dataplane Mode', align: 'left' },
            { label: 'Memory (MiB)', align: 'right' },
          ],
          rows: [
            [
              [{ type: 'text', text: 'Sidecar (Envoy per pod)' }],
              [{ type: 'text', text: '1280' }],
            ],
            [
              [{ type: 'text', text: 'Ambient (L4 ztunnel only)' }],
              [{ type: 'text', text: '145' }],
            ],
          ],
        },
        {
          type: 'chart',
          id: 'memory-chart',
          chart_type: 'bar',
          title: 'Steady-State Mesh Memory per Node',
          caption: 'Lower is better',
          unit: 'MiB',
          series: [
            {
              name: 'Memory Usage',
              points: [
                { label: 'Sidecar', value: 1280 },
                { label: 'Ambient L4', value: 145 },
              ],
            },
          ],
        },
        {
          type: 'figure',
          id: 'fig-topology',
          src: null,
          alt: 'Mermaid diagram of ambient mode traffic flow',
          caption: [{ type: 'text', text: 'Zero-trust transport between worker nodes.' }],
          diagram: {
            format: 'mermaid',
            content: 'graph LR\n  A[Pod A] --> B[ztunnel]\n  B --> C[Pod B]',
          },
        },
      ],
    },
    {
      type: 'section',
      id: 'rollout',
      heading: 'Phased Rollout Plan',
      children: [
        {
          type: 'list',
          id: 'rollout-steps',
          ordered: true,
          items: [
            [
              { type: 'text', text: 'Upgrade control plane with ' },
              { type: 'code', text: 'ambient' },
              { type: 'text', text: ' profile enabled.' },
            ],
            [{ type: 'text', text: 'Validate telemetry in staging.' }],
          ],
        },
        {
          type: 'callout',
          id: 'callout-cni',
          kind: 'warning',
          title: 'CNI ordering requirement',
          paragraphs: [
            [
              { type: 'text', text: 'Ensure the ' },
              { type: 'strong', children: [{ type: 'text', text: 'istio-cni' }] },
              { type: 'text', text: ' DaemonSet is ready before labeling with ' },
              { type: 'code', text: 'istio.io/dataplane-mode: ambient' },
              { type: 'text', text: '.' },
            ],
          ],
        },
        {
          type: 'quote',
          id: 'quote-rationale',
          paragraphs: [
            [
              {
                type: 'text',
                text: 'Separating L4 transport security from L7 application processing keeps the default dataplane minimal.',
              },
            ],
          ],
          attribution: 'Service Mesh Working Group, 2025',
        },
      ],
    },
  ],
  references: [
    {
      id: 'ref-ambient',
      title: 'Istio Ambient Mode Architecture',
      authors: 'Istio Maintainers',
      url: 'https://istio.io/latest/docs/ambient/',
      year: '2025',
      note: 'Upstream architecture and threat model.',
    },
  ],
};

function metaFromAst(ast: DocumentAST): DocumentMetaState {
  return {
    id: ast.id,
    lang: ast.lang,
    title: ast.title,
    subtitle: ast.subtitle ?? null,
    summary: ast.summary ?? null,
    authors: ast.meta?.authors ?? [],
    tags: ast.meta?.tags ?? [],
    status: ast.meta?.status ?? null,
    created: ast.meta?.created ?? null,
    updated: ast.meta?.updated ?? null,
  };
}

describe('codec: astToProseMirror <-> proseMirrorToXml', () => {
  it('round-trips the Istio migration AST with every block, mark, and space preserved', () => {
    const pm = astToProseMirror(ISTIO_AST);
    const xml = proseMirrorToXml(pm, metaFromAst(ISTIO_AST), ISTIO_AST.references ?? []);

    // XML declaration & root
    expect(xml.startsWith('<?xml version="1.0" encoding="UTF-8"?>')).toBe(true);
    expect(xml).toContain('<document version="1.0" id="istio-migration-proposal" lang="en">');
    expect(xml).toContain('<title>Istio Migration Proposal</title>');
    expect(xml).toContain('<term ref="def-ambient">Istio Ambient Mode</term>, cutting');

    // Sections reconstructed from headings
    expect(xml).toContain('<section id="overview">');
    expect(xml).toContain('<heading>Architecture Overview</heading>');
    expect(xml).toContain('<section id="evaluation">');
    expect(xml).toContain('<heading>Performance &amp; Resource Evaluation</heading>');
    expect(xml).toContain('<section id="rollout">');

    // Inline marks with EXACT spaces around them
    expect(xml).toContain(
      'Refer to the <link href="https://istio.io/latest/docs/ambient/" title="Istio Ambient Docs">official documentation</link> and <cite ref="ref-ambient">[1]</cite> for upstream design rationale.',
    );
    expect(xml).toContain(
      'In staging benchmarks across <strong>50 stateless pods per node</strong>, ambient mode reduced steady-state proxy memory by <em>over 85%</em> while maintaining comparable tail latency.',
    );
    expect(xml).toContain(
      'Ambient mode splits the dataplane into <term ref="def-ztunnel">ztunnel</term> and optional <inline-code>waypoint</inline-code> Envoy proxies for L7 policy.',
    );
    expect(xml).toContain(
      'Ensure the <strong>istio-cni</strong> DaemonSet is ready before labeling with <inline-code>istio.io/dataplane-mode: ambient</inline-code>.',
    );

    // Every semantic block preserved
    expect(xml).toContain('<comparison id="ambient-mode" label="Dataplane architecture">');
    expect(xml).toContain('<definition id="def-ambient">');
    expect(xml).toContain('<code id="ns-label" language="yaml" filename="namespace.yaml" caption="Enroll a namespace in Ambient Mode">');
    expect(xml).toContain('<table id="overhead-table">');
    expect(xml).toContain('<column align="right">Memory (MiB)</column>');
    expect(xml).toContain('<chart id="memory-chart" type="bar" unit="MiB">');
    expect(xml).toContain('<figure id="fig-topology" alt="Mermaid diagram of ambient mode traffic flow">');
    expect(xml).toContain('<diagram format="mermaid">graph LR\n  A[Pod A] --&gt; B[ztunnel]\n  B --&gt; C[Pod B]</diagram>');
    expect(xml).toContain('<list id="rollout-steps" ordered="true">');
    expect(xml).toContain('<callout id="callout-cni" kind="warning">');
    expect(xml).toContain('<quote id="quote-rationale">');
    expect(xml).toContain('<attribution>Service Mesh Working Group, 2025</attribution>');
    expect(xml).toContain('<references id="refs">');
    expect(xml).toContain('<reference id="ref-ambient">');
    expect(xml.trim().endsWith('</document>')).toBe(true);
  });

  it('reconstructs nested sections from heading levels 2 -> 3 -> 4 -> 2', () => {
    const xml = proseMirrorToXml(
      {
        type: 'doc',
        content: [
          { type: 'heading', attrs: { level: 2, id: 's1' }, content: [{ type: 'text', text: 'One' }] },
          { type: 'paragraph', attrs: { id: 'p1' }, content: [{ type: 'text', text: 'Intro' }] },
          { type: 'heading', attrs: { level: 3, id: 's1-1' }, content: [{ type: 'text', text: 'One.One' }] },
          { type: 'paragraph', attrs: { id: 'p2' }, content: [{ type: 'text', text: 'Sub body' }] },
          { type: 'heading', attrs: { level: 2, id: 's2' }, content: [{ type: 'text', text: 'Two' }] },
          { type: 'paragraph', attrs: { id: 'p3' }, content: [{ type: 'text', text: 'Second' }] },
        ],
      },
      { id: 'nested', lang: 'en', title: 'Nested', subtitle: null, authors: [], tags: [], status: 'draft', created: null, updated: null },
    );

    const s1Open = xml.indexOf('<section id="s1">');
    const s11Open = xml.indexOf('<section id="s1-1">');
    const s2Open = xml.indexOf('<section id="s2">');
    expect(s1Open).toBeGreaterThan(-1);
    expect(s11Open).toBeGreaterThan(s1Open);
    expect(s2Open).toBeGreaterThan(s11Open);
    // s1-1 closes before s1 closes, which closes before s2 opens
    const firstClose = xml.indexOf('</section>', s11Open);
    const secondClose = xml.indexOf('</section>', firstClose + 1);
    expect(secondClose).toBeLessThan(s2Open);
  });

  it('escapes XML/XSS payloads and strips unsafe link schemes and traversal asset paths', () => {
    const xml = proseMirrorToXml(
      {
        type: 'doc',
        content: [
          {
            type: 'paragraph',
            attrs: { id: 'xss-p' },
            content: [
              { type: 'text', text: '<script>alert("xss")</script> & ' },
              {
                type: 'text',
                text: 'bad link',
                marks: [{ type: 'link', attrs: { href: 'javascript:alert(1)' } }],
              },
              { type: 'text', text: ' and ' },
              {
                type: 'text',
                text: 'good link',
                marks: [{ type: 'link', attrs: { href: 'https://example.com?a=1&b=2', title: 'Quote "here"' } }],
              },
            ],
          },
          {
            type: 'mermaidFigure',
            attrs: {
              id: 'fig-bad-src',
              src: '../../etc/passwd',
              alt: 'Alt <tag> "quoted"',
              format: 'mermaid',
              code: 'graph LR\n  A --> B',
              caption: 'Safe & sound',
            },
          },
        ],
      },
      {
        id: 'sec-doc',
        lang: 'en',
        title: 'Security <Test> & "Check"',
        subtitle: null,
        authors: [],
        tags: [],
        status: null,
        created: null,
        updated: null,
      },
    );

    expect(xml).toContain('<title>Security &lt;Test&gt; &amp; "Check"</title>');
    expect(xml).toContain('&lt;script&gt;alert("xss")&lt;/script&gt; &amp; bad link');
    expect(xml).not.toContain('javascript:');
    expect(xml).not.toContain('src="../../etc/passwd"');
    expect(xml).toContain('href="https://example.com?a=1&amp;b=2" title="Quote &quot;here&quot;"');
    expect(xml).toContain('alt="Alt &lt;tag&gt; &quot;quoted&quot;"');
  });

  it('guarantees at least one section and deduplicates colliding xs:IDs', () => {
    const emptyXml = proseMirrorToXml(
      { type: 'doc', content: [] },
      { id: 'empty', lang: 'en', title: 'Empty', subtitle: null, authors: [], tags: [], status: null, created: null, updated: null },
    );
    expect(emptyXml).toContain('<section id="overview">');
    expect(emptyXml).toContain('<paragraph id="p-1"></paragraph>');

    const dupXml = proseMirrorToXml(
      {
        type: 'doc',
        content: [
          { type: 'paragraph', attrs: { id: 'dup' }, content: [{ type: 'text', text: 'First' }] },
          { type: 'paragraph', attrs: { id: 'dup' }, content: [{ type: 'text', text: 'Second' }] },
        ],
      },
      { id: 'dups', lang: 'en', title: 'Dups', subtitle: null, authors: [], tags: [], status: null, created: null, updated: null },
    );
    expect(dupXml).toContain('<paragraph id="dup">First</paragraph>');
    expect(dupXml).toContain('<paragraph id="dup-2">Second</paragraph>');
  });
});

describe('inline content', () => {
  const text = (value: string): Inline => ({ type: 'text', text: value });
  const cases: Array<[string, Inline, string]> = [
    ['strong', { type: 'strong', children: [text('x')] }, '<strong>x</strong>'],
    ['em', { type: 'em', children: [text('x')] }, '<em>x</em>'],
    ['code', { type: 'code', text: 'x' }, '<inline-code>x</inline-code>'],
    ['math', { type: 'math', text: 'a < b^2' }, '<inline-math>a &lt; b^2</inline-math>'],
    ['math in strong', { type: 'strong', children: [{ type: 'math', text: 'x' }] }, '<strong><inline-math>x</inline-math></strong>'],
    ['link', { type: 'link', href: '/a', title: null, text: 'x' }, '<link href="/a">x</link>'],
    ['cite', { type: 'cite', ref: 'r', text: '[1]' }, '<cite ref="r">[1]</cite>'],
    ['term', { type: 'term', ref: 'd', text: 'x' }, '<term ref="d">x</term>'],
  ];

  it.each(cases)('keeps %s through the editor', (_name, inline, expected) => {
    const ast: DocumentAST = {
      ...ISTIO_AST,
      summary: [text('Sum '), inline],
      references: [],
      sections: [
        { type: 'section', id: 's', heading: 'H', children: [{ type: 'paragraph', id: 'p', children: [text('Before '), inline, text(' after')] }] },
      ],
    };
    const { summary, title } = ast;
    const meta: DocumentMetaState = {
      id: 'd', lang: 'en', title, subtitle: null, summary, authors: [], tags: [], status: null, created: null, updated: null,
    };

    // The marks must also exist in the editor, which rejects ones it does not know.
    const schema = getSchema([StarterKit, CiteMark, InlineMathMark, TermMark]);
    const doc = schema.nodeFromJSON(astToProseMirror(ast));
    doc.check();

    const xml = proseMirrorToXml(doc.toJSON(), meta);
    expect(xml).toContain(`>Before ${expected} after</paragraph>`);
    expect(xml).toContain(`Sum ${expected}`);
  });

  it('keeps the text of content it does not know', () => {
    const ast = structuredClone(ISTIO_AST);
    ast.summary = null;
    ast.sections = [
      { type: 'section', id: 's', heading: 'H', children: [{ type: 'paragraph', id: 'p', children: [{ type: 'new', text: 'x' } as unknown as Inline] }] },
    ];
    expect(JSON.stringify(astToProseMirror(ast))).toContain('{"type":"text","text":"x"}');
  });
});

describe('mermaid sanitizer', () => {
  it('renders valid mermaid source with light/dark CSS vars and zero Google Fonts @import', () => {
    const svg = renderMermaidSafe('graph LR\n  A[Client] --> B[Server]');
    expect(svg).not.toBeNull();
    expect(svg!.startsWith('<svg')).toBe(true);
    expect(svg).not.toMatch(/@import/i);
    expect(svg).not.toMatch(/fonts\.googleapis/i);
    expect(svg).toContain('prefers-color-scheme: dark');
  });

  it('rejects script tags, foreignObject, event handlers, and external urls', () => {
    expect(sanitizeMermaidSvg('<svg><script>alert(1)</script></svg>')).toBeNull();
    expect(sanitizeMermaidSvg('<svg><foreignObject><div>x</div></foreignObject></svg>')).toBeNull();
    expect(sanitizeMermaidSvg('<svg onload="alert(1)"><rect/></svg>')).toBeNull();
    expect(sanitizeMermaidSvg('<svg><a href="https://evil.example"><text>x</text></a></svg>')).toBeNull();
    expect(sanitizeMermaidSvg('<svg><style>rect{fill:url(https://evil.example/x)}</style></svg>')).toBeNull();
  });
});
