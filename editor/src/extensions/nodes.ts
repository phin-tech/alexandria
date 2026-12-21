import { Node, mergeAttributes } from '@tiptap/core';
import Blockquote from '@tiptap/extension-blockquote';
import CodeBlockLowlight from '@tiptap/extension-code-block-lowlight';
import { Table, TableCell, TableHeader, TableRow } from '@tiptap/extension-table';
import UniqueID from '@tiptap/extension-unique-id';
import { common, createLowlight } from 'lowlight';
import { renderMermaidSafe } from '../mermaid';
import { highlightMermaidInto } from '../mermaidHighlight';
import type { CalloutKind, ChartSeries, DiagramFormat, TableAlign } from '../types';

const CALLOUT_KINDS: CalloutKind[] = ['note', 'tip', 'warning', 'caution', 'important'];
const DIAGRAM_FORMATS: DiagramFormat[] = ['mermaid', 'ascii', 'dot'];
const TABLE_ALIGNS: TableAlign[] = ['left', 'center', 'right'];

let idCounter = 1;
export function generateSafeId(prefix = 'blk'): string {
  const rand =
    typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function'
      ? crypto.randomUUID().slice(0, 8)
      : Math.random().toString(36).slice(2, 10);
  idCounter += 1;
  return `${prefix}-${rand}-${idCounter}`;
}

function setNodeAttrsAtPos(
  view: import('@tiptap/pm/view').EditorView,
  getPos: () => number | undefined,
  nodeTypeName: string,
  patch: Record<string, unknown>,
) {
  const pos = getPos();
  if (typeof pos !== 'number') return;
  const current = view.state.doc.nodeAt(pos);
  if (!current || current.type.name !== nodeTypeName) return;
  view.dispatch(
    view.state.tr.setNodeMarkup(pos, undefined, {
      ...current.attrs,
      ...patch,
    }),
  );
}

// ---------------------------------------------------------------------------
// Callout Node (<callout kind="note|tip|warning|caution|important">)
// ---------------------------------------------------------------------------

export const CalloutNode = Node.create({
  name: 'callout',
  group: 'block',
  content: 'paragraph+',
  defining: true,

  addAttributes() {
    return {
      id: {
        default: null,
        parseHTML: (el) => el.getAttribute('id') ?? el.getAttribute('data-id'),
        renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
      },
      kind: {
        default: 'note',
        parseHTML: (el) => {
          const val = el.getAttribute('data-kind') as CalloutKind | null;
          return val && CALLOUT_KINDS.includes(val) ? val : 'note';
        },
        renderHTML: (attrs) => ({ 'data-kind': attrs.kind ?? 'note' }),
      },
      title: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-title'),
        renderHTML: (attrs) => (attrs.title ? { 'data-title': attrs.title } : {}),
      },
    };
  },

  parseHTML() {
    return [{ tag: 'div[data-type="callout"]' }, { tag: 'aside.callout' }];
  },

  renderHTML({ HTMLAttributes }) {
    const kind = String(HTMLAttributes['data-kind'] ?? 'note');
    return [
      'div',
      mergeAttributes(HTMLAttributes, {
        'data-type': 'callout',
        class: `editor-callout callout callout-${kind}`,
      }),
      0,
    ];
  },

  addNodeView() {
    return ({ node, view, getPos }) => {
      let currentNode = node;
      const dom = document.createElement('div');
      const applyKindClass = (kind: string) => {
        dom.className = `editor-callout callout callout-${kind}`;
        dom.setAttribute('data-type', 'callout');
        dom.setAttribute('data-kind', kind);
        if (currentNode.attrs.id) dom.setAttribute('data-node-id', String(currentNode.attrs.id));
      };
      applyKindClass(String(node.attrs.kind ?? 'note'));

      const header = document.createElement('div');
      header.className = 'editor-callout-header callout-header';
      header.contentEditable = 'false';

      const select = document.createElement('select');
      select.className = 'editor-callout-kind';
      select.setAttribute('aria-label', 'Callout kind');
      for (const k of CALLOUT_KINDS) {
        const opt = document.createElement('option');
        opt.value = k;
        opt.textContent = k.toUpperCase();
        select.appendChild(opt);
      }
      select.value = String(node.attrs.kind ?? 'note');
      select.disabled = !view.editable;
      select.addEventListener('change', () => {
        if (!view.editable) return;
        setNodeAttrsAtPos(view, getPos, 'callout', { kind: select.value });
      });

      const titleInput = document.createElement('input');
      titleInput.type = 'text';
      titleInput.className = 'editor-callout-title';
      titleInput.placeholder = 'Optional title…';
      titleInput.value = typeof node.attrs.title === 'string' ? node.attrs.title : '';
      titleInput.readOnly = !view.editable;
      titleInput.addEventListener('input', () => {
        if (!view.editable) return;
        setNodeAttrsAtPos(view, getPos, 'callout', { title: titleInput.value || null });
      });

      header.append(select, titleInput);

      const contentDOM = document.createElement('div');
      contentDOM.className = 'editor-callout-body';

      dom.append(header, contentDOM);

      return {
        dom,
        contentDOM,
        update(updatedNode) {
          if (updatedNode.type.name !== 'callout') return false;
          currentNode = updatedNode;
          const kind = String(updatedNode.attrs.kind ?? 'note');
          applyKindClass(kind);
          if (select.value !== kind) select.value = kind;
          select.disabled = !view.editable;
          const title = typeof updatedNode.attrs.title === 'string' ? updatedNode.attrs.title : '';
          if (document.activeElement !== titleInput && titleInput.value !== title) {
            titleInput.value = title;
          }
          titleInput.readOnly = !view.editable;
          return true;
        },
        stopEvent(event) {
          return header.contains(event.target as globalThis.Node);
        },
        ignoreMutation(mutation) {
          return header.contains(mutation.target);
        },
      };
    };
  },
});

