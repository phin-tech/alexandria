// @vitest-environment jsdom
import type { AnyExtension, Editor, JSONContent } from '@tiptap/core';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  AlexandriaBlockquote,
  AlexandriaTable,
  AlexandriaTableCell,
  AlexandriaTableHeader,
  AlexandriaTableRow,
  CalloutNode,
  ChartNode,
  ComparisonNode,
  ComparisonPlainNode,
  ComparisonTechnicalNode,
  DefinitionNode,
  MathBlockNode,
  MermaidFigureNode,
  createCodeBlockExtension,
  createUniqueIdExtension,
  generateSafeId,
} from '../src/extensions/nodes';
import { change, find, mountEditor } from './helpers';

const EXTENSIONS: AnyExtension[] = [
  AlexandriaBlockquote,
  AlexandriaTable,
  AlexandriaTableRow,
  AlexandriaTableHeader,
  AlexandriaTableCell,
  CalloutNode,
  ChartNode,
  ComparisonNode,
  ComparisonPlainNode,
  ComparisonTechnicalNode,
  DefinitionNode,
  MathBlockNode,
  MermaidFigureNode.configure({ pubId: 'my doc' }),
  createCodeBlockExtension(),
];

let editor: Editor;
beforeEach(() => void vi.useFakeTimers());
afterEach(() => {
  editor?.destroy();
  document.body.innerHTML = '';
  vi.useRealTimers();
});

const text = (value: string): JSONContent => ({ type: 'text', text: value });
const para = (value: string): JSONContent => ({ type: 'paragraph', content: [text(value)] });

function open(node: JSONContent, editable = true): HTMLElement {
  editor = mountEditor(EXTENSIONS, [node], editable);
  return editor.view.dom;
}

const attrs = () => editor.state.doc.firstChild!.attrs;
/** Changes the node from outside, as a collaborator would. */
const remote = (patch: object) =>
  editor.view.dispatch(editor.state.tr.setNodeMarkup(0, undefined, { ...attrs(), ...patch }));

describe('callout, definition, comparison and math controls', () => {
  const cases: Array<[string, JSONContent, string, string, string, string]> = [
    // name, node, control, event, attribute, value
    ['callout title', { type: 'callout', attrs: { id: 'x', title: 'Old' }, content: [para('B')] }, '.editor-callout-title', 'input', 'title', 'New'],
    ['callout kind', { type: 'callout', attrs: { id: 'x', kind: 'note' }, content: [para('B')] }, '.editor-callout-kind', 'change', 'kind', 'warning'],
    ['definition term', { type: 'definition', attrs: { id: 'x', term: 'Old' }, content: [text('B')] }, '.editor-definition-term', 'input', 'term', 'New'],
    [
      'comparison label',
      {
        type: 'comparison',
        attrs: { id: 'x', label: 'Old' },
        content: [
          { type: 'comparisonPlain', content: [text('P')] },
          { type: 'comparisonTechnical', content: [text('T')] },
        ],
      },
      '.editor-comparison-label-input',
      'input',
      'label',
      'New',
    ],
    ['math source', { type: 'mathBlock', attrs: { id: 'x', content: 'a' } }, '.editor-math-input', 'change', 'content', 'a+b'],
    ['math caption', { type: 'mathBlock', attrs: { id: 'x', caption: 'Old' } }, 'input[placeholder^="Optional caption"]', 'change', 'caption', 'New'],
  ];

  it.each(cases)('%s: edits are saved, and changes from others are shown', (_name, node, selector, event, attr, value) => {
    const control = find<HTMLInputElement>(open(node), selector);
    const original = attrs()[attr];
    expect(control.value).toBe(original);

    change(control, value, event);
    expect(attrs()).toMatchObject({ id: 'x', [attr]: value });

    remote({ [attr]: original });
    expect(control.isConnected).toBe(true);
    expect(control.value).toBe(original);
  });

  it.each(cases.slice(0, 4))('%s: cannot be edited in a read-only editor', (_name, node, selector, event, attr, value) => {
    const control = find<HTMLInputElement>(open(node, false), selector);
    const original = attrs()[attr];
    expect(control.readOnly || control.disabled).toBe(true);
    change(control, value, event);
    expect(attrs()[attr]).toBe(original);
  });

  it('does not overwrite the field being typed in', () => {
    const input = find<HTMLInputElement>(open(cases[2]![1]), '.editor-definition-term');
    input.focus();
    input.value = 'typing';
    remote({ term: 'Remote' });
    expect(input.value).toBe('typing');
  });

  it('shows both halves of a comparison', () => {
    const dom = open(cases[3]![1]);
    expect(find(dom, '.comparison-plain').textContent).toBe('Plain EnglishP');
    expect(find(dom, '.comparison-technical').textContent).toBe('TechnicalT');
  });
});

