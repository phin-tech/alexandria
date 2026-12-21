<script lang="ts">
  import { getContext } from 'svelte';
  import type { Inline as InlineNode } from '../types';
  import { sanitizeHref, safeFragmentHref } from '../sanitize';
  import {
    GLOSSARY_CONTEXT_KEY,
    lookupTerm,
    splitTextWithGlossary,
    type GlossaryEntry,
    type GlossaryIndex,
  } from '../glossary';
  import Inline from './Inline.svelte';

  let { nodes }: { nodes: InlineNode[] } = $props();

  const getGlossary = getContext<(() => GlossaryIndex) | undefined>(GLOSSARY_CONTEXT_KEY);
  const glossary = $derived(getGlossary ? getGlossary() : null);
  const getAnnotationsUrl = getContext<(() => string | null) | undefined>('alexandria:annotations_url');
  const annotationsUrl = $derived(getAnnotationsUrl ? getAnnotationsUrl() : null);
</script>

{#snippet renderTooltip(entry: GlossaryEntry)}
  <span class="term-tooltip" role="tooltip">
    <span class="term-tooltip-header">
      <strong class="term-tooltip-term">{entry.term}</strong>
      <span class="term-tooltip-badge term-tooltip-badge-{entry.source}">
        {entry.source === 'accepted' ? 'accepted' : entry.source === 'global' ? 'global' : 'glossary'}
      </span>
    </span>
    <span class="term-tooltip-body">{entry.meaning}</span>
  </span>
{/snippet}

{#snippet renderTermWithTooltip(label: string, entry: GlossaryEntry | null, fallbackRef?: string | null)}
  {#if entry}
    <span class="term-tooltip-wrap">
      {#if entry.href}
        <a class="term-link term-has-tooltip" href={entry.href}>{label}</a>
      {:else if fallbackRef}
        <a class="term-link term-has-tooltip" href={safeFragmentHref(fallbackRef)}>{label}</a>
      {:else if annotationsUrl}
        <a class="term-link term-has-tooltip" href={annotationsUrl}>{label}</a>
      {:else}
        <abbr class="term-plain term-has-tooltip" title={entry.meaning}>{label}</abbr>
      {/if}
      {@render renderTooltip(entry)}
    </span>
  {:else if fallbackRef}
    <a class="term-link" href={safeFragmentHref(fallbackRef)}>{label}</a>
  {:else}
    <span class="term-plain">{label}</span>
  {/if}
{/snippet}

{#each nodes as node}
  {#if node.type === 'text'}
    {#each splitTextWithGlossary(node.text, glossary) as seg}
      {#if seg.type === 'match'}
        {@render renderTermWithTooltip(seg.text, seg.entry)}
      {:else}
        {seg.text}
      {/if}
    {/each}
  {:else if node.type === 'strong'}
    <strong><Inline nodes={node.children} /></strong>
  {:else if node.type === 'em'}
    <em><Inline nodes={node.children} /></em>
  {:else if node.type === 'strike'}
    <del><Inline nodes={node.children} /></del>
  {:else if node.type === 'code'}
    <code class="inline-code">{node.text}</code>
  {:else if node.type === 'math'}
    <span class="inline-math" role="math" aria-label={node.text}>{node.text}</span>
  {:else if node.type === 'link'}
    {#if sanitizeHref(node.href) !== null}
      <a href={sanitizeHref(node.href)} title={node.title ?? undefined} rel="noopener noreferrer">{node.text}</a>
    {:else}
      <span class="unsafe-link" title="Unsafe link removed">{node.text}</span>
    {/if}
  {:else if node.type === 'cite'}
    <a class="cite-link" href={safeFragmentHref(node.ref, 'ref-')}>{node.text}</a>
  {:else if node.type === 'term'}
    {@render renderTermWithTooltip(node.text, lookupTerm(glossary, node.text, node.ref), node.ref)}
  {/if}
{/each}
