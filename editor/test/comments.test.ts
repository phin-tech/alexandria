// @vitest-environment jsdom
import { Node, type Editor, type JSONContent } from '@tiptap/core';
import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  CommentsExtension,
  captureAnchorFromSelection,
  commentPluginKey,
  resolveAnnotationRange,
} from '../src/extensions/comments';
import { TermMark } from '../src/extensions/marks';
import { DefinitionNode, createCodeBlockExtension, createUniqueIdExtension } from '../src/extensions/nodes';
import type { AnnotationRecord, GlobalGlossaryEntry } from '../src/types';
import { find, mountEditor } from './helpers';

let editor: Editor;
afterEach(() => {
  editor?.destroy();
  document.body.innerHTML = '';
});

const p = (id: string, ...content: JSONContent[]): JSONContent => ({ type: 'paragraph', attrs: { id }, content });
const t = (text: string, ...marks: string[]): JSONContent => ({
  type: 'text',
  text,
  marks: marks.map((type) => (type === 'link' ? { type, attrs: { href: 'https://example.com' } } : { type })),
});

function ann(attrs: Partial<AnnotationRecord>): AnnotationRecord {
  return { id: 'a1', node_id: 'p1', kind: 'comment', status: 'open', body: 'Note', anchor_quote: 'quick', ...attrs };
}

function open(
  content: JSONContent[],
  annotations: AnnotationRecord[] = [],
  glossary: GlobalGlossaryEntry[] = [],
  onSelectAnnotation?: (id: string) => void,
) {
  editor = mountEditor(
    [
      createUniqueIdExtension(),
      TermMark,
      DefinitionNode,
      createCodeBlockExtension(),
      CommentsExtension.configure({
        initialAnnotations: annotations,
        initialGlobalGlossary: glossary,
        onSelectAnnotation,
      }),
    ] as Node[],
    content,
  );
  return editor.view.dom;
}

const texts = (root: ParentNode, selector: string) =>
  Array.from(root.querySelectorAll(selector), (el) => el.textContent);
const term = (id: string, name: string) => ({ id, term: name, definition: 'D' }) as GlobalGlossaryEntry;

describe('annotation highlights', () => {
  it('highlights the quoted text with its kind and status', () => {
    const dom = open([p('p1', t('The quick fox'))], [ann({})]);
    const el = find(dom, '[data-annotation-id="a1"]');
    expect(el.textContent).toBe('quick');
    expect(el.className.split(' ')).toEqual(['alexandria-comment-highlight', 'is-status-open', 'is-kind-comment']);
    expect(el.dataset.annotationStatus).toBe('open');
  });

  it('leaves out replies, rejected annotations and quotes that are gone', () => {
    const dom = open(
      [p('p1', t('The quick fox'))],
      [ann({ parent_id: 'x' }), ann({ id: 'a2', status: 'rejected' }), ann({ id: 'a3', anchor_quote: 'slow' }), ann({ id: 'a4', anchor_quote: ' ' })],
    );
    expect(dom.querySelector('[data-annotation-id]')).toBeNull();
  });

  it('marks the active annotation, and follows new annotations and edits', () => {
    const dom = open([p('p1', t('The quick fox'))]);
    const set = (meta: object) => editor.view.dispatch(editor.state.tr.setMeta(commentPluginKey, meta));

    set({ annotations: [ann({})] });
    expect(dom.querySelector('.is-active')).toBeNull();
    set({ activeId: 'a1' });
    expect(texts(dom, '.is-active')).toEqual(['quick']);
    editor.commands.insertContentAt(1, 'See: ');
    expect(texts(dom, '.is-active')).toEqual(['quick']);
    set({ activeId: null });
    expect(dom.querySelector('.is-active')).toBeNull();
  });

  it('reports a click on a highlight', () => {
    const onSelect = vi.fn();
    const dom = open([p('p1', t('The quick fox'))], [ann({})], [], onSelect);
    const plugin = editor.state.plugins.find((pl) => pl.spec.key === commentPluginKey)!;
    const click = (target: Element) =>
      plugin.props.handleClick!.call(plugin, editor.view, 1, { target } as unknown as MouseEvent);

    expect(click(find(dom, '[data-annotation-id]'))).toBe(false);
    expect(onSelect).toHaveBeenCalledWith('a1');
    click(find(dom, 'p'));
    expect(onSelect).toHaveBeenCalledTimes(1);
  });
});

describe('proposed revisions', () => {
  const inserted = '.alexandria-redline-ins';

  it('strikes the old text and shows the new text after it', () => {
    const dom = open([p('p1', t('The quick fox'))], [ann({ kind: 'revision', body: ' slow ' })]);
    expect(texts(dom, '.alexandria-redline-del')).toEqual(['quick']);
    const widget = find(dom, inserted);
    expect(widget.textContent).toBe('slow');
    expect(widget.getAttribute('contenteditable')).toBe('false');
    expect(widget.dataset.annotationId).toBe('a1');
  });

  it('prefers the reviewed text and shortens long text', () => {
    const dom = open([p('p1', t('The quick fox'))], [ann({ kind: 'revision', status: 'revised', body: 'x', resolution_body: 'y'.repeat(300) })]);
    expect(find(dom, inserted).textContent).toBe(`${'y'.repeat(219)}…`);
  });

  it.each([
    ['a request to the agent', { body: '@agent fix this' }],
    ['an empty proposal', { body: ' ' }],
    ['an accepted revision', { status: 'accepted' }],
    ['a comment', { kind: 'comment' }],
  ])('shows no suggestion for %s', (_name, attrs) => {
    const dom = open([p('p1', t('The quick fox'))], [ann({ kind: 'revision', body: 'slow', ...attrs })]);
    expect(find(dom, '[data-annotation-id="a1"]').className).not.toContain('redline');
    expect(dom.querySelector(inserted)).toBeNull();
  });
});