// ---------------------------------------------------------------------------
// Definition Node (<definition><term>...</term><meaning>...</meaning></definition>)
// ---------------------------------------------------------------------------

export const DefinitionNode = Node.create({
  name: 'definition',
  group: 'block',
  content: 'inline*',
  defining: true,

  addAttributes() {
    return {
      id: {
        default: null,
        parseHTML: (el) => el.getAttribute('id') ?? el.getAttribute('data-id'),
        renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
      },
      term: {
        default: '',
        parseHTML: (el) => el.getAttribute('data-term') ?? '',
        renderHTML: (attrs) => (attrs.term ? { 'data-term': attrs.term } : {}),
      },
    };
  },

  parseHTML() {
    return [{ tag: 'div[data-type="definition"]' }, { tag: 'dl.definition' }];
  },

  renderHTML({ HTMLAttributes }) {
    return [
      'div',
      mergeAttributes(HTMLAttributes, { 'data-type': 'definition', class: 'editor-definition definition' }),
      0,
    ];
  },

  addNodeView() {
    return ({ node, view, getPos }) => {
      const dom = document.createElement('div');
      dom.className = 'editor-definition definition';
      dom.setAttribute('data-type', 'definition');
      if (node.attrs.id) dom.setAttribute('data-node-id', String(node.attrs.id));

      const header = document.createElement('div');
      header.className = 'editor-definition-header';
      header.contentEditable = 'false';

      const termInput = document.createElement('input');
      termInput.type = 'text';
      termInput.className = 'editor-definition-term definition-term';
      termInput.placeholder = 'Defined term…';
      termInput.value = typeof node.attrs.term === 'string' ? node.attrs.term : '';
      termInput.readOnly = !view.editable;
      termInput.addEventListener('input', () => {
        if (!view.editable) return;
        setNodeAttrsAtPos(view, getPos, 'definition', { term: termInput.value });
      });

      header.append(termInput);

      const contentDOM = document.createElement('div');
      contentDOM.className = 'editor-definition-meaning definition-meaning';

      dom.append(header, contentDOM);

      return {
        dom,
        contentDOM,
        update(updatedNode) {
          if (updatedNode.type.name !== 'definition') return false;
          if (updatedNode.attrs.id) dom.setAttribute('data-node-id', String(updatedNode.attrs.id));
          const term = typeof updatedNode.attrs.term === 'string' ? updatedNode.attrs.term : '';
          if (document.activeElement !== termInput && termInput.value !== term) {
            termInput.value = term;
          }
          termInput.readOnly = !view.editable;
          return true;
        },
        stopEvent(event) {
          return header.contains(event.target as globalThis.Node);
        },
        ignoreMutation(mutation) {
          return header.contains(mutation.target);
        },
      };
    };
  },
});

