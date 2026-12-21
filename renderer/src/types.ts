/**
 * Exact TypeScript types mirroring spec/schema/ast-v1-details.md
 * and spec/schema/ast-v1.schema.json.
 */

export interface DocumentAST {
  version: '1.0';
  id: string;
  lang: string;
  title: string;
  subtitle?: string | null;
  summary?: Inline[] | null;
  meta?: DocumentMeta;
  sections: Section[];
  references?: Reference[];
}

export interface DocumentMeta {
  authors?: string[];
  tags?: string[];
  status?: string | null;
  created?: string | null;
  updated?: string | null;
}

export interface Reference {
  id: string;
  title: string;
  authors?: string | null;
  url?: string | null;
  year?: string | null;
  note?: string | null;
}

export type Inline =
  | TextInline
  | StrongInline
  | EmInline
  | StrikeInline
  | CodeInline
  | MathInline
  | LinkInline
  | CiteInline
  | TermInline;

export interface TextInline {
  type: 'text';
  text: string;
}

export interface StrongInline {
  type: 'strong';
  children: Inline[];
}

export interface EmInline {
  type: 'em';
  children: Inline[];
}

export interface StrikeInline {
  type: 'strike';
  children: Inline[];
}

export interface CodeInline {
  type: 'code';
  text: string;
}

export interface MathInline {
  type: 'math';
  text: string;
}

export interface LinkInline {
  type: 'link';
  href: string;
  title?: string | null;
  text: string;
}

export interface CiteInline {
  type: 'cite';
  ref: string;
  text: string;
}

export interface TermInline {
  type: 'term';
  ref?: string | null;
  text: string;
}

export type Block =
  | Section
  | Paragraph
  | List
  | Comparison
  | CodeBlock
  | Figure
  | Table
  | Chart
  | Callout
  | Definition
  | Quote
  | MathBlock;

export interface Section {
  type: 'section';
  id: string;
  heading: string;
  children: Block[];
}

export interface Paragraph {
  type: 'paragraph';
  id: string;
  children: Inline[];
}

export interface List {
  type: 'list';
  id: string;
  ordered: boolean;
  items: Inline[][];
}

export interface Comparison {
  type: 'comparison';
  id: string;
  label?: string | null;
  plain: Inline[];
  technical: Inline[];
}

export interface CodeBlock {
  type: 'code';
  id: string;
  language: string | null;
  filename: string | null;
  caption: string | null;
  content: string;
}

export type DiagramFormat = 'ascii' | 'mermaid' | 'dot';

export interface Diagram {
  format: DiagramFormat;
  content: string;
}

export interface Figure {
  type: 'figure';
  id: string;
  src: string | null;
  alt: string;
  caption: Inline[] | null;
  diagram: Diagram | null;
}

export type TableAlign = 'left' | 'center' | 'right';

export interface TableColumn {
  label: string;
  align: TableAlign;
}

export interface Table {
  type: 'table';
  id: string;
  caption: string | null;
  columns: TableColumn[];
  rows: Inline[][][];
}

export type ChartType = 'bar' | 'line' | 'area' | 'pie' | 'scatter';

export interface ChartPoint {
  label: string;
  value: number;
}

export interface ChartSeries {
  name: string;
  points: ChartPoint[];
}

export interface Chart {
  type: 'chart';
  id: string;
  chart_type: ChartType;
  title: string | null;
  caption: string | null;
  unit: string | null;
  series: ChartSeries[];
}

export type CalloutKind = 'note' | 'tip' | 'warning' | 'caution' | 'important';

export interface Callout {
  type: 'callout';
  id: string;
  kind: CalloutKind;
  title: string | null;
  paragraphs: Inline[][];
}

export interface Definition {
  type: 'definition';
  id: string;
  term: string;
  meaning: Inline[];
}

export interface Quote {
  type: 'quote';
  id: string;
  paragraphs: Inline[][];
  attribution: string | null;
}

export interface MathBlock {
  type: 'math';
  id: string;
  content: string;
  caption?: string | null;
  display?: 'block' | 'inline';
}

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
