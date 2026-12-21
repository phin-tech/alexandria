<script lang="ts">
  import type { MathBlock as MathBlockNode } from '../types';

  let { block }: { block: MathBlockNode } = $props();

  const pretty = $derived(formatMathReadable(block.content));

  function formatMathReadable(src: string): string {
    return src
      .replace(/\\alpha/g, 'α')
      .replace(/\\beta/g, 'β')
      .replace(/\\gamma/g, 'γ')
      .replace(/\\delta/g, 'δ')
      .replace(/\\epsilon/g, 'ε')
      .replace(/\\theta/g, 'θ')
      .replace(/\\lambda/g, 'λ')
      .replace(/\\mu/g, 'μ')
      .replace(/\\pi/g, 'π')
      .replace(/\\sigma/g, 'σ')
      .replace(/\\phi/g, 'φ')
      .replace(/\\omega/g, 'ω')
      .replace(/\\Delta/g, 'Δ')
      .replace(/\\Sigma/g, 'Σ')
      .replace(/\\sum/g, '∑')
      .replace(/\\prod/g, '∏')
      .replace(/\\int/g, '∫')
      .replace(/\\infty/g, '∞')
      .replace(/\\leq/g, '≤')
      .replace(/\\geq/g, '≥')
      .replace(/\\neq/g, '≠')
      .replace(/\\approx/g, '≈')
      .replace(/\\times/g, '×')
      .replace(/\\cdot/g, '·')
      .replace(/\\pm/g, '±')
      .replace(/\\in/g, '∈')
      .replace(/\\subset/g, '⊂')
      .replace(/\\to|\\rightarrow/g, '→')
      .replace(/\\Rightarrow/g, '⇒')
      .replace(/\\partial/g, '∂')
      .replace(/\\nabla/g, '∇')
      .replace(/\\sqrt\{([^}]+)\}/g, '√($1)')
      .replace(/\\frac\{([^}]+)\}\{([^}]+)\}/g, '($1) / ($2)');
  }
</script>

<figure class="math-block" id={block.id} data-node-id={block.id} data-math-source={block.content}>
  <div class="math-display" role="math" aria-label={block.content}>
    <span class="math-rendered">{pretty}</span>
  </div>
  {#if block.caption}
    <figcaption class="math-caption">{block.caption}</figcaption>
  {/if}
  <details class="math-source-toggle">
    <summary>LaTeX source</summary>
    <pre class="math-source"><code>{block.content}</code></pre>
  </details>
</figure>
