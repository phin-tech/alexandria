import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
import { istioMigrationAst } from './istio-fixture';

const CLI_PATH = resolve(import.meta.dirname, '..', 'dist', 'cli.js');

function runCli(input: string) {
  return spawnSync(process.execPath, [CLI_PATH], {
    input,
    encoding: 'utf8',
    maxBuffer: 25 * 1024 * 1024,
  });
}

describe('dist/cli.js end-to-end', () => {
  it('renders wrapper JSON with manifest provenance and asset_base_url', () => {
    expect(existsSync(CLI_PATH), 'Run npm run build before CLI tests').toBe(true);

    const payload = JSON.stringify({
      ast: {
        ...istioMigrationAst,
        title: 'Istio Migration Proposal <untrusted>',
      },
      manifest: {
        document_id: istioMigrationAst.id,
        version: 1,
        provenance: {
          agent: 'test-agent',
          source: '<b>raw</b>',
        },
      },
      options: {
        asset_base_url: '/api/v1/documents/istio-migration-proposal/versions/1/assets/',
        interactive: false,
      },
    });

    const proc = runCli(payload);
    expect(proc.status).toBe(0);
    expect(proc.stderr).toBe('');

    const html = proc.stdout;
    expect(html).toContain('<!DOCTYPE html>');
    expect(html).toContain('http-equiv="Content-Security-Policy"');
    expect(html).toContain("default-src &#39;none&#39;");
    expect(html).toContain('<style>');
    expect(html).not.toMatch(/<script\b/i);
    expect(html).toContain('&lt;untrusted&gt;');
    expect(html).toContain('&lt;b>raw&lt;/b>');
    expect(html).not.toContain('<b>raw</b>');
    expect(html).toContain('.doc-title');
    expect(html).toContain('Architecture Overview');
    expect(html).toContain('Steady-State Mesh Memory per Node');
    expect(html).toContain('Provenance (untrusted metadata)');
  });

  it('renders reader_header when supplied in options', () => {
    const payload = JSON.stringify({
      ast: istioMigrationAst,
      options: {
        reader_header: {
          back_url: '/documents/istio-migration-proposal',
          annotations_url: '/documents/istio-migration-proposal#annotations',
          version: 2,
          visibility: 'shared',
          status: 'review',
          annotations_count: 2,
          provenance_label: 'architecture-assistant',
        },
      },
    });

    const proc = runCli(payload);
    expect(proc.status).toBe(0);
    expect(proc.stderr).toBe('');

    const html = proc.stdout;
    expect(html).toContain('class="reader-header"');
    expect(html).toContain('href="/documents/istio-migration-proposal"');
    expect(html).toContain('← Alexandria');
    expect(html).toContain('>v2</span>');
    expect(html).toContain('>shared</span>');
    expect(html).toContain('architecture-assistant');
    expect(html).toContain('Annotations (2)');
    expect(html).not.toMatch(/<script\b/i);
  });

  it('renders raw DocumentAST without wrapper', () => {
    const proc = runCli(JSON.stringify(istioMigrationAst));
    expect(proc.status).toBe(0);
    expect(proc.stdout).toContain('Istio Migration Proposal');
    expect(proc.stdout).not.toMatch(/<script\b/i);
  });

  it('returns exit code 1 with JSON error on stderr for invalid inputs', () => {
    const empty = runCli('   ');
    expect(empty.status).toBe(1);
    expect(JSON.parse(empty.stderr).error).toBe('EMPTY_INPUT');

    const badJson = runCli('{not json');
    expect(badJson.status).toBe(1);
    expect(JSON.parse(badJson.stderr).error).toBe('INVALID_JSON');

    const badAst = runCli(JSON.stringify({ version: '9.9', id: 'x' }));
    expect(badAst.status).toBe(1);
    expect(JSON.parse(badAst.stderr).error).toBe('INVALID_AST');
  });
});
