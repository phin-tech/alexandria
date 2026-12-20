<script lang="ts">
  import type { ReaderHeaderOptions } from '../types';
  import { sanitizeHeaderHref } from '../sanitize';

  let { header }: { header: ReaderHeaderOptions } = $props();

  function isExternalUrl(url: string): boolean {
    return url.startsWith('http://') || url.startsWith('https://');
  }

  const safeBackUrl = $derived(sanitizeHeaderHref(header.back_url));
  const safeAnnotationsUrl = $derived(sanitizeHeaderHref(header.annotations_url));
  const versionLabel = $derived(
    typeof header.version === 'number' &&
      Number.isInteger(header.version) &&
      header.version >= 0
      ? `v${header.version}`
      : null,
  );
  const visibility = $derived(
    typeof header.visibility === 'string' && header.visibility.trim().length > 0
      ? header.visibility.trim()
      : null,
  );
  const status = $derived(
    typeof header.status === 'string' && header.status.trim().length > 0
      ? header.status.trim()
      : null,
  );
  const provenanceLabel = $derived(
    typeof header.provenance_label === 'string' && header.provenance_label.trim().length > 0
      ? header.provenance_label.trim()
      : null,
  );
  const annotationsCount = $derived(
    typeof header.annotations_count === 'number' &&
      Number.isInteger(header.annotations_count) &&
      header.annotations_count >= 0
      ? header.annotations_count
      : null,
  );
  const annotationsLabel = $derived(
    annotationsCount !== null ? `Annotations (${annotationsCount})` : 'Annotations',
  );
  const hasVisibleContent = $derived(
    Boolean(
      safeBackUrl ||
        versionLabel ||
        visibility ||
        status ||
        provenanceLabel ||
        safeAnnotationsUrl,
    ),
  );
  const visibilityClass = $derived(
    visibility === 'shared'
      ? 'reader-header-visibility reader-header-visibility-shared'
      : 'reader-header-visibility',
  );
</script>

{#if hasVisibleContent}
  <nav class="reader-header" aria-label="Document reader bar">
    <div class="reader-header-inner">
      <div class="reader-header-left">
        {#if safeBackUrl}
          <a
            class="reader-header-back"
            href={safeBackUrl}
            rel={isExternalUrl(safeBackUrl) ? 'noopener noreferrer' : undefined}
          >← Alexandria</a>
        {/if}
        {#if versionLabel}
          <span class="reader-header-version">{versionLabel}</span>
        {/if}
        {#if visibility}
          <span class={visibilityClass}>{visibility}</span>
        {/if}
        {#if status}
          <span class="reader-header-status">{status}</span>
        {/if}
        {#if provenanceLabel}
          <span class="reader-header-provenance">{provenanceLabel}</span>
        {/if}
      </div>

      {#if safeAnnotationsUrl}
        <a
          class="reader-header-annotations"
          href={safeAnnotationsUrl}
          rel={isExternalUrl(safeAnnotationsUrl) ? 'noopener noreferrer' : undefined}
        >{annotationsLabel}</a>
      {/if}
    </div>
  </nav>
{/if}
