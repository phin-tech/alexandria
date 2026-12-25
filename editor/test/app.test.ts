// @vitest-environment jsdom
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';

/* eslint-disable @typescript-eslint/no-explicit-any */
type Hook = Record<string, any>;
let hooks: Record<string, Hook>;
let options: any;

beforeAll(async () => {
  document.head.innerHTML = '<meta name="csrf-token" content="csrf">';
  Object.assign(window, {
    // Missing from jsdom; the ids used here need no escaping.
    CSS: { escape: (value: string) => value },
    Phoenix: { Socket: class {} },
    LiveView: {
      LiveSocket: class {
        constructor(_url: string, _socket: unknown, opts: any) {
          options = opts;
          hooks = opts.hooks;
        }
        connect() {}
      },
    },
  });
  // A classic script served as is, so it is run here for its side effects.
  await import('../../server/priv/static/app.js' as string);
});

beforeEach(() => void vi.useFakeTimers());
afterEach(() => {
  mounted.splice(0).forEach((h) => h.destroyed?.());
  document.body.innerHTML = '';
  vi.useRealTimers();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

const mounted: Hook[] = [];
function mount(name: string, html: string, reply?: (event: string, payload: any) => any): Hook {
  document.body.innerHTML = html;
  const handlers: Record<string, (payload: any) => void> = {};
  const hook: Hook = Object.assign(Object.create(hooks[name]!), {
    el: document.body.firstElementChild,
    handlers,
    handleEvent: (event: string, fn: any) => (handlers[event] = fn),
    pushEvent: vi.fn((event: string, payload: any, cb?: any) => cb?.(reply?.(event, payload))),
  });
  hook.mounted();
  mounted.push(hook);
  return hook;
}
const $ = <T extends HTMLElement = HTMLInputElement>(selector: string) => document.querySelector<T>(selector)!;
const event = (el: EventTarget, type: string, init: object = {}) =>
  el.dispatchEvent(Object.assign(new Event(type, { bubbles: true, cancelable: true }), init));

it('connects with the CSRF token', () => {
  expect(options.params).toEqual({ _csrf_token: 'csrf' });
});

describe('HtmlReportBridge', () => {
  const report = (canComment = true) => `
    <div data-sandbox-origin="https://sandbox.test" data-can-comment="${canComment}" data-anchors='[{"id":"a"}]'>
      <iframe data-report-frame></iframe>
      <button data-float-quote hidden></button>
      <div data-quote-preview hidden><span data-quote-text></span><button data-quote-clear></button></div>
      <form data-report-composer>
        <input data-quote-input><input data-prefix-input><input data-suffix-input>
        <textarea data-comment-textarea></textarea>
      </form>
      <button data-scroll-quote="Q" data-scroll-id="a" data-scroll-prefix="P"></button>
      <span data-miss-id="a" hidden></span>
    </div>`;
  let frame: Window;
  let sent: ReturnType<typeof vi.fn>;

  function start(canComment = true) {
    const hook = mount('HtmlReportBridge', report(canComment));
    frame = $<HTMLIFrameElement>('iframe').contentWindow!;
    sent = vi.fn();
    frame.postMessage = sent as any;
    return hook;
  }
  const message = (data: unknown, origin = 'null', source: unknown = frame) =>
    window.dispatchEvent(Object.assign(new Event('message'), { data, origin, source }));
  const select = (extra = {}) => message({ type: 'alexandria:selection', quote: ' Some text ', prefix: 'p', suffix: 's', ...extra });

  it('sends the highlights when the report is ready and when they change', () => {
    const hook = start();
    message({ type: 'alexandria:bridge_ready' });
    expect(sent).toHaveBeenLastCalledWith({ type: 'alexandria:highlight_all', quotes: [{ id: 'a' }] }, '*');
    hook.el.dataset.anchors = 'broken';
    hook.updated();
    expect(sent).toHaveBeenLastCalledWith({ type: 'alexandria:highlight_all', quotes: [] }, '*');
    message({ type: 'alexandria:bridge_ready' });
    expect(sent).toHaveBeenLastCalledWith({ type: 'alexandria:highlight_all', quotes: [] }, '*');
  });

  it('puts a selection in the composer, and clears it again', () => {
    start();
    select();
    expect([$('[data-quote-input]').value, $('[data-prefix-input]').value, $('[data-suffix-input]').value]).toEqual(['Some text', 'p', 's']);
    expect($('[data-quote-text]').textContent).toBe('“Some text”');
    expect([$('[data-quote-preview]').hidden, $('[data-float-quote]').hidden]).toEqual([false, false]);

    $('[data-quote-clear]').click();
    expect($('[data-quote-input]').value).toBe('');
    expect([$('[data-quote-preview]').hidden, $('[data-float-quote]').hidden]).toEqual([true, true]);
  });

  it('limits the length of what a report can put there', () => {
    start();
    select({ quote: 'q'.repeat(900), prefix: 'p'.repeat(900), suffix: 5 });
    expect($('[data-quote-input]').value).toHaveLength(400);
    expect($('[data-prefix-input]').value).toHaveLength(64);
    expect($('[data-suffix-input]').value).toBe('');
    expect($('[data-quote-text]').textContent).toHaveLength(143);
  });

  it('ignores messages from other windows, other origins and malformed ones', () => {
    start();
    const selection = { type: 'alexandria:selection', quote: 'Some text' };
    message(selection, 'null', window);
    message(selection, 'https://evil.test');
    message('text');
    message(null);
    expect($('[data-quote-input]').value).toBe('');
    message(selection, 'https://sandbox.test');
    expect($('[data-quote-input]').value).toBe('Some text');
  });

  it('ignores selections from people who cannot comment', () => {
    start(false);
    select();
    expect($('[data-quote-input]').value).toBe('');
  });

  it('keeps the quote while a comment is being written', () => {
    start();
    select();
    $('[data-comment-textarea]').value = 'Draft';
    select({ quote: '' });
    expect($('[data-quote-input]').value).toBe('Some text');
    $('[data-comment-textarea]').value = '';
    select({ quote: '' });
    expect($('[data-quote-input]').value).toBe('');
  });

  it('opens the composer from the floating button', () => {
    const hook = start();
    select();
    $('[data-float-quote]').click();
    expect(hook.pushEvent).toHaveBeenCalledWith('report_toggle_comments', {});
    vi.advanceTimersByTime(60);
    expect(document.activeElement).toBe($('[data-comment-textarea]'));
  });

  it('scrolls the report to a quote and says when it is not found', () => {
    start();
    $('[data-scroll-quote]').click();
    expect(sent).toHaveBeenLastCalledWith({ type: 'alexandria:scroll_to', id: 'a', quote: 'Q', prefix: 'P', suffix: '' }, '*');
    message({ type: 'alexandria:scroll_result', id: 'a', found: false });
    expect($('[data-miss-id]').hidden).toBe(false);
    message({ type: 'alexandria:scroll_result', id: 'a', found: true });
    expect($('[data-miss-id]').hidden).toBe(true);
  });

  it('clears the quote after sending, and stops listening when removed', () => {
    const hook = start();
    select();
    event($('form'), 'submit');
    vi.advanceTimersByTime(50);
    expect($('[data-quote-input]').value).toBe('');
    hook.destroyed();
    select();
    expect($('[data-quote-input]').value).toBe('');
  });
});

describe('SelectionAnnotate', () => {
  const page = (can = true) => `<div data-can-comment="${can}"><div class="r-node-content"><p data-node-id="p1">Some  text</p></div></div><p id="outside">Other</p>`;
  const rect = { top: 100, left: 10, width: 20, height: 10 };
  const button = () => $<HTMLButtonElement>('.r-selection-btn');

  function select(node: Node, box = rect) {
    const range = document.createRange();
    range.selectNodeContents(node);
    range.getBoundingClientRect = () => box as DOMRect;
    const sel = { isCollapsed: false, rangeCount: 1, toString: () => node.textContent, getRangeAt: () => range, removeAllRanges: vi.fn() };
    vi.spyOn(window, 'getSelection').mockReturnValue(sel as any);
    event($('[data-can-comment]'), 'mouseup');
    vi.advanceTimersByTime(10);
  }

  it('offers a comment on selected document text', () => {
    const hook = mount('SelectionAnnotate', page());
    select($('p[data-node-id]'));
    expect([button().hidden, button().style.top, button().style.left]).toEqual([false, '60px', '20px']);
    button().click();
    expect(hook.pushEvent).toHaveBeenCalledWith('open_selection_composer', { node_id: 'p1', quote: 'Some text' });
    expect(button().hidden).toBe(true);
  });

  it('stays hidden for text elsewhere or not on screen, and hides on Escape or a click away', () => {
    mount('SelectionAnnotate', page());
    select($('#outside'));
    expect(button().hidden).toBe(true);
    select($('p[data-node-id]'), { ...rect, width: 0, height: 0 });
    expect(button().hidden).toBe(true);
    select($('p[data-node-id]'));
    event(document, 'keydown', { key: 'Escape' });
    expect(button().hidden).toBe(true);
    select($('p[data-node-id]'));
    event(document, 'mousedown');
    expect(button().hidden).toBe(true);
  });

  it('adds nothing for readers, and cleans up', () => {
    mount('SelectionAnnotate', page(false));
    expect(button()).toBeNull();
    mount('SelectionAnnotate', page()).destroyed();
    expect(button()).toBeNull();
  });
});

describe('DiagramPin', () => {
  it('reports where the diagram was clicked, kept inside its edges', () => {
    const hook = mount('DiagramPin', '<div data-can-comment="true" data-node-id="fig"><button></button></div>');
    hook.el.getBoundingClientRect = () => ({ left: 0, top: 0, width: 200, height: 100 });
    event($('button'), 'click', { clientX: 5, clientY: 5 });
    expect(hook.pushEvent).not.toHaveBeenCalled();
    event(hook.el, 'click', { clientX: 100, clientY: 0 });
    expect(hook.pushEvent).toHaveBeenCalledWith('open_selection_composer', { node_id: 'fig', quote: 'Diagram pin (50%, 6%)' });
  });
});

describe('TipTapEditor', () => {
  const page = (config: object | string) => {
    const el = document.createElement('div');
    el.id = 'cfg';
    el.dataset.config = typeof config === 'string' ? config : JSON.stringify(config);
    return `<div data-config-id="cfg"></div>${el.outerHTML}`;
  };
  const handle = { destroy: vi.fn(), setPublished: vi.fn(), setAnnotations: vi.fn(), setGlobalGlossary: vi.fn() };
  let props: any;

  function start(config: object = {}, reply?: (event: string, payload: any) => any) {
    vi.stubGlobal('AlexandriaEditor', { mount: vi.fn((_el, p) => ((props = p), handle)) });
    return mount('TipTapEditor', page({ pubId: 'my doc', draft: { revision: 3 }, ...config }), reply);
  }
  const respond = (status: number, body: unknown) => {
    const fetch = vi.fn().mockResolvedValue({ ok: status < 400, status, json: async () => body });
    vi.stubGlobal('fetch', fetch);
    return fetch;
  };

  it('mounts the editor with the page config and forwards server events', () => {
    const hook = start();
    expect(props).toMatchObject({ pubId: 'my doc', csrfToken: 'csrf' });
    hook.handlers.annotations_updated({ annotations: [1] });
    hook.handlers.annotations_updated({ annotations: null });
    hook.handlers.global_glossary_updated({ globalGlossary: [2] });
    hook.handlers.version_published({ version: 2 });
    expect(handle.setAnnotations.mock.calls).toEqual([[[1]]]);
    expect(handle.setGlobalGlossary.mock.calls).toEqual([[[2]]]);
    expect(handle.setPublished).toHaveBeenCalledWith({ version: 2 });
    hook.destroyed();
    expect(handle.destroy).toHaveBeenCalled();
  });

  it('turns replies into results and refusals into errors', async () => {
    const hook = start({}, (name) => (name === 'editor_delete_annotation' ? { ok: false, error: 'No' } : { ok: true, annotation: { id: 'a' } }));
    await expect(props.onCreateAnnotation({ body: 'x' })).resolves.toEqual({ id: 'a' });
    await expect(props.onReviewAnnotation('a', 'accepted', { reviewer_note: 'n' })).resolves.toEqual({ id: 'a' });
    expect(hook.pushEvent).toHaveBeenLastCalledWith('editor_review_annotation', { id: 'a', status: 'accepted', reviewer_note: 'n' }, expect.anything());
    await props.onReplyAnnotation('a', 'p1', 'b');
    expect(hook.pushEvent).toHaveBeenLastCalledWith('editor_reply_annotation', { parent_id: 'a', node_id: 'p1', body: 'b' }, expect.anything());
    await props.onResetDraft(3);
    expect(hook.pushEvent).toHaveBeenLastCalledWith('editor_reset_draft', { revision: 3 }, expect.anything());
    await expect(props.onDeleteAnnotation('a')).rejects.toThrow('No');
  });

  it('reports how promoting a term went', async () => {
    start({}, () => ({ ok: true, term: { status: 'proposed' } }));
    await expect(props.onPromoteGlobal('a')).resolves.toEqual({ ok: true, proposed: true });
    start({}, () => undefined);
    await expect(props.onPromoteGlobal('a')).resolves.toEqual({ ok: false, error: 'Request failed' });
  });

  it('publishes the draft', async () => {
    start();
    const fetch = respond(200, { version: { version: 4 } });
    await expect(props.onPublish('<x/>', true)).resolves.toEqual({ version: 4, url: '/documents/my%20doc/v/4' });
    const [url, init] = fetch.mock.calls[0]!;
    expect(url).toBe('/api/v1/documents/my%20doc/draft/publish_xml');
    expect(init.headers['x-csrf-token']).toBe('csrf');
    expect(JSON.parse(init.body)).toEqual({ xml: '<x/>', provenance: { harness: 'tiptap-yjs-editor' }, overwrite: true });
  });

  it.each([
    [{ errors: [{ message: 'a' }, { message: 'b' }] }, 'a; b'],
    [{ message: 'conflict' }, 'conflict'],
    [{}, 'HTTP 422'],
  ])('explains a refused publish: %j', async (body, message) => {
    start();
    respond(422, body);
    await expect(props.onPublish('<x/>')).rejects.toThrow(message);
  });

  it('uploads images, except before the document exists', async () => {
    start();
    const fetch = respond(201, { name: 'a.png', url: '/u', extra: 1 });
    await expect(props.onUploadImage(new File(['x'], 'a.png'))).resolves.toEqual({ name: 'a.png', url: '/u' });
    expect(fetch.mock.calls[0]![0]).toBe('/api/v1/documents/my%20doc/uploads');
    respond(413, {});
    await expect(props.onUploadImage(new File(['x'], 'a.png'))).rejects.toThrow('Upload failed (413)');
    start({ createMode: true });
    expect(props.onUploadImage).toBeUndefined();
  });

  it('publishes a new document through the page, and shows why it could not', async () => {
    const hook = start({ createMode: true }, () => ({ ok: false, error: 'Bad title' }));
    await expect(props.onPublish('<x/>')).rejects.toThrow('Bad title');
    expect(hook.pushEvent).toHaveBeenCalledWith('editor_publish_new', { xml: '<x/>' }, expect.anything());
  });

  it('logs a missing or broken setup instead of throwing', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => {});
    mount('TipTapEditor', '<div data-config-id="none"></div>');
    mount('TipTapEditor', page('{}'));
    vi.stubGlobal('AlexandriaEditor', { mount: () => { throw new Error('boom'); } });
    mount('TipTapEditor', page('{'));
    const hook = mount('TipTapEditor', page('{}'));
    expect(error).toHaveBeenCalledTimes(4);
    expect(hook.el.textContent).toBe('Editor failed to load: boom');
  });
});

