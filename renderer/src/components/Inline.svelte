<script lang="ts">
  import type { Inline as InlineNode } from '../types';
  import { sanitizeHref, safeFragmentHref } from '../sanitize';
  import Inline from './Inline.svelte';

  let { nodes }: { nodes: InlineNode[] } = $props();
</script>

{#each nodes as node}
  {#if node.type === 'text'}
    {node.text}
  {:else if node.type === 'strong'}
    <strong><Inline nodes={node.children} /></strong>
  {:else if node.type === 'em'}
    <em><Inline nodes={node.children} /></em>
  {:else if node.type === 'code'}
    <code class="inline-code">{node.text}</code>
  {:else if node.type === 'link'}
    {#if sanitizeHref(node.href) !== null}
      <a href={sanitizeHref(node.href)} title={node.title ?? undefined} rel="noopener noreferrer">{node.text}</a>
    {:else}
      <span class="unsafe-link" title="Unsafe link removed">{node.text}</span>
    {/if}
  {:else if node.type === 'cite'}
    <a class="cite-link" href={safeFragmentHref(node.ref, 'ref-')}>{node.text}</a>
  {:else if node.type === 'term'}
    {#if node.ref}
      <a class="term-link" href={safeFragmentHref(node.ref)}>{node.text}</a>
    {:else}
      <span class="term-plain">{node.text}</span>
    {/if}
  {/if}
{/each}
