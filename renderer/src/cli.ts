import { renderDocument } from './render';
import { renderMermaidStandalone } from './mermaid';
import { ValidationError } from './sanitize';

const MAX_STDIN_BYTES = 20 * 1024 * 1024; // 20 MiB

class InputLimitError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'InputLimitError';
  }
}

async function readStdin(maxBytes: number): Promise<string> {
  const chunks: Buffer[] = [];
  let total = 0;

  for await (const chunk of process.stdin) {
    const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    total += buf.length;
    if (total > maxBytes) {
      throw new InputLimitError(`stdin exceeds maximum allowed size of ${maxBytes} bytes`);
    }
    chunks.push(buf);
  }

  return Buffer.concat(chunks).toString('utf8');
}

function writeJsonError(code: string, message: string, path?: string): void {
  const payload: Record<string, string> = { error: code, message };
  if (path) {
    payload.path = path;
  }
  process.stderr.write(`${JSON.stringify(payload)}\n`);
}

async function main(): Promise<void> {
  let raw: string;
  try {
    raw = await readStdin(MAX_STDIN_BYTES);
  } catch (err) {
    if (err instanceof InputLimitError) {
      writeJsonError('INPUT_TOO_LARGE', err.message);
      process.exit(1);
    }
    writeJsonError('READ_ERROR', err instanceof Error ? err.message : String(err));
    process.exit(1);
  }

  if (raw.trim().length === 0) {
    writeJsonError('EMPTY_INPUT', 'stdin was empty; expected JSON AST');
    process.exit(1);
  }

  if (process.argv.includes('--mermaid')) {
    const svg = renderMermaidStandalone(raw);
    if (!svg) {
      writeJsonError('MERMAID_RENDER_FAILED', 'Could not render valid SVG for Mermaid source');
      process.exit(1);
    }
    process.stdout.write(svg);
    return;
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    writeJsonError('INVALID_JSON', err instanceof Error ? err.message : String(err));
    process.exit(1);
  }

  try {
    // renderDocument validates the AST internally via normalizeRenderInput + validateAst
    const { html } = renderDocument(parsed as Parameters<typeof renderDocument>[0]);
    process.stdout.write(html);
  } catch (err) {
    if (err instanceof ValidationError) {
      writeJsonError(err.code, err.message, err.path);
      process.exit(1);
    }
    writeJsonError('RENDER_ERROR', err instanceof Error ? err.message : String(err));
    process.exit(1);
  }
}

void main();