describe('DocEditable', () => {
  const start = (field = 'title') => {
    const hook = mount('DocEditable', `<div tabindex="0" data-node-id="n" data-field="${field}"></div>`);
    hook.el.innerText = 'Old';
    hook.updated();
    return hook;
  };
  const type = (hook: Hook, text: string) => {
    hook.el.innerText = text;
    event(hook.el, 'input');
  };

  it('saves once typing pauses, or at once on leaving the field', () => {
    const hook = start();
    type(hook, 'N');
    type(hook, 'New');
    expect(hook.pushEvent).not.toHaveBeenCalled();
    vi.advanceTimersByTime(450);
    expect(hook.pushEvent.mock.calls).toEqual([['inline_edit', { node_id: 'n', field: 'title', value: 'New' }]]);
    type(hook, 'Newer');
    event(hook.el, 'blur');
    vi.advanceTimersByTime(1000);
    expect(hook.pushEvent).toHaveBeenCalledTimes(2);
  });

  it('is not updated from the server while focused', () => {
    const hook = start();
    expect(hook.beforeUpdate()).toBeUndefined();
    event(hook.el, 'focus');
    expect(hook.pushEvent).toHaveBeenCalledWith('node_focus', { node_id: 'n' });
    expect(hook.beforeUpdate()).toBe(false);
  });

  it('Enter leaves single-line fields only', () => {
    const enter = (hook: Hook) => {
      hook.el.focus();
      const e = Object.assign(new Event('keydown', { cancelable: true }), { key: 'Enter' });
      hook.el.dispatchEvent(e);
      return e.defaultPrevented;
    };
    expect(enter(start('title'))).toBe(true);
    expect(enter(start('body'))).toBe(false);
  });
});
