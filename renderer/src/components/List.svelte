<script lang="ts">
  import type { List } from '../types';
  import Inline from './Inline.svelte';

  let { block }: { block: List } = $props();
</script>

{#if block.ordered}
  <ol class="doc-list" id={block.id} data-node-id={block.id}>
    {#each block.items as item}
      <li><Inline nodes={item} /></li>
    {/each}
  </ol>
{:else}
  <ul class="doc-list" id={block.id} data-node-id={block.id}>
    {#each block.items as item}
      <li><Inline nodes={item} /></li>
    {/each}
  </ul>
{/if}
