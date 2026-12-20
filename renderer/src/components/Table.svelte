<script lang="ts">
  import type { Table } from '../types';
  import Inline from './Inline.svelte';

  let { block }: { block: Table } = $props();
</script>

<figure class="table-block" id={block.id} data-node-id={block.id}>
  <div class="table-scroll">
    <table class="doc-table">
      {#if block.caption}
        <caption>{block.caption}</caption>
      {/if}
      <thead>
        <tr>
          {#each block.columns as col}
            <th scope="col" class="align-{col.align}">{col.label}</th>
          {/each}
        </tr>
      </thead>
      <tbody>
        {#each block.rows as row}
          <tr>
            {#each row as cell, colIdx}
              <td class="align-{block.columns[colIdx]?.align ?? 'left'}"><Inline nodes={cell} /></td>
            {/each}
          </tr>
        {/each}
      </tbody>
    </table>
  </div>
</figure>