// ---------------------------------------------------------------------------
// Comparison Node (<comparison label="..."><plain/><technical/></comparison>)
// ---------------------------------------------------------------------------

export const ComparisonPlainNode = Node.create({
  name: 'comparisonPlain',
  content: 'inline*',
  defining: true,
  isolating: true,

  parseHTML() {
    return [{ tag: 'div[data-type="comparison-plain"]' }];
  },

  renderHTML() {
    return ['div', { 'data-type': 'comparison-plain', class: 'comparison-card comparison-plain' }, 0];
  },

  addNodeView() {
    return () => {
      const dom = document.createElement('div');
      dom.className = 'comparison-card comparison-plain';
      dom.setAttribute('data-type', 'comparison-plain');

      const heading = document.createElement('div');
      heading.className = 'comparison-card-heading';
      heading.textContent = 'Plain English';
      heading.contentEditable = 'false';

      const contentDOM = document.createElement('p');
      contentDOM.className = 'comparison-card-body';

      dom.append(heading, contentDOM);

      return {
        dom,
        contentDOM,
        ignoreMutation(mutation) {
          return heading.contains(mutation.target);
        },
      };
    };
  },
});

export const ComparisonTechnicalNode = Node.create({
  name: 'comparisonTechnical',
  content: 'inline*',
  defining: true,
  isolating: true,

  parseHTML() {
    return [{ tag: 'div[data-type="comparison-technical"]' }];
  },

  renderHTML() {
    return [
      'div',
      { 'data-type': 'comparison-technical', class: 'comparison-card comparison-technical' },
      0,
    ];
  },

  addNodeView() {
    return () => {
      const dom = document.createElement('div');
      dom.className = 'comparison-card comparison-technical';
      dom.setAttribute('data-type', 'comparison-technical');

      const heading = document.createElement('div');
      heading.className = 'comparison-card-heading';
      heading.textContent = 'Technical';
      heading.contentEditable = 'false';

      const contentDOM = document.createElement('p');
      contentDOM.className = 'comparison-card-body';

      dom.append(heading, contentDOM);

      return {
        dom,
        contentDOM,
        ignoreMutation(mutation) {
          return heading.contains(mutation.target);
        },
      };
    };
  },
});

export const ComparisonNode = Node.create({
  name: 'comparison',
  group: 'block',
  content: 'comparisonPlain comparisonTechnical',
  defining: true,

  addAttributes() {
    return {
      id: {
        default: null,
        parseHTML: (el) => el.getAttribute('id') ?? el.getAttribute('data-id'),
        renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
      },
      label: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-label'),
        renderHTML: (attrs) => (attrs.label ? { 'data-label': attrs.label } : {}),
      },
    };
  },

  parseHTML() {
    return [{ tag: 'div[data-type="comparison"]' }, { tag: 'section.comparison' }];
  },

  renderHTML({ HTMLAttributes }) {
    return [
      'div',
      mergeAttributes(HTMLAttributes, { 'data-type': 'comparison', class: 'editor-comparison comparison' }),
      ['div', { class: 'comparison-grid' }, 0],
    ];
  },

  addNodeView() {
    return ({ node, view, getPos }) => {
      const dom = document.createElement('div');
      dom.className = 'editor-comparison comparison';
      dom.setAttribute('data-type', 'comparison');
      if (node.attrs.id) dom.setAttribute('data-node-id', String(node.attrs.id));

      const bar = document.createElement('div');
      bar.className = 'comparison-label editor-comparison-label';
      bar.contentEditable = 'false';

      const labelInput = document.createElement('input');
      labelInput.type = 'text';
      labelInput.className = 'editor-comparison-label-input';
      labelInput.placeholder = 'Comparison label…';
      labelInput.value = typeof node.attrs.label === 'string' ? node.attrs.label : '';
      labelInput.readOnly = !view.editable;
      labelInput.addEventListener('input', () => {
        if (!view.editable) return;
        setNodeAttrsAtPos(view, getPos, 'comparison', { label: labelInput.value || null });
      });

      bar.appendChild(labelInput);

      const contentDOM = document.createElement('div');
      contentDOM.className = 'comparison-grid';

      dom.append(bar, contentDOM);

      return {
        dom,
        contentDOM,
        update(updatedNode) {
          if (updatedNode.type.name !== 'comparison') return false;
          if (updatedNode.attrs.id) dom.setAttribute('data-node-id', String(updatedNode.attrs.id));
          const label = typeof updatedNode.attrs.label === 'string' ? updatedNode.attrs.label : '';
          if (document.activeElement !== labelInput && labelInput.value !== label) {
            labelInput.value = label;
          }
          labelInput.readOnly = !view.editable;
          return true;
        },
        stopEvent(event) {
          return bar.contains(event.target as globalThis.Node);
        },
        ignoreMutation(mutation) {
          return bar.contains(mutation.target);
        },
      };
    };
  },
});

