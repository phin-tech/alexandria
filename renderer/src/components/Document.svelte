<script lang="ts">
  import type { DocumentAST, Manifest, RenderOptions, Section as SectionNode } from '../types';
  import { safeFragmentHref } from '../sanitize';
  import Inline from './Inline.svelte';
  import ReaderHeader from './ReaderHeader.svelte';
  import Section from './Section.svelte';
  import References from './References.svelte';

  let {
    ast,
    manifest = null,
    options = {},
    registerMermaidSlot,
  }: {
    ast: DocumentAST;
    manifest?: Manifest | null;
    options?: RenderOptions;
    registerMermaidSlot?: (source: string) => string | null;
  } = $props();

  interface TocEntry {
    id: string;
    heading: string;
    children: TocEntry[];
  }

  function extractToc(sections: SectionNode[]): TocEntry[] {
    return sections.map((sec) => ({
      id: sec.id,
      heading: sec.heading,
      children: extractToc(
        sec.children.filter((c): c is SectionNode => c.type === 'section'),
      ),
    }));
  }

  const toc = $derived(extractToc(ast.sections));
  const assetBaseUrl = $derived(options.asset_base_url ?? '');
  const readerHeader = $derived(options.reader_header ?? null);
  const hasAuthors = $derived(Boolean(ast.meta?.authors && ast.meta.authors.length > 0));
  const hasTags = $derived(Boolean(ast.meta?.tags && ast.meta.tags.length > 0));
  const hasCreated = $derived(Boolean(ast.meta?.created));
  const hasUpdated = $derived(Boolean(ast.meta?.updated));
  const hasMeta = $derived(hasAuthors || hasTags || hasCreated || hasUpdated);
  const provenanceEntries = $derived.by(() => {
    const prov = manifest?.provenance;
    if (!prov || typeof prov !== 'object') return [];
    return Object.entries(prov)
      .filter(([, v]) => v !== null && v !== undefined && String(v).trim() !== '')
      .map(([k, v]) => ({
        key: k,
        value: typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean'
          ? String(v)
          : JSON.stringify(v),
      }));
  });
</script>

{#snippet tocList(entries: TocEntry[])}
  <ul class="toc-list">
    {#each entries as entry}
      <li class="toc-item">
        <a class="toc-link" href={safeFragmentHref(entry.id)}>{entry.heading}</a>
        {#if entry.children.length > 0}
          {@render tocList(entry.children)}
        {/if}
      </li>
    {/each}
  </ul>
{/snippet}

{#if readerHeader}
  <ReaderHeader header={readerHeader} />
{/if}

<article class="document" id={ast.id} data-node-id={ast.id} data-ast-version={ast.version}>
  <header class="doc-header">
    {#if ast.meta?.status || ast.id}
      <div class="doc-eyebrow">
        {#if ast.meta?.status}
          <span class="status-badge">{ast.meta.status}</span>
        {/if}
        <span class="doc-id-chip">{ast.id}</span>
      </div>
    {/if}

    <h1 class="doc-title">{ast.title}</h1>

    {#if ast.subtitle}
      <p class="doc-subtitle">{ast.subtitle}</p>
    {/if}

    {#if ast.summary && ast.summary.length > 0}
      <div class="doc-summary">
        <p><Inline nodes={ast.summary} /></p>
      </div>
    {/if}

    {#if ast.meta && hasMeta}
      <div class="doc-meta">
        {#if hasAuthors}
          <span class="meta-group">
            <span class="meta-label">By</span>
            <span>{ast.meta.authors?.join(', ')}</span>
          </span>
        {/if}
        {#if hasCreated}
          <span class="meta-group">
            <span class="meta-label">Created</span>
            <time datetime={ast.meta.created ?? undefined}>{ast.meta.created}</time>
          </span>
        {/if}
        {#if hasUpdated}
          <span class="meta-group">
            <span class="meta-label">Updated</span>
            <time datetime={ast.meta.updated ?? undefined}>{ast.meta.updated}</time>
          </span>
        {/if}
        {#if hasTags}
          <span class="meta-group" aria-label="Tags">
            {#each ast.meta.tags ?? [] as tag}
              <span class="tag-chip">{tag}</span>
            {/each}
          </span>
        {/if}
      </div>
    {/if}
  </header>

  {#if toc.length > 0}
    <nav class="toc" aria-label="Table of contents">
      <div class="toc-title">Contents</div>
      {@render tocList(toc)}
      {#if ast.references && ast.references.length > 0}
        <ul class="toc-list">
          <li class="toc-item">
            <a class="toc-link" href="#references">References</a>
          </li>
        </ul>
      {/if}
    </nav>
  {/if}

  <main class="doc-body">
    {#each ast.sections as section}
      <Section {section} depth={2} {assetBaseUrl} {registerMermaidSlot} />
    {/each}

    {#if ast.references && ast.references.length > 0}
      <References references={ast.references} />
    {/if}
  </main>

  {#if provenanceEntries.length > 0}
    <footer class="doc-footer" aria-label="Document provenance">
      <div class="provenance-title">Provenance (untrusted metadata)</div>
      <ul class="provenance-items">
        {#each provenanceEntries as entry}
          <li><strong>{entry.key}:</strong> {entry.value}</li>
        {/each}
      </ul>
    </footer>
  {/if}
</article>
