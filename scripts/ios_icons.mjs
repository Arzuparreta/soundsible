#!/usr/bin/env node
// Exports the web's glyph set (ui_web/src/design/icons.tsx) as template SVG
// image sets for the iOS app, and writes the typed `SoundsibleIcon` enum that
// names them. The web file stays the one place an icon is drawn.
//
//   node scripts/ios_icons.mjs          write the outputs
//   node scripts/ios_icons.mjs --check  fail when the outputs are stale
import { readFile, writeFile, mkdir, rm, readdir } from 'node:fs/promises';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const source = join(root, 'ui_web/src/design/icons.tsx');
const assetDir = join(root, 'ios/App/Resources/Assets.xcassets/Icons');
const swiftOut = join(root, 'ios/SoundsibleKit/Sources/SoundsibleDesign/SoundsibleIcon.swift');

const kebab = (name) => name.replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase();
const swiftKeywords = new Set(['repeat', 'case', 'default', 'in', 'is', 'as', 'switch', 'if', 'else', 'for', 'while', 'return', 'import']);
const caseName = (exportName) => {
  const base = exportName.replace(/Icon$/, '');
  const name = base.charAt(0).toLowerCase() + base.slice(1);
  return swiftKeywords.has(name) ? `\`${name}\`` : name;
};
const attr = (text, name) => new RegExp(`(?:^|\\s)${name}="([^"]*)"`).exec(text)?.[1];

let constants = new Map();

function elementsOf(text) {
  const out = [];
  for (const match of text.matchAll(/<(path|circle|rect)\b([\s\S]*?)\/>/g)) {
    const [, tag] = match;
    const attrs = match[2].replace(/\bd=\{(\w+)\}/, (whole, id) => {
      if (!constants.has(id)) throw new Error(`Unknown path constant ${id}`);
      return `d="${constants.get(id)}"`;
    });
    out.push({ tag, attrs, filled: attr(attrs, 'fill') === 'currentColor' });
  }
  return out;
}

function parseDeclarations(code) {
  const starts = [...code.matchAll(/^export (?:const|function) (\w+Icon)\b/gm)];
  const stop = code.indexOf('export const menuIcons');
  const blocks = starts.map((m, i) => {
    const end = Math.min(starts[i + 1]?.index ?? code.length, stop > m.index ? stop : code.length);
    return { name: m[1], text: code.slice(m.index, end) };
  });
  // Drop the trailing doc comment of the next declaration from each block.
  return blocks.map((b) => ({ ...b, text: b.text.replace(/\n\/\*\*[\s\S]*$/, '') }));
}