// ---------------------------------------------------------------------------
// MermaidFigure Node (<figure alt="..."><diagram format="mermaid">...</diagram></figure>)
// ---------------------------------------------------------------------------

export interface MermaidFigureOptions {
  pubId?: string;
}

export const MermaidFigureNode = Node.create<MermaidFigureOptions>({
  name: 'mermaidFigure',
  group: 'block',
  atom: true,
  selectable: true,
  draggable: true,

  addOptions() {
    return { pubId: '' };
  },

  addAttributes() {
    return {
      id: { default: null },
      src: { default: null },
      alt: { default: 'Architecture diagram' },
      caption: { default: '' },
      format: { default: 'mermaid' },
      code: {
        default: 'graph LR\n  A[Client] --> B[Server]\n  B --> C[(Database)]',
      },
    };
  },

  parseHTML() {
    return [{ tag: 'figure[data-type="mermaid-figure"]' }];
  },

  renderHTML({ HTMLAttributes }) {
    return [
      'figure',
      mergeAttributes(HTMLAttributes, { 'data-type': 'mermaid-figure', class: 'figure-block' }),
    ];
  },

  addNodeView() {
    const pubId = this.options.pubId ?? '';
    return ({ node, view, getPos }) => {
      let currentNode = node;
      let editing = false;

      const dom = document.createElement('figure');
      dom.className = 'editor-figure figure-block';
      dom.setAttribute('data-type', 'mermaid-figure');
      dom.contentEditable = 'false';

      const toolbar = document.createElement('div');
      toolbar.className = 'editor-figure-toolbar';

      const formatSelect = document.createElement('select');
      formatSelect.className = 'editor-figure-format';
      formatSelect.setAttribute('aria-label', 'Diagram format');
      for (const fmt of DIAGRAM_FORMATS) {
        const opt = document.createElement('option');
        opt.value = fmt;
        opt.textContent = fmt.toUpperCase();
        formatSelect.appendChild(opt);
      }

      const toggleBtn = document.createElement('button');
      toggleBtn.type = 'button';
      toggleBtn.className = 'editor-figure-toggle';
      toggleBtn.textContent = 'Edit source';

      toolbar.append(toggleBtn);

      const preview = document.createElement('div');
      preview.className = 'figure-diagram-svg editor-figure-preview';

      const sourcePanel = document.createElement('div');
      sourcePanel.className = 'editor-figure-source';
      sourcePanel.hidden = true;

      // Syntax-highlighted overlay editor for Mermaid source
      const codeWrap = document.createElement('div');
      codeWrap.className = 'editor-figure-code-wrap';

      const highlightPre = document.createElement('pre');
      highlightPre.className = 'editor-figure-highlight';
      highlightPre.setAttribute('aria-hidden', 'true');
      const highlightCode = document.createElement('code');
      highlightPre.appendChild(highlightCode);

      const textarea = document.createElement('textarea');
      textarea.className = 'editor-figure-textarea';
      textarea.rows = 6;
      textarea.spellcheck = false;
      textarea.placeholder = 'graph LR\n  A --> B';

      codeWrap.append(highlightPre, textarea);

      const syncHighlight = (text: string, fmt: string) => {
        if (fmt === 'mermaid') {
          highlightMermaidInto(highlightCode, text);
          codeWrap.classList.add('is-highlighted');
        } else {
          highlightCode.textContent = text.endsWith('\n') ? `${text} ` : text;
          codeWrap.classList.remove('is-highlighted');
        }
      };

      const syncScroll = () => {
        highlightPre.scrollTop = textarea.scrollTop;
        highlightPre.scrollLeft = textarea.scrollLeft;
      };
      textarea.addEventListener('scroll', syncScroll);

      const metaRow = document.createElement('div');
      metaRow.className = 'editor-figure-meta-row';

      const altInput = document.createElement('input');
      altInput.type = 'text';
      altInput.className = 'editor-figure-alt-input';
      altInput.placeholder = 'Alt description…';

      const captionInput = document.createElement('input');
      captionInput.type = 'text';
      captionInput.className = 'editor-figure-caption-input';
      captionInput.placeholder = 'Figure caption…';

      metaRow.append(formatSelect, altInput, captionInput);
      sourcePanel.append(codeWrap, metaRow);

      const figcaption = document.createElement('figcaption');
      figcaption.className = 'figure-caption';

      const resolveImageUrl = (src: string): string => {
        const trimmed = src.trim();
        if (!trimmed) return '';
        if (trimmed.startsWith('/api/') || trimmed.startsWith('https://') || trimmed.startsWith('http://')) {
          return trimmed;
        }
        if (pubId) {
          return `/api/v1/documents/${encodeURIComponent(pubId)}/assets/${encodeURIComponent(trimmed)}`;
        }
        return trimmed;
      };

      const renderPreview = () => {
        const fmt = String(currentNode.attrs.format ?? 'mermaid');
        const code = String(currentNode.attrs.code ?? '');
        const src = typeof currentNode.attrs.src === 'string' ? currentNode.attrs.src.trim() : '';
        const isImage = Boolean(src) && !code.trim();
        const caption = String(currentNode.attrs.caption ?? '').trim();
        const alt = String(currentNode.attrs.alt ?? (isImage ? 'Image' : 'Diagram'));

        if (currentNode.attrs.id) dom.setAttribute('data-node-id', String(currentNode.attrs.id));
        formatSelect.value = fmt;
        formatSelect.hidden = isImage;
        formatSelect.disabled = !view.editable;
        codeWrap.hidden = isImage;
        toggleBtn.hidden = !view.editable;
        toggleBtn.textContent = editing ? 'Done' : isImage ? 'Caption / Alt' : 'Edit source';

        if (document.activeElement !== textarea && textarea.value !== code) {
          textarea.value = code;
        }
        syncHighlight(textarea.value, fmt);
        if (document.activeElement !== altInput && altInput.value !== alt) {
          altInput.value = alt;
        }
        if (document.activeElement !== captionInput && captionInput.value !== caption) {
          captionInput.value = caption;
        }

        preview.innerHTML = '';
        preview.classList.toggle('is-image', isImage);
        if (isImage) {
          const img = document.createElement('img');
          img.className = 'editor-figure-image';
          img.src = resolveImageUrl(src);
          img.alt = alt;
          img.loading = 'lazy';
          preview.appendChild(img);
        } else if (fmt === 'mermaid') {
          const svg = renderMermaidSafe(code);
          if (svg) {
            preview.innerHTML = svg;
          } else {
            const err = document.createElement('pre');
            err.className = 'editor-figure-fallback';
            err.textContent = code.trim()
              ? `Diagram preview unavailable — check Mermaid syntax.\n\n${code}`
              : 'Empty Mermaid diagram. Click "Edit source" to author a diagram.';
            preview.appendChild(err);
          }
        } else {
          const pre = document.createElement('pre');
          pre.className = 'diagram-content';
          pre.textContent = code;
          preview.appendChild(pre);
        }

        figcaption.textContent = caption;
        figcaption.hidden = !caption;
      };

      let debounceTimer: ReturnType<typeof setTimeout> | null = null;
      const commitAttrs = (patch: Record<string, unknown>) => {
        if (!view.editable) return;
        setNodeAttrsAtPos(view, getPos, 'mermaidFigure', patch);
      };

      formatSelect.addEventListener('change', () => {
        syncHighlight(textarea.value, formatSelect.value);
        commitAttrs({ format: formatSelect.value });
      });

      toggleBtn.addEventListener('click', () => {
        editing = !editing;
        sourcePanel.hidden = !editing;
        const code = String(currentNode.attrs.code ?? '');
        const src = typeof currentNode.attrs.src === 'string' ? currentNode.attrs.src.trim() : '';
        const isImage = Boolean(src) && !code.trim();
        toggleBtn.textContent = editing ? 'Done' : isImage ? 'Caption / Alt' : 'Edit source';
        if (editing) {
          if (isImage) captionInput.focus();
          else textarea.focus();
        }
      });

      textarea.addEventListener('input', () => {
        syncHighlight(textarea.value, formatSelect.value);
        syncScroll();
        if (debounceTimer) clearTimeout(debounceTimer);
        const val = textarea.value;
        debounceTimer = setTimeout(() => {
          commitAttrs({ code: val });
        }, 120);
      });

      altInput.addEventListener('input', () => {
        commitAttrs({ alt: altInput.value });
      });

      captionInput.addEventListener('input', () => {
        commitAttrs({ caption: captionInput.value });
      });

      dom.append(toolbar, preview, sourcePanel, figcaption);
      renderPreview();

      return {
        dom,
        update(updatedNode) {
          if (updatedNode.type.name !== 'mermaidFigure') return false;
          currentNode = updatedNode;
          renderPreview();
          return true;
        },
        stopEvent(event) {
          return (
            sourcePanel.contains(event.target as globalThis.Node) ||
            toolbar.contains(event.target as globalThis.Node)
          );
        },
        ignoreMutation() {
          return true;
        },
        destroy() {
          if (debounceTimer) clearTimeout(debounceTimer);
        },
      };
    };
  },
});