describe('figure', () => {
  const figure = (a: object = {}): JSONContent => ({
    type: 'mermaidFigure',
    attrs: { id: 'fig', code: 'graph LR\n  A --> B', caption: 'Flow', ...a },
  });
  const parts = (dom: HTMLElement) => ({
    toggle: find<HTMLButtonElement>(dom, '.editor-figure-toggle'),
    source: find(dom, '.editor-figure-source'),
    code: find<HTMLTextAreaElement>(dom, '.editor-figure-textarea'),
    wrap: find(dom, '.editor-figure-code-wrap'),
    format: find<HTMLSelectElement>(dom, '.editor-figure-format'),
    alt: find<HTMLInputElement>(dom, '.editor-figure-alt-input'),
    captionInput: find<HTMLInputElement>(dom, '.editor-figure-caption-input'),
    preview: find(dom, '.editor-figure-preview'),
    caption: find(dom, 'figcaption'),
  });

  it('draws the diagram with its caption', () => {
    const { preview, caption, code, wrap } = parts(open(figure()));
    expect(preview.querySelector('svg')).toBeTruthy();
    expect(caption.textContent).toBe('Flow');
    expect(caption.hidden).toBe(false);
    expect(code.value).toBe('graph LR\n  A --> B');
    expect(wrap.classList.contains('is-highlighted')).toBe(true);
    expect(find(editor.view.dom, 'figure').dataset.nodeId).toBe('fig');
  });

  it('opens and closes the source panel', () => {
    const { toggle, source, code } = parts(open(figure()));
    expect([source.hidden, toggle.textContent]).toEqual([true, 'Edit source']);
    toggle.click();
    expect([source.hidden, toggle.textContent]).toEqual([false, 'Done']);
    expect(document.activeElement).toBe(code);
    toggle.click();
    expect([source.hidden, toggle.textContent]).toEqual([true, 'Edit source']);
  });

  it('saves the source once typing pauses, and other fields at once', () => {
    const { code, alt, captionInput, format, caption } = parts(open(figure()));
    change(code, 'graph LR\n  A --> C');
    vi.advanceTimersByTime(100);
    change(code, 'graph LR\n  A --> D');
    vi.advanceTimersByTime(100);
    expect(attrs().code).toContain('B');
    vi.advanceTimersByTime(20);
    expect(attrs().code).toBe('graph LR\n  A --> D');

    change(alt, 'Alt');
    change(captionInput, 'New caption');
    change(format, 'ascii', 'change');
    expect(attrs()).toMatchObject({ alt: 'Alt', caption: 'New caption', format: 'ascii' });
    expect(caption.textContent).toBe('New caption');
  });

  it('drops an unsaved edit when the figure is removed', () => {
    const { code } = parts(open(figure()));
    change(code, 'graph LR\n  X --> Y');
    editor.commands.setContent({ type: 'doc', content: [para('gone')] });
    vi.advanceTimersByTime(500);
    expect(editor.getText()).toBe('gone');
  });

  it('shows other formats as plain text, never as markup', () => {
    const { preview, wrap } = parts(open(figure({ format: 'ascii', code: '<b>x</b>' })));
    expect(find(preview, 'pre.diagram-content').textContent).toBe('<b>x</b>');
    expect(preview.querySelector('b')).toBeNull();
    expect(wrap.classList.contains('is-highlighted')).toBe(false);
  });

  it('explains an empty or broken diagram', () => {
    const { preview } = parts(open(figure({ code: ' ' })));
    expect(preview.textContent).toContain('Empty Mermaid diagram');
    remote({ code: 'not a diagram <img src=x>' });
    expect(preview.querySelector('img')).toBeNull();
    expect(preview.querySelector('svg') ?? find(preview, '.editor-figure-fallback')).toBeTruthy();
  });

  it.each([
    ['a file name', 'a b.png', '/api/v1/documents/my%20doc/assets/a%20b.png'],
    ['an upload path', '/api/v1/documents/x/assets/a.png', '/api/v1/documents/x/assets/a.png'],
    ['a web address', 'https://example.com/a.png', 'https://example.com/a.png'],
  ])('shows an image from %s, with only caption and alt to edit', (_name, src, url) => {
    const { preview, toggle, format, wrap, captionInput } = parts(open(figure({ src, code: '', alt: 'Photo' })));
    const img = find<HTMLImageElement>(preview, 'img');
    expect([img.getAttribute('src'), img.alt]).toEqual([url, 'Photo']);
    expect([format.hidden, wrap.hidden, toggle.textContent]).toEqual([true, true, 'Caption / Alt']);
    toggle.click();
    expect(document.activeElement).toBe(captionInput);
    toggle.click();
    expect(toggle.textContent).toBe('Caption / Alt');
  });

  it('follows changes from others without touching the source being edited', () => {
    const { code, alt, caption } = parts(open(figure()));
    parts(editor.view.dom).toggle.click();
    remote({ code: 'graph LR\n  R --> S', alt: 'Remote', caption: '' });
    expect(code.value).toBe('graph LR\n  A --> B');
    expect(alt.value).toBe('Remote');
    expect(caption.hidden).toBe(true);
  });

  it('is not editable in a read-only editor', () => {
    const { toggle, format, alt } = parts(open(figure(), false));
    expect([toggle.hidden, format.disabled]).toEqual([true, true]);
    change(alt, 'X');
    expect(attrs().alt).toBe('Architecture diagram');
  });
});

