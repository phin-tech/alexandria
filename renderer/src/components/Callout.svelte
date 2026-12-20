<script lang="ts">
  import type { Callout, CalloutKind } from '../types';
  import Inline from './Inline.svelte';

  let { block }: { block: Callout } = $props();

  const KIND_LABELS: Record<CalloutKind, string> = {
    note: 'Note',
    tip: 'Tip',
    warning: 'Warning',
    caution: 'Caution',
    important: 'Important',
  };

  const label = $derived(KIND_LABELS[block.kind]);
</script>

<aside class="callout callout-{block.kind}" id={block.id} data-node-id={block.id} role="note">
  <div class="callout-header">
    <svg
      class="callout-icon"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      {#if block.kind === 'warning' || block.kind === 'caution'}
        <path d="M8 2.2 14.3 13.5H1.7L8 2.2Z" />
        <path d="M8 6.5v3" />
        <circle cx="8" cy="11.5" r="0.4" fill="currentColor" stroke="none" />
      {:else if block.kind === 'tip'}
        <path d="M6.2 11.5h3.6M6.8 13.5h2.4M8 2a4 4 0 0 0-2.1 7.4c.4.3.7.7.8 1.2h2.6c.1-.5.4-.9.8-1.2A4 4 0 0 0 8 2Z" />
      {:else if block.kind === 'important'}
        <circle cx="8" cy="8" r="6" />
        <path d="M8 5v3.5" />
        <circle cx="8" cy="11" r="0.4" fill="currentColor" stroke="none" />
      {:else}
        <circle cx="8" cy="8" r="6" />
        <path d="M8 7.5v3.5" />
        <circle cx="8" cy="5.2" r="0.4" fill="currentColor" stroke="none" />
      {/if}
    </svg>
    {#if block.title}
      <span>{block.title}</span>
      <span class="callout-kind-tag">{label}</span>
    {:else}
      <span>{label}</span>
    {/if}
  </div>
  {#each block.paragraphs as paragraph}
    <p><Inline nodes={paragraph} /></p>
  {/each}
</aside>
