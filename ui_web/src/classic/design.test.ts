import { readdirSync, readFileSync, statSync } from 'node:fs';
import { relative, resolve } from 'node:path';
import postcss from 'postcss';
import { describe, expect, it } from 'vitest';
import { controlDebt, inlineStyleDebt, styleDebt } from '../../scripts/check-design.mjs';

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

const isRuntimeSource = (rel: string) => /\.(?:ts|tsx)$/.test(rel) && !/\.(?:test|spec)\.(?:ts|tsx)$/.test(rel);

describe('Soundsible Classic uses the shared design system only', () => {
  it('keeps src/classic CSS modules strictly token-based with zero custom palette or typography rules', () => {
    const cssFiles = walkFiles(resolve(SRC_ROOT, 'classic'), (rel) => /\.css$/i.test(rel));
    const violations: string[] = [];
    for (const rel of cssFiles) {
      if (!rel.endsWith('.module.css')) violations.push(`${rel}: only CSS modules allowed`);
      const css = readFileSync(resolve(SRC_ROOT, rel), 'utf8');
      if (styleDebt(css) > 0) violations.push(`${rel}: contains literal colors or px sizes`);
      const root = postcss.parse(css);
      let customDeclOrFont = false;
      root.walkDecls((decl) => {
        if (decl.prop.startsWith('--')) customDeclOrFont = true;
      });
      root.walkAtRules('font-face', () => {
        customDeclOrFont = true;
      });
      if (customDeclOrFont) {
        violations.push(`${rel}: declares custom theme palette or font tokens`);
      }
    }
    expect(violations).toEqual([]);
  });

  it('keeps src/classic TSX free of raw HTML controls and inline style attributes', () => {
    const files = walkFiles(resolve(SRC_ROOT, 'classic'), isRuntimeSource);
    const violations: string[] = [];
    for (const rel of files) {
      const code = readFileSync(resolve(SRC_ROOT, rel), 'utf8');
      const controls = controlDebt(code);
      const inlineStyles = inlineStyleDebt(code);
      if (controls > 0) violations.push(`${rel}: ${controls} raw HTML control(s)`);
      if (inlineStyles > 0) violations.push(`${rel}: ${inlineStyles} inline style attribute(s)`);
    }
    expect(violations).toEqual([]);
  });
});
