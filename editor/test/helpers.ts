import { Editor, type AnyExtension, type JSONContent } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';

/**
 * Mounts a real TipTap editor in jsdom. Content is set after mounting, as in the
 * app, because node views built during mounting do not know `editable` yet.
 */
export function mountEditor(extensions: AnyExtension[], content: JSONContent[], editable = true): Editor {
  const element = document.createElement('div');
  document.body.appendChild(element);
  const editor = new Editor({
    element,
    editable,
    extensions: [StarterKit.configure({ codeBlock: false, blockquote: false }), ...extensions],
  });
  editor.commands.setContent({ type: 'doc', content });
  return editor;
}

export function find<T extends Element = HTMLElement>(root: ParentNode, selector: string): T {
  const el = root.querySelector<T>(selector);
  if (!el) throw new Error(`No element matches ${selector}`);
  return el;
}

/** Sets a form control's value and fires the event a user's edit would. */
export function change(el: HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement, value: string, type = 'input') {
  el.value = value;
  el.dispatchEvent(new Event(type, { bubbles: true }));
}