describe('glossary terms', () => {
  const auto = '.editor-term-auto';

  it('shows a settled definition as a term, not as a comment', () => {
    const definition = ann({ kind: 'definition', status: 'accepted', term: 'quick' });
    const dom = open([p('p1', t('The quick fox is quick'))], [definition]);
    expect(find(dom, '[data-glossary-id="a1"]').textContent).toBe('quick');
    expect(dom.querySelector('.alexandria-comment-highlight')).toBeNull();
    // Other occurrences are linked; the anchored one is not linked twice.
    expect(texts(dom, auto)).toEqual(['quick']);
  });

  it('links whole words only, in any case, longest term first', () => {
    const dom = open([p('p1', t('Mesh, a service mesh, meshes and re_mesh C++'))], [], [term('1', 'mesh'), term('2', 'service mesh'), term('3', 'C++'), term('4', 'x')]);
    expect(texts(dom, auto)).toEqual(['Mesh', 'service mesh', 'C++']);
    expect(Array.from(dom.querySelectorAll<HTMLElement>(auto), (el) => el.dataset.termRef)).toEqual(['global-1', 'global-2', 'global-3']);
  });

  it('skips headings, code, links and text that is already annotated', () => {
    const dom = open(
      [
        { type: 'heading', attrs: { level: 2, id: 'h1' }, content: [t('mesh')] },
        { type: 'codeBlock', attrs: { id: 'c1' }, content: [t('mesh')] },
        p('p1', t('mesh', 'code'), t(' '), t('mesh', 'link'), t(' the mesh here')),
        { type: 'bulletList', content: [{ type: 'listItem', content: [p('p2', t('mesh'))] }] },
      ],
      [ann({ anchor_quote: 'the mesh' })],
      [term('1', 'mesh')],
    );
    expect(texts(dom, auto)).toEqual(['mesh']);
    expect(find(dom, `li ${auto}`)).toBeTruthy();
  });

  it('prefers definitions in the document, then settled annotations, over global terms', () => {
    const ref = (annotations: AnnotationRecord[]) => {
      const dom = open(
        [{ type: 'definition', attrs: { id: 'def-1', term: 'Mesh' }, content: [t('A mesh.')] }, p('p1', t('Our mesh'))],
        annotations,
        [term('1', 'mesh')],
      );
      const found = dom.querySelectorAll<HTMLElement>(auto);
      expect(found).toHaveLength(1);
      return found[0]!.dataset.termRef;
    };
    expect(ref([])).toBe('def-1');
    expect(ref([ann({ kind: 'definition', status: 'open', term: 'mesh', anchor_quote: null })])).toBe('def-1');
    expect(ref([ann({ kind: 'definition', status: 'accepted', term: 'mesh', anchor_quote: null })])).toBe('a1');
  });
});

describe('anchors', () => {
  const at = (range: { from: number; to: number } | null) => range && editor.state.doc.textBetween(range.from, range.to);

  it('finds the quote in its block, or anywhere once the block is gone', () => {
    open([p('p1', t('one fox')), p('p2', t('two fox'))]);
    const inP2 = resolveAnnotationRange(editor.state, ann({ node_id: 'p2', anchor_quote: 'fox' }))!;
    expect(at(inP2)).toBe('fox');
    expect(inP2.from).toBeGreaterThan(9);
    expect(resolveAnnotationRange(editor.state, ann({ node_id: 'gone', anchor_quote: 'fox' }))!.from).toBeLessThan(9);
    expect(resolveAnnotationRange(editor.state, ann({ anchor_quote: null }))).toBeNull();
  });

  it('uses the text around a repeated quote to pick the right one', () => {
    open([p('p1', t('red fox runs, blue fox sleeps'))]);
    const before = (r: { from: number } | null) => editor.state.doc.textBetween(1, r!.from);
    expect(before(resolveAnnotationRange(editor.state, ann({ anchor_quote: 'fox', prefix: 'blue ' })))).toBe('red fox runs, blue ');
    expect(before(resolveAnnotationRange(editor.state, ann({ anchor_quote: 'fox', suffix: ' sleeps' })))).toBe('red fox runs, blue ');
    expect(before(resolveAnnotationRange(editor.state, ann({ anchor_quote: 'fox' })))).toBe('red ');
  });

  it('matches a quote that spans formatting', () => {
    open([p('p1', t('The '), t('quick', 'bold'), t(' fox'))]);
    expect(at(resolveAnnotationRange(editor.state, ann({ anchor_quote: 'quick fox' })))).toBe('quick fox');
  });

  it('captures a selection that resolves back to the same text', () => {
    open([p('p1', t('red fox runs, blue fox sleeps'))]);
    editor.commands.setTextSelection({ from: 20, to: 23 });
    const anchor = captureAnchorFromSelection(editor);
    expect(anchor).toEqual({ node_id: 'p1', anchor_quote: 'fox', prefix: 'red fox runs, blue ', suffix: ' sleeps', rel_start: null, rel_end: null });
    expect(resolveAnnotationRange(editor.state, ann(anchor))).toEqual({ from: 20, to: 23 });
  });
});