// ---------------------------------------------------------------------------
// Chart Node (preserves declarative <chart> data + renders safe SVG preview)
// ---------------------------------------------------------------------------

export const ChartNode = Node.create({
  name: 'chart',
  group: 'block',
  atom: true,
  selectable: true,

  addAttributes() {
    return {
      id: { default: null },
      chartType: { default: 'bar' },
      title: { default: null },
      caption: { default: null },
      unit: { default: null },
      series: { default: [] },
    };
  },

  parseHTML() {
    return [{ tag: 'figure[data-type="chart"]' }];
  },

  renderHTML({ HTMLAttributes }) {
    return ['figure', mergeAttributes(HTMLAttributes, { 'data-type': 'chart', class: 'chart-block' })];
  },

  addNodeView() {
    return ({ node }) => {
      const dom = document.createElement('figure');
      dom.className = 'chart-block editor-chart';
      dom.setAttribute('data-type', 'chart');
      dom.contentEditable = 'false';

      const render = (n: import('@tiptap/pm/model').Node) => {
        dom.innerHTML = '';
        if (n.attrs.id) dom.setAttribute('data-node-id', String(n.attrs.id));

        if (n.attrs.title) {
          const title = document.createElement('div');
          title.className = 'chart-title';
          title.textContent = String(n.attrs.title);
          dom.appendChild(title);
        }

        const series = Array.isArray(n.attrs.series) ? (n.attrs.series as ChartSeries[]) : [];
        const points = series[0]?.points ?? [];
        if (points.length === 0) {
          const empty = document.createElement('p');
          empty.className = 'chart-empty';
          empty.textContent = 'Chart has no data points.';
          dom.appendChild(empty);
        } else {
          const maxVal = Math.max(1, ...points.map((p) => Number(p.value) || 0));
          const svgNS = 'http://www.w3.org/2000/svg';
          const width = 560;
          const height = 190;
          const padL = 46;
          const padR = 16;
          const padT = 18;
          const padB = 34;
          const plotW = width - padL - padR;
          const plotH = height - padT - padB;

          const svg = document.createElementNS(svgNS, 'svg');
          svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
          svg.setAttribute('class', 'chart-svg');

          const axis = document.createElementNS(svgNS, 'line');
          axis.setAttribute('x1', String(padL));
          axis.setAttribute('y1', String(padT + plotH));
          axis.setAttribute('x2', String(width - padR));
          axis.setAttribute('y2', String(padT + plotH));
          axis.setAttribute('class', 'chart-axis');
          svg.appendChild(axis);

          const barSlot = plotW / points.length;
          const barW = Math.min(54, Math.max(18, barSlot * 0.56));

          points.forEach((pt, idx) => {
            const val = Number(pt.value) || 0;
            const barH = Math.max(2, (val / maxVal) * plotH);
            const x = padL + idx * barSlot + (barSlot - barW) / 2;
            const y = padT + plotH - barH;

            const rect = document.createElementNS(svgNS, 'rect');
            rect.setAttribute('x', String(x));
            rect.setAttribute('y', String(y));
            rect.setAttribute('width', String(barW));
            rect.setAttribute('height', String(barH));
            rect.setAttribute('rx', '3');
            rect.setAttribute('class', 'chart-bar chart-series-0');
            svg.appendChild(rect);

            const vLabel = document.createElementNS(svgNS, 'text');
            vLabel.setAttribute('x', String(x + barW / 2));
            vLabel.setAttribute('y', String(y - 5));
            vLabel.setAttribute('text-anchor', 'middle');
            vLabel.setAttribute('class', 'chart-value-label');
            vLabel.textContent = n.attrs.unit ? `${val} ${n.attrs.unit}` : String(val);
            svg.appendChild(vLabel);

            const xLabel = document.createElementNS(svgNS, 'text');
            xLabel.setAttribute('x', String(x + barW / 2));
            xLabel.setAttribute('y', String(padT + plotH + 18));
            xLabel.setAttribute('text-anchor', 'middle');
            xLabel.setAttribute('class', 'chart-tick-label');
            xLabel.textContent = String(pt.label ?? '');
            svg.appendChild(xLabel);
          });

          dom.appendChild(svg);
        }

        if (n.attrs.caption) {
          const cap = document.createElement('figcaption');
          cap.className = 'chart-caption';
          cap.textContent = String(n.attrs.caption);
          dom.appendChild(cap);
        }
      };

      render(node);

      return {
        dom,
        update(updatedNode) {
          if (updatedNode.type.name !== 'chart') return false;
          render(updatedNode);
          return true;
        },
        ignoreMutation() {
          return true;
        },
      };
    };
  },
});

