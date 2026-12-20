<script lang="ts">
  import type { Reference } from '../types';
  import { sanitizeHref } from '../sanitize';

  let { references }: { references: Reference[] } = $props();

  const items = $derived(
    references.map((ref) => ({
      ref,
      safeUrl: ref.url ? sanitizeHref(ref.url) : null,
    })),
  );
</script>

{#if references.length > 0}
  <section class="references" id="references" aria-labelledby="references-heading">
    <h2 class="doc-heading" id="references-heading">References</h2>
    <ol class="references-list">
      {#each items as item}
        <li class="reference-item" id="ref-{item.ref.id}" data-node-id={item.ref.id}>
          <div class="reference-entry">
            {#if item.safeUrl}
              <a class="reference-title" href={item.safeUrl} rel="noopener noreferrer">{item.ref.title}</a>
            {:else}
              <span class="reference-title">{item.ref.title}</span>
            {/if}
            {#if item.ref.authors}
              <span class="reference-authors">. {item.ref.authors}</span>
            {/if}
            {#if item.ref.year}
              <span class="reference-year"> ({item.ref.year})</span>
            {/if}
          </div>
          {#if item.ref.note}
            <div class="reference-note">{item.ref.note}</div>
          {/if}
        </li>
      {/each}
    </ol>
  </section>
{/if}
