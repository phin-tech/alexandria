import { createHash } from 'node:crypto';
import { render } from 'svelte/server';
import Document from './components/Document.svelte';
import documentCss from './styles/document.css?raw';
import { escapeHtml, normalizeRenderInput } from './sanitize';
import type { DocumentAST, RenderInput, RenderResult } from './types';

export const CONTENT_SECURITY_POLICY =
  "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' https: http:;";

// Static snapshots ship zero JS/hydration, so strip Svelte 5's hydration comment markers.
// Untrusted content is always escaped by Svelte (`<!--` becomes `&lt;!--`), never raw HTML.
const SVELTE_HYDRATION_COMMENT_RE = /<!--(?:\[(?:-?\d+)?|\]|)-->/g;

/**
 * Renders a validated Alexandria DocumentAST (or RenderInput wrapper)
 * into a self-contained, static HTML5 snapshot with strict CSP and inlined CSS.
 */
export function renderDocument(input: RenderInput | DocumentAST): RenderResult {
  const { ast, manifest, options } = normalizeRenderInput(input);

  const { body: rawBody } = render(Document, {
    props: {
      ast,
      manifest: manifest ?? null,
      options: options ?? {},
    },
  });
  const body = rawBody.replace(SVELTE_HYDRATION_COMMENT_RE, '');

  const safeLang = escapeHtml(ast.lang || 'en');
  const safeTitle = escapeHtml(ast.title);
  const safeCsp = escapeHtml(CONTENT_SECURITY_POLICY);

  const html = `<!DOCTYPE html>
<html lang="${safeLang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="${safeCsp}">
<title>${safeTitle}</title>
<style>
${documentCss}
</style>
</head>
<body>
${body}
</body>
</html>
`;

  const sha256 = createHash('sha256').update(html, 'utf8').digest('hex');

  return { html, sha256 };
}
