import { renderMermaidSVG } from 'beautiful-mermaid';
import { sanitizeMermaidSvg } from '../../renderer/src/svgSanitizer';

export { sanitizeMermaidSvg };

const THEME_CSS =
  ':root, svg { --mermaid-bg: #faf9f6; --mermaid-fg: #1c1917; --mermaid-line: #8c847a; --mermaid-accent: #1d4ed8; --mermaid-muted: #6f6861; --mermaid-surface: #f3f1ec; --mermaid-border: #cfc9bc; }\n' +
  '@media (prefers-color-scheme: dark) { :root, svg { --mermaid-bg: #1d1b19; --mermaid-fg: #eceae4; --mermaid-line: #78716c; --mermaid-accent: #7aa2ff; --mermaid-muted: #9a938a; --mermaid-surface: #25221f; --mermaid-border: #49433c; } }\n';

/**
 * Renders a Mermaid diagram source string to a sanitized, self-contained SVG
 * using beautiful-mermaid (synchronous, zero DOM, zero external font requests)
 * with automatic light/dark `@media (prefers-color-scheme: dark)` CSS vars.
 */
export function renderMermaidSafe(source: string): string | null {
  if (typeof source !== 'string' || source.trim().length === 0) {
    return null;
  }

  let rawSvg: string;
  try {
    rawSvg = renderMermaidSVG(source, {
      bg: 'var(--mermaid-bg, #faf9f6)',
      fg: 'var(--mermaid-fg, #1c1917)',
      line: 'var(--mermaid-line, #8c847a)',
      accent: 'var(--mermaid-accent, #1d4ed8)',
      muted: 'var(--mermaid-muted, #6f6861)',
      surface: 'var(--mermaid-surface, #f3f1ec)',
      border: 'var(--mermaid-border, #cfc9bc)',
      font: 'Inter',
      transparent: true,
    });
  } catch {
    return null;
  }

  const sanitized = sanitizeMermaidSvg(rawSvg, { scopeToContainer: true });
  if (!sanitized) return null;

  return sanitized.includes('<style>')
    ? sanitized.replace('<style>', `<style>\n${THEME_CSS}`)
    : sanitized;
}
