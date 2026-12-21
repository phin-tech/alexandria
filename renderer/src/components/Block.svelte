<script lang="ts">
  import type { Block as BlockNode, ReaderAnnotation } from '../types';
  import Inline from './Inline.svelte';
  import InlineAnnotations from './InlineAnnotations.svelte';
  import List from './List.svelte';
  import Comparison from './Comparison.svelte';
  import CodeBlock from './CodeBlock.svelte';
  import Figure from './Figure.svelte';
  import Table from './Table.svelte';
  import Chart from './Chart.svelte';
  import Callout from './Callout.svelte';
  import Definition from './Definition.svelte';
  import Quote from './Quote.svelte';
  import MathBlock from './MathBlock.svelte';
  import Section from './Section.svelte';

  let {
    block,
    depth = 2,
    assetBaseUrl = '',
    registerMermaidSlot,
    annotationsByNode = null,
    annotationsUrl = null,
  }: {
    block: BlockNode;
    depth?: number;
    assetBaseUrl?: string;
    registerMermaidSlot?: (source: string) => string | null;
    annotationsByNode?: Map<string, ReaderAnnotation[]> | null;
    annotationsUrl?: string | null;
  } = $props();

  const nodeAnnotations = $derived(
    block.type !== 'section' && annotationsByNode ? (annotationsByNode.get(block.id) ?? []) : [],
  );
</script>

{#snippet renderBlock()}
  {#if block.type === 'paragraph'}
    <p class="doc-paragraph" id={block.id} data-node-id={block.id}>
      <Inline nodes={block.children} />
    </p>
  {:else if block.type === 'list'}
    <List {block} />
  {:else if block.type === 'comparison'}
    <Comparison {block} />
  {:else if block.type === 'code'}
    <CodeBlock {block} />
  {:else if block.type === 'figure'}
    <Figure {block} {assetBaseUrl} {registerMermaidSlot} />
  {:else if block.type === 'table'}
    <Table {block} />
  {:else if block.type === 'chart'}
    <Chart {block} />
  {:else if block.type === 'callout'}
    <Callout {block} />
  {:else if block.type === 'definition'}
    <Definition {block} />
  {:else if block.type === 'quote'}
    <Quote {block} />
  {:else if block.type === 'math'}
    <MathBlock {block} />
  {/if}
{/snippet}

{#if block.type === 'section'}
  <Section
    section={block}
    depth={depth + 1}
    {assetBaseUrl}
    {registerMermaidSlot}
    {annotationsByNode}
    {annotationsUrl}
  />
{:else if nodeAnnotations.length > 0}
  <div class="annotated-block">
    {@render renderBlock()}
    <InlineAnnotations items={nodeAnnotations} {annotationsUrl} />
  </div>
{:else}
  {@render renderBlock()}
{/if}
