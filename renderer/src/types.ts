import type { DocumentAST } from './ast';

export type * from './ast';

export interface ManifestProvenance {
  agent?: string | null;
  model?: string | null;
  harness?: string | null;
  source?: string | null;
  tool?: string | null;
  session_id?: string | null;
  generated_at?: string | null;
  [key: string]: unknown;
}

export interface Manifest {
  document_id?: string;
  version?: number | string;
  published_at?: string | null;
  provenance?: ManifestProvenance | null;
  [key: string]: unknown;
}

export interface ReaderHeaderOptions {
  back_url?: string | null;
  annotations_url?: string | null;
  version?: number | null;
  visibility?: 'private' | 'shared' | string | null;
  status?: string | null;
  annotations_count?: number | null;
  provenance_label?: string | null;
}

export interface ReaderAnnotation {
  id: string;
  node_id: string;
  kind: 'comment' | 'definition' | 'footnote' | 'revision' | string;
  status: 'open' | 'accepted' | 'revised' | 'rejected' | string;
  term?: string | null;
  title?: string | null;
  body: string;
  anchor_quote?: string | null;
  author_label?: string | null;
  origin_label?: string | null;
  incorporated_version?: number | null;
  created_at?: string | null;
}

export interface GlobalGlossaryEntry {
  id?: string | null;
  term: string;
  definition: string;
}

export interface RenderOptions {
  asset_base_url?: string;
  interactive?: boolean;
  reader_header?: ReaderHeaderOptions | null;
  annotations?: ReaderAnnotation[] | null;
  global_glossary?: GlobalGlossaryEntry[] | null;
}

export interface RenderInput {
  ast: DocumentAST;
  manifest?: Manifest | null;
  options?: RenderOptions;
}

export interface RenderResult {
  html: string;
  sha256: string;
}
