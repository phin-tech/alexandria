import { mount as svelteMount, unmount as svelteUnmount } from 'svelte';
import EditorApp from './EditorApp.svelte';
import './editor.css';
import type { AnnotationRecord, DraftState, EditorConfig, EditorHandle, GlobalGlossaryEntry } from './types';

interface MountedExports {
  getXml: () => string;
  setAnnotations: (list: AnnotationRecord[]) => void;
  setGlobalGlossary?: (list: GlobalGlossaryEntry[]) => void;
  setPublished?: (payload: { version: number; draft: DraftState }) => void;
}

export function mount(el: HTMLElement, config: EditorConfig): EditorHandle {
  // Replace loading placeholder instead of appending beneath it.
  el.replaceChildren();

  const instance = svelteMount(EditorApp, {
    target: el,
    props: { config },
  }) as unknown as MountedExports;

  return {
    destroy() {
      void svelteUnmount(instance as unknown as Record<string, unknown>);
    },
    getXml() {
      return typeof instance.getXml === 'function' ? instance.getXml() : '';
    },
    setAnnotations(list: AnnotationRecord[]) {
      if (typeof instance.setAnnotations === 'function') {
        instance.setAnnotations(list);
      }
    },
    setGlobalGlossary(list: GlobalGlossaryEntry[]) {
      if (typeof instance.setGlobalGlossary === 'function') {
        instance.setGlobalGlossary(list);
      }
    },
    setPublished(payload) {
      instance.setPublished?.(payload);
    },
  };
}

declare global {
  interface Window {
    AlexandriaEditor?: {
      mount: typeof mount;
    };
  }
}

if (typeof window !== 'undefined') {
  window.AlexandriaEditor = { mount };
}
