/*
 * The layers of the web code, as imports and as files (C12, C21, C26, C27 in
 * docs/internal/classical/HANDOFF.md).
 *
 *   shared   lib/, stores/, design/, types/, boot/, styles/   platform: no UI shell, no product
 *            shell/                                            the application shell
 *   products main/ (Soundsible), classic/ (Soundsible Classic), tv/ (Soundsible TV)
 *
 * The shared layer never imports a product, products never import each other,
 * and each product reaches the shell through its modules, not its stylesheets.
 */
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, relative, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const SRC = import.meta.dirname;
const PLATFORM = ['lib', 'stores', 'design', 'types', 'boot', 'styles'];
const PRODUCTS = ['main', 'classic', 'tv'] as const;

function walk(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir).sort()) {
    const abs = resolve(dir, name);
    if (statSync(abs).isDirectory()) out.push(...walk(abs));
    else out.push(relative(SRC, abs).replaceAll('\\', '/'));
  }
  return out;
}

const isRuntimeSource = (rel: string) => /\.(?:ts|tsx)$/.test(rel) && !/\.(?:test|spec)\.(?:ts|tsx)$/.test(rel) && !rel.endsWith('.d.ts');
const sources = (layer: string) => walk(resolve(SRC, layer)).filter(isRuntimeSource);

/** Every relative import of a file, as a path from src/ (static, dynamic and type-only). */
function imports(rel: string): string[] {
  const code = readFileSync(resolve(SRC, rel), 'utf8');
  const out: string[] = [];
  for (const match of code.matchAll(/(?:\bfrom\s*|\bimport\s*\(\s*|\bimport\s+)['"](\.{1,2}\/[^'"?]+)/g)) {
    out.push(relative(SRC, resolve(dirname(resolve(SRC, rel)), match[1])).replaceAll('\\', '/'));
  }
  return out;
}

function violations(files: string[], forbidden: (target: string, file: string) => boolean): string[] {
  return files.flatMap((rel) => imports(rel).filter((target) => forbidden(target, rel)).map((target) => `${rel} -> ${target}`));
}

const inLayer = (target: string, layers: readonly string[]) => layers.some((layer) => target === layer || target.startsWith(`${layer}/`));

describe('web code layers', () => {
  it('keeps the platform free of the shell and of every product', () => {
    const files = PLATFORM.flatMap(sources);
    expect(files.length).toBeGreaterThan(100);
    expect(violations(files, (target) => inLayer(target, ['shell', ...PRODUCTS]))).toEqual([]);
  });

  it('keeps the shell free of every product', () => {
    const files = sources('shell');
    expect(files.length).toBeGreaterThan(50);
    expect(violations(files, (target) => inLayer(target, PRODUCTS))).toEqual([]);
  });

  it.each(PRODUCTS)('keeps %s free of the other products', (product) => {
    const files = sources(product);
    expect(files.length).toBeGreaterThan(10);
    const others = PRODUCTS.filter((other) => other !== product);
    expect(violations(files, (target) => inLayer(target, others))).toEqual([]);
  });

  it('keeps Soundsible Classic off the Soundsible-only parts of the platform', () => {
    const forbidden = [/^lib\/discover$/, /^lib\/discoveryFeedStore/, /^stores\/(?:dj|library|collection|playlists|podcasts)$/];
    expect(violations(sources('classic'), (target) => forbidden.some((rx) => rx.test(target)))).toEqual([]);
  });

  it('keeps in the platform only what more than one product, or the platform itself, imports', () => {
    const importers = new Map<string, Set<string>>();
    for (const rel of [...PLATFORM, 'shell', ...PRODUCTS].flatMap(sources)) {
      for (const target of imports(rel)) {
        const layer = rel.split('/')[0];
        importers.set(target, (importers.get(target) ?? new Set()).add(inLayer(layer, PRODUCTS) ? layer : 'shared'));
      }
    }
    const owned = ['lib', 'stores'].flatMap(sources).map((rel) => rel.replace(/\.tsx?$/, ''))
      .filter((module) => importers.get(module)?.size === 1 && !importers.get(module)?.has('shared'))
      .map((module) => `${module} (only ${[...importers.get(module)!][0]})`);
    expect(owned).toEqual([]);
  });

  it('lets products reach the shell through its modules, not its stylesheets', () => {
    expect(violations(PRODUCTS.flatMap(sources), (target) => /^shell\/.*\.module\.css$/.test(target))).toEqual([]);
  });

  it('builds every route page from the shared page frame (shell/Page.tsx)', () => {
    const handWritten: string[] = [];
    for (const rel of PRODUCTS.flatMap(sources)) {
      const code = readFileSync(resolve(SRC, rel), 'utf8');
      if (/class=["'{`]+view\b/.test(code)) handWritten.push(`${rel}: .view`);
      if (code.includes('data-primary-scroll')) handWritten.push(`${rel}: [data-primary-scroll]`);
      if (code.includes('registerPrimaryScroll(')) handWritten.push(`${rel}: registerPrimaryScroll`);
    }
    expect(handWritten).toEqual([]);
  });
});
