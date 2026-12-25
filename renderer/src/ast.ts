/**
 * The document AST, as in spec/schema/ast-v1.schema.json. The editor uses these
 * types too, so that neither can miss a kind of content the other knows.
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
