/**
 * Lightweight, XSS-safe Mermaid syntax highlighter built with plain DOM nodes.
 * Zero innerHTML, zero external dependencies.
 */

const KEYWORDS = new Set([
  'flowchart',
  'graph',
  'sequenceDiagram',
  'classDiagram',
  'stateDiagram',
  'stateDiagram-v2',
  'erDiagram',
  'gantt',
  'pie',
  'journey',
  'mindmap',
  'timeline',
  'subgraph',
  'end',
  'participant',
  'actor',
  'note',
  'Note',
  'over',
  'of',
  'left',
  'right',
  'loop',
  'alt',
  'else',
  'opt',
  'par',
  'and',
  'rect',
  'activate',
  'deactivate',
  'as',
  'class',
  'classDef',
  'style',
  'linkStyle',
  'click',
  'title',
  'section',
  'autonumber',
  'state',
  'direction',
]);

const DIRECTIONS = new Set(['LR', 'RL', 'TB', 'TD', 'BT']);

// Ordered token matcher (first match wins)
const TOKEN_RE =
  /(%%[^\n]*)|("(?:\\.|[^"\\])*")|(-->|-.->|==>|<-->|->>|-->>|->|--x|-x|--\)|-\)|---|\.\.-|==|\|[^|\n]*\|)|(\[\(|\)\]|\[|\]|\{\{|\}\}|\{|\}|\(\(|\)\)|\((?!\))|\))|([A-Za-z_][A-Za-z0-9_-]*)|(\n)/g;

function appendSpan(parent: DocumentFragment, className: string | null, text: string) {
  if (!text) return;
  if (!className) {
    parent.appendChild(document.createTextNode(text));
    return;
  }
  const span = document.createElement('span');
  span.className = className;
  span.textContent = text;
  parent.appendChild(span);
}

/**
 * Populates `target` (<pre><code>) with safely escaped highlighted Mermaid tokens.
 * Appends a trailing newline when `code` ends with `\n` so `<pre>` height matches `<textarea>`.
 */
export function highlightMermaidInto(target: HTMLElement, code: string): void {
  const frag = document.createDocumentFragment();
  let lastIndex = 0;

  TOKEN_RE.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = TOKEN_RE.exec(code)) !== null) {
    if (match.index > lastIndex) {
      appendSpan(frag, null, code.slice(lastIndex, match.index));
    }

    const [full, comment, str, arrow, bracket, ident] = match;
    if (comment) {
      appendSpan(frag, 'mm-comment', comment);
    } else if (str) {
      appendSpan(frag, 'mm-string', str);
    } else if (arrow) {
      appendSpan(frag, arrow.startsWith('|') ? 'mm-edge-label' : 'mm-arrow', arrow);
    } else if (bracket) {
      appendSpan(frag, 'mm-bracket', bracket);
    } else if (ident) {
      if (KEYWORDS.has(ident)) {
        appendSpan(frag, 'mm-keyword', ident);
      } else if (DIRECTIONS.has(ident)) {
        appendSpan(frag, 'mm-direction', ident);
      } else {
        appendSpan(frag, 'mm-ident', ident);
      }
    } else {
      appendSpan(frag, null, full);
    }

    lastIndex = match.index + full.length;
  }

  if (lastIndex < code.length) {
    appendSpan(frag, null, code.slice(lastIndex));
  }

  // Trailing space keeps final empty line visible so <pre> and <textarea> heights match.
  if (code.endsWith('\n')) {
    frag.appendChild(document.createTextNode(' '));
  }

  target.replaceChildren(frag);
}
