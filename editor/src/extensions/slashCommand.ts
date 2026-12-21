import { Extension, type Editor, type Range } from '@tiptap/core';
import '@tiptap/starter-kit';
import Suggestion, { type SuggestionKeyDownProps, type SuggestionProps } from '@tiptap/suggestion';
import { computePosition, flip, offset, shift } from '@floating-ui/dom';
import { PluginKey } from '@tiptap/pm/state';

export interface SlashCommandItem {
  id: string;
  label: string;
  description: string;
  icon: string;
  keywords: string[];
  command: (props: { editor: Editor; range: Range }) => void;
}

const SLASH_ITEMS: SlashCommandItem[] = [
  {
    id: 'text',
    label: 'Text',
    description: 'Plain paragraph block',
    icon: '¶',
    keywords: ['paragraph', 'plain', 'p'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).setParagraph().run();
    },
  },
  {
    id: 'h2',
    label: 'Heading 2',
    description: 'Top-level section heading',
    icon: 'H2',
    keywords: ['section', 'heading', 'title', 'h2'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).setHeading({ level: 2 }).run();
    },
  },
  {
    id: 'h3',
    label: 'Heading 3',
    description: 'Subsection heading',
    icon: 'H3',
    keywords: ['subsection', 'heading', 'h3'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).setHeading({ level: 3 }).run();
    },
  },
  {
    id: 'bulletList',
    label: 'Bullet list',
    description: 'Unordered list of items',
    icon: '•',
    keywords: ['ul', 'bullets', 'list'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).toggleBulletList().run();
    },
  },
  {
    id: 'orderedList',
    label: 'Numbered list',
    description: 'Ordered list of steps',
    icon: '1.',
    keywords: ['ol', 'numbers', 'steps', 'list'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).toggleOrderedList().run();
    },
  },
  {
    id: 'codeBlock',
    label: 'Code block',
    description: 'Syntax-highlighted source snippet',
    icon: '</>',
    keywords: ['code', 'snippet', 'pre', 'yaml', 'elixir', 'ts'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).setCodeBlock().run();
    },
  },
  {
    id: 'callout-note',
    label: 'Callout (note)',
    description: 'Highlighted informational note',
    icon: 'ℹ',
    keywords: ['callout', 'note', 'info', 'aside'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertContent({
          type: 'callout',
          attrs: { kind: 'note', title: 'Note' },
          content: [{ type: 'paragraph' }],
        })
        .run();
    },
  },
  {
    id: 'callout-warning',
    label: 'Callout (warning)',
    description: 'Important caveat or requirement',
    icon: '⚠',
    keywords: ['callout', 'warning', 'caution', 'alert'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertContent({
          type: 'callout',
          attrs: { kind: 'warning', title: 'Warning' },
          content: [{ type: 'paragraph' }],
        })
        .run();
    },
  },
  {
    id: 'definition',
    label: 'Definition',
    description: 'Glossary term and meaning',
    icon: 'Df',
    keywords: ['definition', 'term', 'glossary'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertContent({
          type: 'definition',
          attrs: { term: '' },
          content: [{ type: 'text', text: 'Define this term…' }],
        })
        .run();
    },
  },
  {
    id: 'comparison',
    label: 'Comparison',
    description: 'Side-by-side Plain + Technical cards',
    icon: '◫',
    keywords: ['comparison', 'plain', 'technical', 'versus', 'vs'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertContent({
          type: 'comparison',
          attrs: { label: 'Plain vs Technical' },
          content: [
            {
              type: 'comparisonPlain',
              content: [{ type: 'text', text: 'Explain simply for any reader…' }],
            },
            {
              type: 'comparisonTechnical',
              content: [{ type: 'text', text: 'Describe exact technical mechanics…' }],
            },
          ],
        })
        .run();
    },
  },
  {
    id: 'excalidraw',
    label: 'Excalidraw',
    description: 'Embed a .excalidraw or SVG diagram export',
    icon: '✎',
    keywords: ['excalidraw', 'sketch', 'whiteboard', 'drawing', 'svg'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).run();
      window.dispatchEvent(new CustomEvent('alexandria-pick-image', { detail: { excalidraw: true } }));
    },
  },
  {
    id: 'image',
    label: 'Image',
    description: 'Upload PNG, JPEG, WebP, GIF, or SVG',
    icon: '🖼',
    keywords: ['image', 'img', 'photo', 'picture', 'screenshot', 'upload', 'svg'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).run();
      window.dispatchEvent(new CustomEvent('alexandria-pick-image'));
    },
  },
  {
    id: 'math',
    label: 'Math formula',
    description: 'LaTeX equation block (zero-JS escaped render)',
    icon: '∑',
    keywords: ['math', 'latex', 'equation', 'formula'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertContent({
          type: 'mathBlock',
          attrs: { content: 'f(x) = \\frac{1}{\\sqrt{2\\pi\\sigma^2}} e^{-\\frac{(x-\\mu)^2}{2\\sigma^2}}', caption: '' },
        })
        .run();
    },
  },
  {
    id: 'mermaid',
    label: 'Mermaid diagram',
    description: 'Live-rendered architecture diagram',
    icon: '◇',
    keywords: ['mermaid', 'diagram', 'figure', 'flowchart', 'architecture'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertContent({
          type: 'mermaidFigure',
          attrs: {
            alt: 'Architecture diagram',
            caption: '',
            format: 'mermaid',
            code: 'graph LR\n  A[Reader] --> B[Editor]\n  B --> C[(Yjs Doc)]',
          },
        })
        .run();
    },
  },
  {
    id: 'quote',
    label: 'Quote',
    description: 'Editorial blockquote',
    icon: '“',
    keywords: ['quote', 'blockquote', 'citation'],
    command: ({ editor, range }) => {
      editor.chain().focus().deleteRange(range).toggleBlockquote().run();
    },
  },
  {
    id: 'table',
    label: 'Table',
    description: 'Structured 3×3 data table',
    icon: '▦',
    keywords: ['table', 'grid', 'columns', 'rows'],
    command: ({ editor, range }) => {
      editor
        .chain()
        .focus()
        .deleteRange(range)
        .insertTable({ rows: 3, cols: 3, withHeaderRow: true })
        .run();
    },
  },
];

