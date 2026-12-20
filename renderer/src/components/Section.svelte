<script lang="ts">
  import type { ReaderAnnotation, Section } from '../types';
  import { safeFragmentHref } from '../sanitize';
  import Block from './Block.svelte';
  import InlineAnnotations from './InlineAnnotations.svelte';

  let {
    section,
    depth = 2,
    assetBaseUrl = '',
    registerMermaidSlot,
    annotationsByNode = null,
    annotationsUrl = null,
  }: {
    section: Section;
    depth?: number;
    assetBaseUrl?: string;
    registerMermaidSlot?: (source: string) => string | null;
    annotationsByNode?: Map<string, ReaderAnnotation[]> | null;
    annotationsUrl?: string | null;
  } = $props();

  const headingLevel = $derived(Math.min(6, Math.max(2, depth)));
  const headingTag = $derived(`h${headingLevel}` as 'h2' | 'h3' | 'h4' | 'h5' | 'h6');
  const sectionAnnotations = $derived(
    annotationsByNode ? (annotationsByNode.get(section.id) ?? []) : [],
  );
</script>

<section class="doc-section depth-{headingLevel}" id={section.id} data-node-id={section.id}>
  {#if sectionAnnotations.length > 0}
    <div class="annotated-block">
      <svelte:element this={headingTag} class="doc-heading">
        {section.heading}<a
          class="heading-anchor"
          href={safeFragmentHref(section.id)}
          aria-label="Link to section: {section.heading}"
        >#</a>
      </svelte:element>
      <InlineAnnotations items={sectionAnnotations} {annotationsUrl} />
    </div>
  {:else}
    <svelte:element this={headingTag} class="doc-heading">
      {section.heading}<a
        class="heading-anchor"
        href={safeFragmentHref(section.id)}
        aria-label="Link to section: {section.heading}"
      >#</a>
    </svelte:element>
  {/if}
  {#each section.children as child}
    <Block
      block={child}
      depth={headingLevel}
      {assetBaseUrl}
      {registerMermaidSlot}
      {annotationsByNode}
      {annotationsUrl}
    />
  {/each}
</section>
