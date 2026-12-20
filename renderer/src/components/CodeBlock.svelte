<script lang="ts">
  import type { CodeBlock } from '../types';
  import { sanitizeLanguageClass } from '../sanitize';

  let { block }: { block: CodeBlock } = $props();
  const safeLang = $derived(sanitizeLanguageClass(block.language));
</script>

<figure class="code-block" id={block.id} data-node-id={block.id}>
  {#if block.filename || block.language}
    <div class="code-header">
      {#if block.filename}
        <span class="code-filename">{block.filename}</span>
      {/if}
      {#if block.language}
        <span class="code-lang">{block.language}</span>
      {/if}
    </div>
  {/if}
  <pre><code class={safeLang ? `language-${safeLang}` : undefined}>{block.content}</code></pre>
  {#if block.caption}
    <figcaption class="code-caption">{block.caption}</figcaption>
  {/if}
</figure>
