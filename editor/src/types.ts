import type { JSONContent } from '@tiptap/core';
import type { DocumentAST, Inline } from '../../renderer/src/ast';

export type * from '../../renderer/src/ast';

export interface DocumentMetaState {
  id: string;
  lang: string;
  title: string;
  subtitle: string | null;
  summary?: Inline[] | null;
  authors: string[];
  tags: string[];
  status: string | null;
  created: string | null;
  updated: string | null;
}

export interface AnnotationRecord {
  id: string;
  node_id: string;
  kind: string;
  status: string;
  anchor_quote?: string | null;
  prefix?: string | null;
  suffix?: string | null;
  rel_start?: string | null;
  rel_end?: string | null;
  term?: string | null;
  title?: string | null;
  body: string;
  resolution_body?: string | null;
  author_label?: string | null;
  origin_label?: string | null;
  parent_id?: string | null;
  created_at?: string | null;
}

export interface CapturedAnchor {
  node_id: string;
  anchor_quote: string;
  prefix: string;
  suffix: string;
  rel_start: string | null;
  rel_end: string | null;
}

export type EditorRole = 'author' | 'editor' | 'commenter' | 'viewer';

export interface EditorUser {
  id: string;
  name: string;
  color?: string;
}

export interface GlobalGlossaryEntry {
  id: string;
  term: string;
  definition: string;
}

/** The shared live draft, compared with what has been published. */
export interface DraftState {
  revision: number;
  /** A version was published that this draft does not contain. */
  stale: boolean;
  /** When stale: the published content the draft was started from. */
  base_ast?: DocumentAST | null;
}

export interface EditorConfig {
  docId: string;
  pubId: string;
  role: EditorRole;
  user: EditorUser;
  socketToken?: string;
  socketUrl?: string;
  csrfToken?: string;
  version?: number;
  initialAst: DocumentAST;
  annotations: AnnotationRecord[];
  globalGlossary?: GlobalGlossaryEntry[];
  useGlobalGlossary?: boolean;
  draft?: DraftState;
  onPublish?: (xml: string, overwrite?: boolean) => Promise<{ version: number; url: string }>;
  onResetDraft?: (revision: number) => Promise<unknown>;
  onCreateAnnotation?: (payload: {
    node_id: string;
    kind: string;
    body: string;
    title?: string | null;
    term?: string | null;
    anchor_quote?: string | null;
    prefix?: string | null;
    suffix?: string | null;
    rel_start?: string | null;
    rel_end?: string | null;
    save_global?: boolean;
  }) => Promise<AnnotationRecord | unknown>;
  onReviewAnnotation?: (
    id: string,
    status: string,
    extra?: Record<string, unknown>,
  ) => Promise<AnnotationRecord | unknown>;
  onReplyAnnotation?: (
    parentId: string,
    nodeId: string,
    body: string,
  ) => Promise<AnnotationRecord | unknown>;
  onDeleteAnnotation?: (id: string) => Promise<unknown>;
  onPromoteGlobal?: (id: string) => Promise<{ ok: boolean; proposed?: boolean; error?: string }>;
  onUploadImage?: (file: File) => Promise<{ name: string; url: string }>;
  backUrl?: string;
  manageUrl?: string;
}

export interface EditorHandle {
  destroy: () => void;
  getXml: () => string;
  setAnnotations: (list: AnnotationRecord[]) => void;
  setGlobalGlossary?: (list: GlobalGlossaryEntry[]) => void;
  setPublished?: (payload: { version: number; draft: DraftState }) => void;
}

export type CollaboratorPresence = {
  clientId: number;
  name: string;
  color: string;
  id?: string;
  role?: string;
};

export type CodecDoc = JSONContent;
