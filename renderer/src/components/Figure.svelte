<script lang="ts">
  import type { Figure } from '../types';
  import { sanitizeAssetSrc } from '../sanitize';
  import Inline from './Inline.svelte';

  let { block, assetBaseUrl = '' }: { block: Figure; assetBaseUrl?: string } = $props();

  const safeSrc = $derived(
    block.src ? sanitizeAssetSrc(block.src, assetBaseUrl) : null,
  );
  const srcWasRejected = $derived(Boolean(block.src && safeSrc === null));
</script>

<figure class="figure-block" id={block.id} data-node-id={block.id}>
  {#if safeSrc}
    <img
      class="figure-image"
      src={safeSrc}
      alt={block.alt}
      loading="lazy"
      decoding="async"
    />
  {:else if srcWasRejected && !block.diagram}
    <p class="figure-omitted">Asset omitted: invalid or unsafe path ({block.alt})</p>
  {/if}

  {#if block.diagram}
    <div class="diagram-wrapper">
      <span class="diagram-format">{block.diagram.format}</span>
      <pre
        class="diagram-content diagram-{block.diagram.format}"
        aria-label={block.alt}
      ><code>{block.diagram.content}</code></pre>
    </div>
  {/if}

  {#if block.caption && block.caption.length > 0}
    <figcaption class="figure-caption">
      <Inline nodes={block.caption} />
    </figcaption>
  {/if}
</figure>
