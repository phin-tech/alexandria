<script lang="ts">
  import type { ReaderAnnotation } from '../types';
  import { sanitizeHeaderHref } from '../sanitize';

  let {
    items,
    annotationsUrl = null,
    inlineOnly = false,
  }: {
    items: ReaderAnnotation[];
    annotationsUrl?: string | null;
    inlineOnly?: boolean;
  } = $props();

  const count = $derived(items.length);
  const hasOpen = $derived(items.some((a) => a.status === 'open'));
  const safeManageUrl = $derived(sanitizeHeaderHref(annotationsUrl));
</script>

{#if count > 0}
  <details class="inline-ann {inlineOnly ? 'inline-ann-flow' : ''}" data-annotation-count={count}>
    <summary
      class="inline-ann-bubble {hasOpen ? 'inline-ann-bubble-open' : 'inline-ann-bubble-resolved'}"
      aria-label="{count} inline {count === 1 ? 'annotation' : 'annotations'}"
      title="{count} {count === 1 ? 'annotation' : 'annotations'} — click to expand"
    >
      <svg
        class="inline-ann-icon"
        viewBox="0 0 16 16"
        width="13"
        height="13"
        aria-hidden="true"
        fill="none"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <path d="M2.5 3.5h11a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H7l-3 2.5v-2.5H2.5a1 1 0 0 1-1-1v-6a1 1 0 0 1 1-1Z" />
      </svg>
      <span>{count}</span>
    </summary>
    <div class="inline-ann-popover" role="note" aria-label="Annotations for this passage">
      {#each items as ann}
        <div class="inline-ann-card inline-ann-status-{ann.status}">
          <div class="inline-ann-meta">
            <span class="inline-ann-kind inline-ann-kind-{ann.kind}">{ann.kind}</span>
            <span class="inline-ann-status">{ann.status}</span>
            {#if ann.incorporated_version}
              <span class="inline-ann-inc">in v{ann.incorporated_version}</span>
            {/if}
          </div>
          {#if ann.anchor_quote}
            <blockquote class="inline-ann-quote">{ann.anchor_quote}</blockquote>
          {/if}
          {#if ann.term}
            <div class="inline-ann-heading">{ann.term}</div>
          {:else if ann.title}
            <div class="inline-ann-heading">{ann.title}</div>
          {/if}
          <p class="inline-ann-body">{ann.body}</p>
          <div class="inline-ann-footer">
            {#if ann.origin_label}
              <span class="inline-ann-origin">{ann.origin_label}</span>
            {/if}
            {#if ann.author_label}
              <span class="inline-ann-author">{ann.author_label}</span>
            {/if}
          </div>
        </div>
      {/each}
      {#if safeManageUrl}
        <a
          class="inline-ann-manage"
          href={safeManageUrl}
          rel={safeManageUrl.startsWith('http') ? 'noopener noreferrer' : undefined}
        >
          Reply or review →
        </a>
      {/if}
    </div>
  </details>
{/if}
