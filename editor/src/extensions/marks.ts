import { Mark, mergeAttributes } from '@tiptap/core';

export interface CiteOptions {
  HTMLAttributes: Record<string, unknown>;
}

declare module '@tiptap/core' {
  interface Commands<ReturnType> {
    cite: {
      setCite: (attrs: { ref: string }) => ReturnType;
      unsetCite: () => ReturnType;
    };
    term: {
      setTerm: (attrs?: { ref?: string | null }) => ReturnType;
      toggleTerm: (attrs?: { ref?: string | null }) => ReturnType;
      unsetTerm: () => ReturnType;
    };
  }
}

/**
 * Inline citation mark corresponding to `<cite ref="...">` in XML v1.0.
 * Styled as a clean superscript reference chip `[1]`.
 */
export const CiteMark = Mark.create<CiteOptions>({
  name: 'cite',
  inclusive: false,

  addOptions() {
    return {
      HTMLAttributes: { class: 'editor-cite' },
    };
  },

  addAttributes() {
    return {
      ref: {
        default: '',
        parseHTML: (el) => el.getAttribute('data-cite-ref') ?? '',
        renderHTML: (attrs) => (attrs.ref ? { 'data-cite-ref': attrs.ref } : {}),
      },
    };
  },

  parseHTML() {
    return [{ tag: 'sup[data-cite-ref]' }, { tag: 'a[data-cite-ref]' }, { tag: 'cite[ref]' }];
  },

  renderHTML({ HTMLAttributes }) {
    return ['sup', mergeAttributes(this.options.HTMLAttributes, HTMLAttributes), 0];
  },

  addCommands() {
    return {
      setCite:
        (attrs) =>
        ({ commands }) =>
          commands.setMark(this.name, attrs),
      unsetCite:
        () =>
        ({ commands }) =>
          commands.unsetMark(this.name),
    };
  },
});

/**
 * Inline LaTeX source corresponding to `<inline-math>` in XML v1.0. It can be
 * bold or italic, but not part of a link, citation, term or code.
 */
export const InlineMathMark = Mark.create({
  name: 'inlineMath',
  inclusive: false,
  code: true,
  excludes: 'inlineMath code link cite term',

  parseHTML() {
    return [{ tag: 'span[data-inline-math]' }];
  },

  renderHTML({ HTMLAttributes }) {
    return [
      'span',
      mergeAttributes(HTMLAttributes, { 'data-inline-math': '', class: 'editor-inline-math' }),
      0,
    ];
  },
});

export interface TermOptions {
  HTMLAttributes: Record<string, unknown>;
}

/**
 * Inline glossary term mark corresponding to `<term ref="...">` in XML v1.0.
 * Styled with a clean dotted underline linking to document definitions.
 */
export const TermMark = Mark.create<TermOptions>({
  name: 'term',
  inclusive: false,

  addOptions() {
    return {
      HTMLAttributes: { class: 'editor-term' },
    };
  },

  addAttributes() {
    return {
      ref: {
        default: null,
        parseHTML: (el) => el.getAttribute('data-term-ref') ?? null,
        renderHTML: (attrs) => (attrs.ref ? { 'data-term-ref': attrs.ref } : {}),
      },
    };
  },

  parseHTML() {
    return [{ tag: 'span[data-term-ref]' }, { tag: 'span.editor-term' }, { tag: 'term' }];
  },

  renderHTML({ HTMLAttributes }) {
    return ['span', mergeAttributes(this.options.HTMLAttributes, HTMLAttributes), 0];
  },

  addCommands() {
    return {
      setTerm:
        (attrs) =>
        ({ commands }) =>
          commands.setMark(this.name, attrs ?? {}),
      toggleTerm:
        (attrs) =>
        ({ commands }) =>
          commands.toggleMark(this.name, attrs ?? {}),
      unsetTerm:
        () =>
        ({ commands }) =>
          commands.unsetMark(this.name),
    };
  },
});
