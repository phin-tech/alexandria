<script lang="ts">
  import type { Quote } from '../types';
  import Inline from './Inline.svelte';

  let { block }: { block: Quote } = $props();
</script>

<figure class="quote-block" id={block.id} data-node-id={block.id}>
  <blockquote>
    {#each block.paragraphs as paragraph}
      <p><Inline nodes={paragraph} /></p>
    {/each}
  </blockquote>
  {#if block.attribution}
    <figcaption><cite>— {block.attribution}</cite></figcaption>
  {/if}
</figure>