export const slashCommandPluginKey = new PluginKey('alexandriaSlashCommand');

export const SlashCommand = Extension.create({
  name: 'slashCommand',

  addProseMirrorPlugins() {
    return [
      Suggestion<SlashCommandItem, SlashCommandItem>({
        editor: this.editor,
        pluginKey: slashCommandPluginKey,
        char: '/',
        allowSpaces: false,
        allowedPrefixes: [' ', '\n', ''],
        allow: ({ editor }) => editor.isEditable,
        items: ({ query }) => {
          const q = query.trim().toLowerCase();
          if (!q) return SLASH_ITEMS;
          return SLASH_ITEMS.filter(
            (item) =>
              item.label.toLowerCase().includes(q) ||
              item.description.toLowerCase().includes(q) ||
              item.keywords.some((k) => k.includes(q)),
          );
        },
        command: ({ editor, range, props }) => {
          props.command({ editor, range });
        },
        render: () => {
          let popup: HTMLDivElement | null = null;
          let selectedIndex = 0;
          let currentProps: SuggestionProps<SlashCommandItem, SlashCommandItem> | null = null;

          const updatePopupPosition = (props: SuggestionProps<SlashCommandItem, SlashCommandItem>) => {
            if (!popup || !props.clientRect) return;
            const rectFn = props.clientRect;
            const virtualEl = {
              getBoundingClientRect: () => rectFn() ?? new DOMRect(0, 0, 0, 0),
            };
            void computePosition(virtualEl, popup, {
              placement: 'bottom-start',
              strategy: 'fixed',
              middleware: [offset(6), flip(), shift({ padding: 8 })],
            }).then(({ x, y }) => {
              if (!popup) return;
              popup.style.left = `${x}px`;
              popup.style.top = `${y}px`;
            });
          };

          const renderItems = () => {
            if (!popup || !currentProps) return;
            const items = currentProps.items;
            popup.innerHTML = '';

            if (items.length === 0) {
              const empty = document.createElement('div');
              empty.className = 'slash-empty';
              empty.textContent = 'No matching blocks';
              popup.appendChild(empty);
              return;
            }

            if (selectedIndex >= items.length) selectedIndex = 0;

            items.forEach((item, index) => {
              const btn = document.createElement('button');
              btn.type = 'button';
              btn.className = `slash-item${index === selectedIndex ? ' is-selected' : ''}`;
              btn.setAttribute('role', 'option');
              btn.setAttribute('aria-selected', String(index === selectedIndex));

              const icon = document.createElement('span');
              icon.className = 'slash-icon';
              icon.textContent = item.icon;

              const textWrap = document.createElement('span');
              textWrap.className = 'slash-text';

              const label = document.createElement('span');
              label.className = 'slash-label';
              label.textContent = item.label;

              const desc = document.createElement('span');
              desc.className = 'slash-desc';
              desc.textContent = item.description;

              textWrap.append(label, desc);
              btn.append(icon, textWrap);

              btn.addEventListener('mousedown', (e) => {
                e.preventDefault();
                currentProps?.command(item);
              });
              btn.addEventListener('mouseenter', () => {
                selectedIndex = index;
                updateSelectionVisual();
              });

              popup?.appendChild(btn);
            });
          };

          const updateSelectionVisual = () => {
            if (!popup) return;
            const buttons = popup.querySelectorAll('.slash-item');
            buttons.forEach((b, idx) => {
              b.classList.toggle('is-selected', idx === selectedIndex);
              b.setAttribute('aria-selected', String(idx === selectedIndex));
              if (idx === selectedIndex) {
                b.scrollIntoView({ block: 'nearest' });
              }
            });
          };

          const destroyPopup = () => {
            if (popup) {
              popup.remove();
              popup = null;
            }
          };

          return {
            onStart: (props) => {
              currentProps = props;
              selectedIndex = 0;
              popup = document.createElement('div');
              popup.className = 'slash-menu';
              popup.setAttribute('role', 'listbox');
              popup.setAttribute('aria-label', 'Insert block');
              document.body.appendChild(popup);
              renderItems();
              updatePopupPosition(props);
            },
            onUpdate: (props) => {
              currentProps = props;
              renderItems();
              updatePopupPosition(props);
            },
            onKeyDown: (props: SuggestionKeyDownProps) => {
              if (!currentProps || currentProps.items.length === 0) {
                if (props.event.key === 'Escape') {
                  destroyPopup();
                  return true;
                }
                return false;
              }
              const len = currentProps.items.length;
              if (props.event.key === 'ArrowDown') {
                props.event.preventDefault();
                selectedIndex = (selectedIndex + 1) % len;
                updateSelectionVisual();
                return true;
              }
              if (props.event.key === 'ArrowUp') {
                props.event.preventDefault();
                selectedIndex = (selectedIndex - 1 + len) % len;
                updateSelectionVisual();
                return true;
              }
              if (props.event.key === 'Enter') {
                props.event.preventDefault();
                const picked = currentProps.items[selectedIndex];
                if (picked) currentProps.command(picked);
                return true;
              }
              if (props.event.key === 'Escape') {
                props.event.preventDefault();
                destroyPopup();
                return true;
              }
              return false;
            },
            onExit: () => {
              destroyPopup();
              currentProps = null;
            },
          };
        },
      }),
    ];
  },
});
