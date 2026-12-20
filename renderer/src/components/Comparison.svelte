<script lang="ts">
  import type { Comparison } from '../types';
  import Inline from './Inline.svelte';

  let { block }: { block: Comparison } = $props();
</script>

<div
  class="comparison"
  id={block.id}
  data-node-id={block.id}
  role="region"
  aria-label={block.label ?? 'Plain-English and technical comparison'}
>
  {#if block.label}
    <div class="comparison-label">{block.label}</div>
  {/if}
  <div class="comparison-grid">
    <div class="comparison-card comparison-plain">
      <div class="comparison-card-heading">Plain English</div>
      <p><Inline nodes={block.plain} /></p>
    </div>
    <div class="comparison-card comparison-technical">
      <div class="comparison-card-heading">Technical</div>
      <p><Inline nodes={block.technical} /></p>
    </div>
  </div>
</div>
