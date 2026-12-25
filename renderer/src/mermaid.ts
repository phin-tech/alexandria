import { renderMermaidSVG } from 'beautiful-mermaid';
import { sanitizeMermaidSvg } from './svgSanitizer';

export { sanitizeMermaidSvg };

/**
 * Renders a Mermaid diagram source string to a sanitized, self-contained SVG
 * using beautiful-mermaid (synchronous, zero DOM, zero external font requests).
 * Returns null on empty/unsupported/invalid input or if sanitization rejects the SVG.
 */
export function renderMermaidSafe(source: string): string | null {
  if (typeof source !== 'string' || source.trim().length === 0) {
    return null;
  }

  let rawSvg: string;
  try {
    rawSvg = renderMermaidSVG(source, {
      bg: 'var(--mermaid-bg)',
      fg: 'var(--mermaid-fg)',
      line: 'var(--mermaid-line)',
      accent: 'var(--mermaid-accent)',
      muted: 'var(--mermaid-muted)',
      surface: 'var(--mermaid-surface)',
      border: 'var(--mermaid-border)',
      font: 'Inter',
      transparent: true,
    });
  } catch {
    return null;
  }

  return sanitizeMermaidSvg(rawSvg);
}

/**
 * Renders a standalone SVG suitable for serving via `<img src="...svg">`
 * (uses direct hex colors so external SVG documents render without parent CSS vars).
 */
export function renderMermaidStandalone(source: string): string | null {
  if (typeof source !== 'string' || source.trim().length === 0) {
    return null;
  }

  let rawSvg: string;
  try {
    rawSvg = renderMermaidSVG(source, {
      bg: 'var(--m-bg, #faf9f6)',
      fg: 'var(--m-fg, #1c1917)',
      line: 'var(--m-line, #8c847a)',
      accent: 'var(--m-accent, #1d4ed8)',
      muted: 'var(--m-muted, #6f6861)',
      surface: 'var(--m-surface, #f3f1ec)',
      border: 'var(--m-border, #cfc9bc)',
      font: 'Inter',
      transparent: true,
    });
  } catch {
    return null;
  }

  const sanitized = sanitizeMermaidSvg(rawSvg, { scopeToContainer: false });
  if (!sanitized) return null;

  // Inject dark-mode custom property overrides right inside the SVG so external
  // `<img src="...svg">` embeds seamlessly match dark mode with zero JS.
  const themeCss =
    ':root, svg { --m-bg: #faf9f6; --m-fg: #1c1917; --m-line: #8c847a; --m-accent: #1d4ed8; --m-muted: #6f6861; --m-surface: #f3f1ec; --m-border: #cfc9bc; }\n' +
    '@media (prefers-color-scheme: dark) { :root, svg { --m-bg: #1d1b19; --m-fg: #eceae4; --m-line: #78716c; --m-accent: #7aa2ff; --m-muted: #9a938a; --m-surface: #25221f; --m-border: #49433c; } }\n';

  return sanitized.replace('<style>', `<style>\n${themeCss}`);
}
