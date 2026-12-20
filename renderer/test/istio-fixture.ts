import type { DocumentAST } from '../src/types';

export const istioMigrationAst: DocumentAST = {
  version: '1.0',
  id: 'istio-migration-proposal',
  lang: 'en',
  title: 'Istio Migration Proposal',
  subtitle: 'Adopting Ambient Mode for cluster service-to-service communication',
  summary: [
    {
      type: 'text',
      text: 'This proposal outlines a phased migration from legacy sidecar proxies to ',
    },
    { type: 'term', ref: 'def-ambient', text: 'Istio Ambient Mode' },
    {
      type: 'text',
      text: ', cutting memory overhead while preserving mutual TLS and Layer 7 policy enforcement.',
    },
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
          id: 'p-overview-1',
          children: [
            {
              type: 'text',
              text: 'We propose adopting Istio Ambient Mode to simplify service-to-service security and observability across production Kubernetes clusters. Refer to the ',
            },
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
              text: 'Ambient mode removes the need to run a dedicated proxy container inside every application pod, lowering memory usage and eliminating restart coupling during mesh upgrades.',
            },
          ],
          technical: [
            { type: 'text', text: 'Ambient mode splits the dataplane into ' },
            { type: 'term', ref: 'def-ztunnel', text: 'ztunnel' },
            {
              type: 'text',
              text: ' (a shared L4 node proxy terminating HBONE mTLS tunnels) and optional ',
            },
            { type: 'code', text: 'waypoint' },
            {
              type: 'text',
              text: ' Envoy proxies deployed per namespace or service account for L7 policy and telemetry.',
            },
          ],
        },
        {
          type: 'definition',
          id: 'def-ambient',
          term: 'Istio Ambient Mode',
          meaning: [
            {
              type: 'text',
              text: 'A sidecar-less Istio dataplane architecture that layers L4 secure transport at the node level with opt-in L7 waypoint proxies.',
            },
          ],
        },
        {
          type: 'definition',
          id: 'def-ztunnel',
          term: 'ztunnel',
          meaning: [
            {
              type: 'text',
              text: 'A lightweight Rust-based DaemonSet proxy responsible for identity, mTLS encryption, and L4 authorization policies for workloads on its node.',
            },
          ],
        },
        {
          type: 'code',
          id: 'ns-label',
          language: 'yaml',
          filename: 'namespace.yaml',
          caption: 'Enroll a namespace in Ambient Mode',
          content:
            'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: payments\n  labels:\n    istio.io/dataplane-mode: ambient',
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
          id: 'p-eval-1',
          children: [
            { type: 'text', text: 'In staging benchmarks across ' },
            {
              type: 'strong',
              children: [{ type: 'text', text: '50 stateless pods per node' }],
            },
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
            { label: 'p99 Latency (ms)', align: 'right' },
            { label: 'Sidecar Restarts', align: 'center' },
          ],
          rows: [
            [
              [{ type: 'text', text: 'Sidecar (Envoy per pod)' }],
              [{ type: 'text', text: '1280' }],
              [{ type: 'text', text: '4.8' }],
              [{ type: 'text', text: 'Required' }],
            ],
            [
              [{ type: 'text', text: 'Ambient (L4 ztunnel only)' }],
              [{ type: 'text', text: '145' }],
              [{ type: 'text', text: '3.9' }],
              [{ type: 'text', text: 'None' }],
            ],
            [
              [{ type: 'text', text: 'Ambient (L4 + shared waypoint)' }],
              [{ type: 'text', text: '310' }],
              [{ type: 'text', text: '4.6' }],
              [{ type: 'text', text: 'None' }],
            ],
          ],
        },
        {
          type: 'chart',
          id: 'memory-chart',
          chart_type: 'bar',
          title: 'Steady-State Mesh Memory per Node',
          caption: 'Lower is better; measured on 4 vCPU worker nodes with 50 pods.',
          unit: 'MiB',
          series: [
            {
              name: 'Memory Usage',
              points: [
                { label: 'Sidecar', value: 1280 },
                { label: 'Ambient L4', value: 145 },
                { label: 'Ambient L4+L7', value: 310 },
              ],
            },
          ],
        },
        {
          type: 'figure',
          id: 'fig-topology',
          src: null,
          alt: 'ASCII diagram of ambient mode traffic flow',
          caption: [
            {
              type: 'text',
              text: 'Zero-trust transport between worker nodes using HBONE tunnels.',
            },
          ],
          diagram: {
            format: 'ascii',
            content:
              'Pod A --> [ztunnel (Node 1)] ===HBONE mTLS===> [ztunnel (Node 2)] --> Pod B\n                                       |\n                              (optional L7 waypoint)',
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
              { type: 'text', text: 'Upgrade control plane to Istio 1.24+ with ' },
              { type: 'code', text: 'ambient' },
              { type: 'text', text: ' profile enabled.' },
            ],
            [
              {
                type: 'text',
                text: 'Enroll internal tooling namespaces with zero L7 policies and validate telemetry.',
              },
            ],
            [
              {
                type: 'text',
                text: 'Deploy namespace waypoints for services requiring HTTP routing or header-based authz.',
              },
            ],
            [
              {
                type: 'text',
                text: 'Migrate remaining production workloads and decommission legacy sidecar webhooks.',
              },
            ],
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
              {
                type: 'text',
                text: ' DaemonSet reports ready on every node before labeling namespaces with ',
              },
              { type: 'code', text: 'istio.io/dataplane-mode: ambient' },
              {
                type: 'text',
                text: ', otherwise traffic redirection rules will not be programmed for existing pods.',
              },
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
                text: 'Separating L4 transport security from L7 application processing keeps the default dataplane minimal, auditable, and cheap to operate.',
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
