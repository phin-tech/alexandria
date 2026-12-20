<script lang="ts">
  import type { Section } from '../types';
  import { safeFragmentHref } from '../sanitize';
  import Block from './Block.svelte';

  let {
    section,
    depth = 2,
    assetBaseUrl = '',
    registerMermaidSlot,
  }: {
    section: Section;
    depth?: number;
    assetBaseUrl?: string;
    registerMermaidSlot?: (source: string) => string | null;
  } = $props();

  const headingLevel = $derived(Math.min(6, Math.max(2, depth)));
  const headingTag = $derived(`h${headingLevel}` as 'h2' | 'h3' | 'h4' | 'h5' | 'h6');
</script>

<section class="doc-section depth-{headingLevel}" id={section.id} data-node-id={section.id}>
  <svelte:element this={headingTag} class="doc-heading">
    {section.heading}<a
      class="heading-anchor"
      href={safeFragmentHref(section.id)}
      aria-label="Link to section: {section.heading}"
    >#</a>
  </svelte:element>
  {#each section.children as child}
    <Block block={child} depth={headingLevel} {assetBaseUrl} {registerMermaidSlot} />
  {/each}
</section>