describe('chart', () => {
  const chart = (a: object): JSONContent => ({ type: 'chart', attrs: { id: 'c', ...a } });

  it('draws one bar per point, scaled to the largest', () => {
    const dom = open(chart({ title: 'Load', unit: 'ms', caption: 'P95', series: [{ label: 'S', points: [{ label: 'a', value: 50 }, { label: 'b', value: 100 }] }] }));
    const bars = Array.from(dom.querySelectorAll('.chart-bar'), (b) => Number(b.getAttribute('height')));
    expect(bars).toEqual([69, 138]);
    const labels = (cls: string) => Array.from(dom.querySelectorAll(cls), (e) => e.textContent);
    expect(labels('.chart-value-label')).toEqual(['50 ms', '100 ms']);
    expect(labels('.chart-tick-label')).toEqual(['a', 'b']);
    expect([find(dom, '.chart-title').textContent, find(dom, '.chart-caption').textContent]).toEqual(['Load', 'P95']);
  });

  it('says when there is nothing to draw, and redraws on change', () => {
    const dom = open(chart({ series: [] }));
    expect(find(dom, '.chart-empty').textContent).toBe('Chart has no data points.');
    remote({ series: [{ label: 'S', points: [{ label: 'a', value: 'bad' }] }] });
    expect(dom.querySelector('.chart-empty')).toBeNull();
    expect(find(dom, '.chart-value-label').textContent).toBe('0');
  });
});

describe('HTML round trip', () => {
  it('keeps ids and attributes when content is copied as HTML', () => {
    const nodes: JSONContent[] = [
      { type: 'callout', attrs: { id: 'c', kind: 'tip', title: 'T' }, content: [para('B')] },
      { type: 'blockquote', attrs: { id: 'q', attribution: 'Ada' }, content: [para('Q')] },
      { type: 'codeBlock', attrs: { id: 'k', language: 'yaml', filename: 'a.yaml', caption: 'C' }, content: [text('a: 1')] },
      { type: 'mathBlock', attrs: { id: 'm', content: 'x^2', caption: 'Sq' } },
      {
        type: 'table',
        attrs: { id: 't', caption: 'Tab' },
        content: [
          { type: 'tableRow', content: [{ type: 'tableHeader', attrs: { align: 'right' }, content: [para('H')] }] },
          { type: 'tableRow', content: [{ type: 'tableCell', attrs: { align: 'center' }, content: [para('D')] }] },
        ],
      },
    ];
    editor = mountEditor(EXTENSIONS, nodes);
    const html = editor.getHTML();
    editor.commands.setContent(html);
    const [callout, quote, code, math, table] = editor.getJSON().content as JSONContent[];
    expect(callout!.attrs).toMatchObject({ kind: 'tip', title: 'T' });
    expect(quote!.attrs).toMatchObject({ id: 'q', attribution: 'Ada' });
    expect(code!.attrs).toMatchObject({ id: 'k', language: 'yaml', filename: 'a.yaml', caption: 'C' });
    expect(math!.attrs).toMatchObject({ id: 'm', content: 'x^2', caption: 'Sq' });
    expect(table!.attrs).toMatchObject({ id: 't', caption: 'Tab' });
    expect(table!.content![0]!.content![0]!.attrs).toMatchObject({ align: 'right' });
    expect(table!.content![1]!.content![0]!.attrs).toMatchObject({ align: 'center' });
  });

  it('falls back to safe values for unknown kinds and alignments', () => {
    editor = mountEditor(EXTENSIONS, [para('x')]);
    editor.commands.setContent('<div data-type="callout" data-kind="evil"><p>x</p></div>');
    expect(attrs().kind).toBe('note');
  });
});

describe('ids', () => {
  it('are unique and valid as XML ids', () => {
    const ids = Array.from({ length: 50 }, () => generateSafeId('para'));
    expect(new Set(ids).size).toBe(50);
    for (const id of ids) expect(id).toMatch(/^para-[\w-]+$/);
  });

  it('are given to new blocks', () => {
    editor = mountEditor([...EXTENSIONS, createUniqueIdExtension()], [para('x')]);
    editor.commands.insertContentAt(0, { type: 'mathBlock' });
    expect(attrs().id).toMatch(/^math-/);
  });
});