// ---------------------------------------------------------------------------
// Blockquote (with attribution + id)
// ---------------------------------------------------------------------------

export const AlexandriaBlockquote = Blockquote.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      id: {
        default: null,
        parseHTML: (el) => el.getAttribute('id') ?? el.getAttribute('data-node-id'),
        renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
      },
      attribution: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-attribution'),
        renderHTML: (attrs) => (attrs.attribution ? { 'data-attribution': attrs.attribution } : {}),
      },
    };
  },

  renderHTML({ HTMLAttributes }) {
    return [
      'blockquote',
      mergeAttributes(HTMLAttributes, { class: 'editor-blockquote' }),
      0,
    ];
  },
});

// ---------------------------------------------------------------------------
// Tables (with id, caption, and column align)
// ---------------------------------------------------------------------------

export const AlexandriaTable = Table.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      id: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-node-id') ?? el.getAttribute('id'),
        renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
      },
      caption: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-caption'),
        renderHTML: (attrs) => (attrs.caption ? { 'data-caption': attrs.caption } : {}),
      },
    };
  },
});

export const AlexandriaTableRow = TableRow;

export const AlexandriaTableHeader = TableHeader.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      align: {
        default: 'left',
        parseHTML: (el) => {
          const val = (el.getAttribute('data-align') ?? el.style.textAlign ?? 'left') as TableAlign;
          return TABLE_ALIGNS.includes(val) ? val : 'left';
        },
        renderHTML: (attrs) => {
          const align = TABLE_ALIGNS.includes(attrs.align) ? attrs.align : 'left';
          return { 'data-align': align, class: `align-${align}` };
        },
      },
    };
  },
});

