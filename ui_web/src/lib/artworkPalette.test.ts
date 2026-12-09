import { readFileSync } from 'node:fs';
import path from 'node:path';
import { expect, it } from 'vitest';
import { artworkAccent } from './artworkPalette';
import { blend, contrast, deriveCustomColors } from '../boot/customColors.js';

interface AccentVector {
  name: string;
  seed: string;
  scheme: 'dark' | 'light';
  canvas: string;
  expected: Record<string, string>;
}

it('keeps artwork ink, fill states and on-fill ink legible at the material extremes', () => {
  for (const scheme of ['dark', 'light'] as const) {
    const dark = scheme === 'dark';
    for (const seed of ['#ffcc11', '#6644ff', '#00ff88', '#ff0088', '#777777']) {
      const base = deriveCustomColors({ canvas: '#99734f', accent: seed }, scheme).tokens['bg-base'];
      const palette = artworkAccent(seed, scheme, base);
      const stage = dark ? '#707076' : '#ceced3';
      const material = blend(base, dark ? '#ffffff' : '#000000', 0.28);
      expect(contrast(palette['accent-ink'], stage)).toBeGreaterThanOrEqual(4.5);
      expect(contrast(palette['accent-ink'], blend(material, palette['accent-ink'], 0.09))).toBeGreaterThanOrEqual(4.5);
      for (const surface of [base, stage, material]) {
        for (const fill of [palette.accent, palette['accent-hover'], palette['accent-press']]) {
          expect(contrast(fill, surface)).toBeGreaterThanOrEqual(3);
          expect(contrast(fill, palette['ink-on-accent'])).toBeGreaterThanOrEqual(4.5);
        }
      }
    }
  }
});

it('matches the shared cross-platform artwork accent vectors', () => {
  const { vectors } = JSON.parse(
    readFileSync(path.resolve(process.cwd(), '../shared/contracts/design/accent_vectors.json'), 'utf8'),
  ) as { vectors: AccentVector[] };
  expect(vectors.length).toBeGreaterThan(0);
  for (const vector of vectors) {
    expect(artworkAccent(vector.seed, vector.scheme, vector.canvas), vector.name).toEqual(vector.expected);
  }
});
