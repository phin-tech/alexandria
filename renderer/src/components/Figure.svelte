<script lang="ts">
  import type { Figure } from '../types';
  import { sanitizeAssetSrc } from '../sanitize';
  import Inline from './Inline.svelte';

  let {
    block,
    assetBaseUrl = '',
    registerMermaidSlot,
  }: {
    block: Figure;
    assetBaseUrl?: string;
    registerMermaidSlot?: (source: string) => string | null;
  } = $props();

  const safeSrc = $derived(
    block.src ? sanitizeAssetSrc(block.src, assetBaseUrl) : null,
  );
  const srcWasRejected = $derived(Boolean(block.src && safeSrc === null));
  const mermaidSlot = $derived(
    block.diagram?.format === 'mermaid' && registerMermaidSlot
      ? registerMermaidSlot(block.diagram.content)
      : null,
  );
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
    {#if mermaidSlot}
      <div class="diagram-wrapper">
        <div class="figure-diagram-svg" role="img" aria-label={block.alt}>{mermaidSlot}</div>
        <details class="diagram-source-details">
          <summary class="diagram-source-summary">Mermaid source</summary>
          <pre
            class="diagram-content diagram-mermaid"
            aria-label={block.alt}
          ><code>{block.diagram.content}</code></pre>
        </details>
      </div>
    {:else}
      <div class="diagram-wrapper">
        <span class="diagram-format">{block.diagram.format}</span>
        <pre
          class="diagram-content diagram-{block.diagram.format}"
          aria-label={block.alt}
        ><code>{block.diagram.content}</code></pre>
      </div>
    {/if}
  {/if}

  {#if block.caption && block.caption.length > 0}
    <figcaption class="figure-caption">
      <Inline nodes={block.caption} />
    </figcaption>
  {/if}
</figure>