export const AlexandriaTableCell = TableCell.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      align: {
        default: 'left',
        parseHTML: (el) => {
          const val = (el.getAttribute('data-align') ?? el.style.textAlign ?? 'left') as TableAlign;
          return TABLE_ALIGNS.includes(val) ? val : 'left';
        },
        renderHTML: (attrs) => {
          const align = TABLE_ALIGNS.includes(attrs.align) ? attrs.align : 'left';
          return { 'data-align': align, class: `align-${align}` };
        },
      },
    };
  },
});

// ---------------------------------------------------------------------------
// CodeBlockLowlight (with common grammars + id/filename/caption)
// ---------------------------------------------------------------------------

const lowlightInstance = createLowlight(common);

export function createCodeBlockExtension() {
  return CodeBlockLowlight.extend({
    addAttributes() {
      return {
        ...this.parent?.(),
        id: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-node-id') ?? el.getAttribute('id'),
          renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
        },
        filename: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-filename'),
          renderHTML: (attrs) => (attrs.filename ? { 'data-filename': attrs.filename } : {}),
        },
        caption: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-caption'),
          renderHTML: (attrs) => (attrs.caption ? { 'data-caption': attrs.caption } : {}),
        },
      };
    },
  }).configure({
    lowlight: lowlightInstance,
    HTMLAttributes: {
      class: 'editor-code-block',
    },
  });
}

