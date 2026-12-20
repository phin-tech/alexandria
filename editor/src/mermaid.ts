import { renderMermaidSVG } from 'beautiful-mermaid';

const FORBIDDEN_TAGS = new Set([
  'script',
  'foreignobject',
  'iframe',
  'object',
  'embed',
  'applet',
  'link',
  'meta',
  'base',
  'form',
  'input',
  'button',
  'textarea',
  'select',
  'audio',
  'video',
  'image',
  'animate',
  'animatetransform',
  'set',
  'handler',
  'listener',
]);

const URL_ATTRS = new Set(['href', 'xlink:href', 'src', 'action', 'formaction']);

const DANGEROUS_CSS_RE =
  /@import|expression\s*\(|behavior\s*:|-moz-binding|javascript\s*:|vbscript\s*:|data\s*:|url\s*\(\s*(?!['"]?#)/i;

const STYLE_TAG_RE = /<style\b([^>]*)>([\s\S]*?)<\/style>/gi;
const IMPORT_RULE_RE = /@import\s+(?:url\([^)]*\)|"[^"]*"|'[^']*')[^;]*;?\s*/gi;

function sanitizeStyleContent(rawCss: string, scopeToContainer = true): string | null {
  // Remove @import rules (beautiful-mermaid emits a Google Fonts @import by default).
  let css = rawCss.replace(IMPORT_RULE_RE, '');

  // Reject any remaining dangerous CSS constructs or non-fragment url() references.
  if (DANGEROUS_CSS_RE.test(css)) {
    return null;
  }

  if (scopeToContainer) {
    // Scope bare element/class selectors so inline SVG <style> rules never leak to
    // other SVGs on the page.
    css = css
      .replace(/(^|\n)([ \t]*)text\s*\{/g, '$1$2.figure-diagram-svg svg text {')
      .replace(/(^|\n)([ \t]*)\.mono\s*\{/g, '$1$2.figure-diagram-svg svg .mono {')
      .replace(/(^|\n)([ \t]*)svg\s*\{/g, '$1$2.figure-diagram-svg svg {')
      .replace(
        /(^|\n)([ \t]*)(\.xychart-[A-Za-z0-9_-]+(?:\s*:[A-Za-z0-9_-]+|\s+\.xychart-[A-Za-z0-9_-]+)*)\s*\{/g,
        '$1$2.figure-diagram-svg svg $3 {',
      )
      .replace(
        /font-family:\s*'[^']*'\s*,\s*system-ui\s*,\s*sans-serif\s*;/g,
        'font-family: var(--font-sans);',
      );
  } else {
    css = css.replace(
      /font-family:\s*'[^']*'\s*,\s*system-ui\s*,\s*sans-serif\s*;/g,
      "font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;",
    );
  }

  return css;
}

/**
 * Validates that an SVG opening tag's attributes contain no event handlers,
 * unsafe URLs, or dangerous CSS inside style="...".
 */
function validateTagAttributes(rawAttrs: string): boolean {
  let i = 0;
  const len = rawAttrs.length;

  while (i < len) {
    while (i < len && /\s/.test(rawAttrs[i]!)) i++;
    if (i >= len || rawAttrs[i] === '/') break;

    const nameStart = i;
    while (i < len && !/[\s=/>]/.test(rawAttrs[i]!)) i++;
    const name = rawAttrs.slice(nameStart, i).toLowerCase();
    if (!name) return false;

    if (name.startsWith('on')) {
      return false;
    }

    while (i < len && /\s/.test(rawAttrs[i]!)) i++;

    let value = '';
    if (i < len && rawAttrs[i] === '=') {
      i++;
      while (i < len && /\s/.test(rawAttrs[i]!)) i++;
      if (i >= len) return false;

      const quote = rawAttrs[i];
      if (quote === '"' || quote === "'") {
        i++;
        const valStart = i;
        while (i < len && rawAttrs[i] !== quote) i++;
        if (i >= len) return false;
        value = rawAttrs.slice(valStart, i);
        i++;
      } else {
        const valStart = i;
        while (i < len && !/[\s>]/.test(rawAttrs[i]!)) i++;
        value = rawAttrs.slice(valStart, i);
      }
    }

    if (URL_ATTRS.has(name)) {
      const trimmedVal = value.trim();
      if (!trimmedVal.startsWith('#') || /\s/.test(trimmedVal)) {
        return false;
      }
    }

    if (name === 'style' && DANGEROUS_CSS_RE.test(value)) {
      return false;
    }
  }

  return true;
}

/**
 * Validates and sanitizes an SVG string produced by beautiful-mermaid.
 * Returns null if any disallowed tag, attribute, comment, PI, or URL is found.
 */
export function sanitizeMermaidSvg(
  rawSvg: string,
  options?: { scopeToContainer?: boolean },
): string | null {
  const scopeToContainer = options?.scopeToContainer ?? true;
  if (typeof rawSvg !== 'string') {
    return null;
  }
  const trimmed = rawSvg.trim();
  if (!trimmed.startsWith('<svg') || !trimmed.endsWith('</svg>')) {
    return null;
  }
  if (trimmed.includes('<!--') || trimmed.includes('<?') || /<!/i.test(trimmed)) {
    return null;
  }

  let styleFailed = false;
  const sanitized = trimmed.replace(STYLE_TAG_RE, (_match, rawAttrs: string, css: string) => {
    if (!validateTagAttributes(rawAttrs)) {
      styleFailed = true;
      return '';
    }
    const cleanCss = sanitizeStyleContent(css, scopeToContainer);
    if (cleanCss === null) {
      styleFailed = true;
      return '';
    }
    return `<style>${cleanCss}</style>`;
  });
  if (styleFailed) {
    return null;
  }

  const withoutStyleContent = sanitized.replace(STYLE_TAG_RE, '<style></style>');
  let pos = 0;
  const len = withoutStyleContent.length;

  while (pos < len) {
    const lt = withoutStyleContent.indexOf('<', pos);
    if (lt === -1) break;

    let cursor = lt + 1;
    let inQuote: '"' | "'" | null = null;
    while (cursor < len) {
      const ch = withoutStyleContent[cursor]!;
      if (inQuote) {
        if (ch === inQuote) inQuote = null;
      } else if (ch === '"' || ch === "'") {
        inQuote = ch;
      } else if (ch === '>') {
        break;
      }
      cursor++;
    }
    if (cursor >= len || inQuote) {
      return null;
    }

    const inner = withoutStyleContent.slice(lt + 1, cursor).trim();
    if (!inner) {
      return null;
    }

    if (inner.startsWith('/')) {
      const closeName = inner.slice(1).trim().toLowerCase();
      if (!/^[a-z][a-z0-9:_-]*$/.test(closeName) || FORBIDDEN_TAGS.has(closeName)) {
        return null;
      }
    } else {
      const tagMatch = /^([A-Za-z][A-Za-z0-9:_-]*)([\s\S]*)$/.exec(inner);
      if (!tagMatch) {
        return null;
      }
      const tagName = tagMatch[1]!.toLowerCase();
      const rawAttrs = tagMatch[2] ?? '';
      if (FORBIDDEN_TAGS.has(tagName)) {
        return null;
      }
      if (!validateTagAttributes(rawAttrs)) {
        return null;
      }
    }

    pos = cursor + 1;
  }

  return sanitized;
}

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
