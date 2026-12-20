<script lang="ts">
  import type { Definition } from '../types';
  import Inline from './Inline.svelte';

  let { block }: { block: Definition } = $props();
</script>

<dl class="definition" id={block.id} data-node-id={block.id}>
  <dt class="definition-term">{block.term}</dt>
  <dd class="definition-meaning"><Inline nodes={block.meaning} /></dd>
</dl>
