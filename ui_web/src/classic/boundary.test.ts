import { readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, relative, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const SRC_ROOT = resolve(import.meta.dirname, '..');

function walkFiles(dir: string, predicate: (rel: string) => boolean): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir).sort()) {
    const abs = resolve(dir, name);
    if (statSync(abs).isDirectory()) {
      out.push(...walkFiles(abs, predicate));
    } else {
      const rel = relative(SRC_ROOT, abs).replaceAll('\\', '/');
      if (predicate(rel)) out.push(rel);
    }
  }
  return out;
}

function extractRelativeImports(absFile: string): string[] {
  const code = readFileSync(absFile, 'utf8');
  const specs: string[] = [];
  // Match static ES imports/exports and dynamic import() calls.
  for (const match of code.matchAll(/(?:from|import)\s*\(?\s*['"]([^'"]+)['"]\s*\)?/g)) {
    const spec = match[1];
    if (spec.startsWith('.')) {
      const target = relative(SRC_ROOT, resolve(dirname(absFile), spec)).replaceAll('\\', '/');
      specs.push(target);
    }
  }
  return specs;
}

const isRuntimeSource = (rel: string) => /\.(?:ts|tsx)$/.test(rel) && !/\.(?:test|spec)\.(?:ts|tsx)$/.test(rel);

describe('C12 Shared Shell & Classic Layer Isolation', () => {
  it('keeps src/shell decoupled from all product-specific UI and catalogs', () => {
    const forbidden = [
      /^components\//,
      /^routes\//,
      /^pages\//,
      /^classic\//,
      /^tv\//,
      /^lib\/i18n\/(?:main|tv)(?:\/|Catalog)/,
    ];
    const files = walkFiles(resolve(SRC_ROOT, 'shell'), isRuntimeSource);
    const violations: string[] = [];
    for (const rel of files) {
      for (const target of extractRelativeImports(resolve(SRC_ROOT, rel))) {
        if (forbidden.some((rx) => rx.test(target))) {
          violations.push(`${rel} -> ${target}`);
        }
      }
    }
    expect(files.length).toBeGreaterThan(20);
    expect(violations).toEqual([]);
  });

  it('keeps src/classic decoupled from Soundsible product views, TV and main/tv catalogs', () => {
    const forbidden = [
      /^components\//,
      /^routes\//,
      /^pages\//,
      /^tv\//,
      /^lib\/discover$/,
      /^lib\/discoveryFeedStore/,
      /^lib\/i18n\/(?:main|tv)(?:\/|Catalog)/,
      /^stores\/(?:dj|library|collection|playlists|podcasts)$/,
    ];
    const files = walkFiles(resolve(SRC_ROOT, 'classic'), isRuntimeSource);
    const violations: string[] = [];
    for (const rel of files) {
      for (const target of extractRelativeImports(resolve(SRC_ROOT, rel))) {
        if (forbidden.some((rx) => rx.test(target))) {
          violations.push(`${rel} -> ${target}`);
        }
      }
    }
    expect(files.length).toBeGreaterThan(10);
    expect(violations).toEqual([]);
  });

  it('keeps platform modules (stores, lib, design, types) free of shell and product imports', () => {
    const forbidden = /^(?:shell|components|routes|pages|classic|tv)\//;
    const violations: string[] = [];
    for (const layer of ['stores', 'lib', 'design', 'types']) {
      for (const rel of walkFiles(resolve(SRC_ROOT, layer), isRuntimeSource)) {
        for (const target of extractRelativeImports(resolve(SRC_ROOT, rel))) {
          if (forbidden.test(target)) {
            violations.push(`${rel} -> ${target}`);
          }
        }
      }
    }
    expect(violations).toEqual([]);
  });

  it('keeps non-Classic app sources completely free of Classic imports', () => {
    const files = walkFiles(SRC_ROOT, (rel) => isRuntimeSource(rel) && !rel.startsWith('classic/'));
    const violations: string[] = [];
    for (const rel of files) {
      for (const target of extractRelativeImports(resolve(SRC_ROOT, rel))) {
        if (target === 'classic' || target.startsWith('classic/')) {
          violations.push(`${rel} -> ${target}`);
        }
      }
    }
    expect(files.length).toBeGreaterThan(50);
    expect(violations).toEqual([]);
  });

  it('keeps src/classic free of bespoke CSS stylesheets', () => {
    const stylesheets = walkFiles(resolve(SRC_ROOT, 'classic'), (rel) => /\.css$/i.test(rel));
    expect(stylesheets).toEqual([]);
  });
});