// ---------------------------------------------------------------------------
// Math Block (<math id="..." caption="...">LaTeX</math>)
// ---------------------------------------------------------------------------

export const MathBlockNode = Node.create({
  name: 'mathBlock',
  group: 'block',
  atom: true,
  selectable: true,

  addAttributes() {
    return {
      id: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-node-id') ?? el.getAttribute('id'),
        renderHTML: (attrs) => (attrs.id ? { 'data-node-id': attrs.id } : {}),
      },
      content: {
        default: 'E = mc^2',
        parseHTML: (el) => el.getAttribute('data-math-source') ?? el.textContent ?? '',
        renderHTML: (attrs) => ({ 'data-math-source': String(attrs.content ?? '') }),
      },
      caption: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-caption'),
        renderHTML: (attrs) => (attrs.caption ? { 'data-caption': attrs.caption } : {}),
      },
    };
  },

  parseHTML() {
    return [{ tag: 'figure[data-type="math"]' }];
  },

  renderHTML({ HTMLAttributes }) {
    return ['figure', mergeAttributes(HTMLAttributes, { 'data-type': 'math', class: 'math-block' })];
  },

  addNodeView() {
    return ({ node, view, getPos }) => {
      let currentNode = node;
      const dom = document.createElement('figure');
      dom.className = 'math-block editor-math';
      dom.setAttribute('data-type', 'math');

      const input = document.createElement('input');
      input.type = 'text';
      input.className = 'editor-math-input';
      input.value = String(currentNode.attrs.content ?? '');
      input.placeholder = 'LaTeX formula (e.g. \\sum_{i=1}^n x_i)';
      input.style.cssText = 'width:100%;font-family:var(--font-mono);font-size:0.9rem;padding:0.45rem 0.6rem;border:1px solid var(--border);border-radius:6px;background:var(--surface-subtle);color:var(--ink);';
      input.addEventListener('change', () => {
        setNodeAttrsAtPos(view, getPos, 'mathBlock', { content: input.value });
      });

      const cap = document.createElement('input');
      cap.type = 'text';
      cap.placeholder = 'Optional caption…';
      cap.value = String(currentNode.attrs.caption ?? '');
      cap.style.cssText = 'width:100%;margin-top:0.35rem;font-size:0.82rem;padding:0.25rem 0.5rem;border:1px dashed var(--border);border-radius:4px;background:transparent;color:var(--ink-muted);';
      cap.addEventListener('change', () => {
        setNodeAttrsAtPos(view, getPos, 'mathBlock', { caption: cap.value || null });
      });

      dom.append(input, cap);

      return {
        dom,
        update: (updatedNode) => {
          if (updatedNode.type.name !== 'mathBlock') return false;
          currentNode = updatedNode;
          if (document.activeElement !== input) {
            input.value = String(updatedNode.attrs.content ?? '');
          }
          if (document.activeElement !== cap) {
            cap.value = String(updatedNode.attrs.caption ?? '');
          }
          return true;
        },
        stopEvent: (e) => e.target === input || e.target === cap,
        ignoreMutation: () => true,
      };
    };
  },
});

// ---------------------------------------------------------------------------
// UniqueID (stable xs:ID-compliant block IDs across edits)
// ---------------------------------------------------------------------------

export function createUniqueIdExtension() {
  return UniqueID.configure({
    attributeName: 'id',
    types: [
      'heading',
      'paragraph',
      'bulletList',
      'orderedList',
      'codeBlock',
      'blockquote',
      'callout',
      'definition',
      'comparison',
      'mermaidFigure',
      'chart',
      'mathBlock',
      'table',
    ],
    generateID: ({ node }) => generateSafeId(node.type.name.slice(0, 4).toLowerCase()),
  });
}