function buildIcons(code) {
  constants = new Map([...code.matchAll(/^const (\w+) = '([^']+)';/gm)].map((m) => [m[1], m[2]]));
  const icons = new Map();
  const aliases = new Map();
  for (const { name, text } of parseDeclarations(code)) {
    const alias = /^export const \w+ = (\w+Icon);/.exec(text);
    if (alias) {
      aliases.set(name, alias[1]);
      continue;
    }
    let viewBox = attr(text, 'viewBox') ?? '0 0 24 24';
    const svgTag = /<svg[^>]*>/.exec(text)?.[0] ?? '';
    const solid = /fill="currentColor"/.test(svgTag) && !/stroke="currentColor"/.test(svgTag);
    const strokeWidth = /strokeWidth=\{([\d.]+)\}/.exec(text)?.[1] ?? '2';
    const variants = [];
    const lineD = /(?:line|filled)\('([^']+)'\)/.exec(text)?.[1];
    if (lineD) {
      const isFilled = /= filled\(/.test(text);
      variants.push({ name, elements: [{ tag: 'path', attrs: ` d="${lineD}"`, filled: false }], solid: isFilled });
    } else {
      const body = text
        .replace(/<mask[\s\S]*?<\/mask>/g, '')
        .replace(/<\/?g\b[^>]*>/g, '');
      const ternary = /props\.(\w+)\s*\?\s*(<\w+[^>]*?\/>)\s*:\s*(<\w+[^>]*?\/>)/.exec(body);
      if (ternary) {
        const [whole, flag, whenTrue, whenFalse] = ternary;
        const suffix = flag.charAt(0).toUpperCase() + flag.slice(1);
        variants.push({ name, elements: elementsOf(body.replace(whole, whenFalse)), solid });
        variants.push({ name: name.replace(/Icon$/, `${suffix}Icon`), elements: elementsOf(body.replace(whole, whenTrue)), solid });
      } else {
        variants.push({ name, elements: elementsOf(body), solid });
        if (/fill=\{props\.filled/.test(body)) {
          const els = elementsOf(body).map((e, i) => (i === 0 ? { ...e, filled: true } : e));
          variants.push({ name: name.replace(/Icon$/, 'FilledIcon'), elements: els, solid });
        }
      }
    }
    for (const v of variants) {
      if (v.elements.length === 0 || v.elements.some((e) => e.tag === 'path' && !attr(e.attrs, 'd'))) {
        throw new Error(`${v.name}: no drawable elements found`);
      }
      icons.set(v.name, { ...v, viewBox, strokeWidth });
    }
  }
  return { icons, aliases };
}

function svgFor({ elements, viewBox, strokeWidth, solid }) {
  const shapes = elements.map(({ tag, attrs, filled }) => {
    const keys = { path: ['d'], circle: ['cx', 'cy', 'r'], rect: ['x', 'y', 'width', 'height', 'rx'] }[tag];
    const parts = keys.map((k) => [k, attr(attrs, k)]).filter(([, v]) => v !== undefined).map(([k, v]) => `${k}="${v}"`);
    const paint = filled && !solid ? ' fill="#000000" stroke="none"' : '';
    return `  <${tag} ${parts.join(' ')}${paint}/>`;
  });
  const paint = solid
    ? 'fill="#000000"'
    : `fill="none" stroke="#000000" stroke-width="${strokeWidth}" stroke-linecap="round" stroke-linejoin="round"`;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${viewBox}" ${paint}>\n${shapes.join('\n')}\n</svg>\n`;
}

const contents = (file) => `${JSON.stringify({
  images: [{ filename: file, idiom: 'universal' }],
  info: { author: 'xcode', version: 1 },
  properties: { 'preserves-vector-representation': true, 'template-rendering-intent': 'template' },
}, null, 2)}\n`;

function swiftFor(icons, aliases) {
  const names = [...icons.keys()];
  const cases = names.map((n) => `    case ${caseName(n)}`).join('\n');
  const assets = names.map((n) => `        case .${caseName(n)}: "icon-${kebab(n.replace(/Icon$/, ''))}"`).join('\n');
  const canonical = (name) => (aliases.has(name) ? canonical(aliases.get(name)) : name);
  const statics = [...aliases.keys()].map((a) => `    public static let ${caseName(a)} = SoundsibleIcon.${caseName(canonical(a))}`).join('\n');
  return `// Generated by scripts/ios_icons.mjs from ui_web/src/design/icons.tsx.
// Do not edit: change the web glyphs and run \`node scripts/ios_icons.mjs\`.

/// The web's product glyphs, one template image set each in the app's asset
/// catalog (\`Icons/\`). SF Symbols stay for system affordances only.
public enum SoundsibleIcon: String, CaseIterable, Sendable {
${cases}

    /// Asset catalog name, resolved from the app bundle.
    public var assetName: String {
        switch self {
${assets}
        }
    }

${statics}
}

#if canImport(SwiftUI)
import SwiftUI

public extension Image {
    /// A product glyph. The asset lives in the app's catalog, not the package.
    init(soundsibleIcon icon: SoundsibleIcon) {
        self.init(icon.assetName, bundle: .main)
    }
}
#endif
`;
}

async function expectedOutputs() {
  const { icons, aliases } = buildIcons(await readFile(source, 'utf8'));
  const files = new Map();
  files.set(join(assetDir, 'Contents.json'), '{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n');
  for (const [name, icon] of icons) {
    const asset = `icon-${kebab(name.replace(/Icon$/, ''))}`;
    files.set(join(assetDir, `${asset}.imageset`, `${asset}.svg`), svgFor(icon));
    files.set(join(assetDir, `${asset}.imageset`, 'Contents.json'), contents(`${asset}.svg`));
  }
  files.set(swiftOut, swiftFor(icons, aliases));
  return files;
}

async function walk(dir) {
  const out = [];
  for (const entry of await readdir(dir, { withFileTypes: true }).catch(() => [])) {
    const p = join(dir, entry.name);
    if (entry.isDirectory()) out.push(...await walk(p));
    else out.push(p);
  }
  return out;
}

const expected = await expectedOutputs();
if (process.argv.includes('--check')) {
  const stale = [];
  for (const [path, text] of expected) {
    if (await readFile(path, 'utf8').catch(() => null) !== text) stale.push(path);
  }
  for (const path of await walk(assetDir)) if (!expected.has(path)) stale.push(path);
  if (stale.length > 0) {
    console.error(`Stale iOS icon outputs (run node scripts/ios_icons.mjs):\n${stale.map((p) => `  ${relative(root, p)}`).join('\n')}`);
    process.exit(1);
  }
  console.log(`iOS icons up to date (${expected.size} files).`);
} else {
  await rm(assetDir, { recursive: true, force: true });
  for (const [path, text] of expected) {
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, text);
  }
  console.log(`Wrote ${expected.size} files.`);
}
