import { beforeEach, describe, expect, it } from 'vitest';
import { LOCALES, registerProductStrings } from '../lib/i18n';
import { classicEn, classicProductStrings, ct, setClassicLocale } from './i18n';
import { classicEs } from './i18n/es';
import { epochLabel, genreLabel } from './labels';
import { classicFr } from './i18n/fr';
import { classicZh } from './i18n/zh';

registerProductStrings(classicProductStrings);

beforeEach(async () => {
  await setClassicLocale('en');
});

describe('Classic translation dictionary completeness', () => {
  it('resolves dotted keys across all locales and interpolates parameters', async () => {
    expect(ct('work.movementCount', { count: 4 })).toBe('4 movements');
    await setClassicLocale('es');
    expect(ct('work.movementCount', { count: 4 })).toBe('4 movimientos');
    await setClassicLocale('fr');
    expect(ct('work.movementCount', { count: 4 })).toBe('4 mouvements');
    await setClassicLocale('zh');
    expect(ct('work.movementCount', { count: 4 })).toBe('4 个乐章');
  });

  it('uses the singular form the locale assigns to a count', async () => {
    expect(ct('performer.recordingCount', { count: 1 })).toBe('1 recording');
    expect(ct('performer.recordingCount', { count: 0 })).toBe('0 recordings');
    await setClassicLocale('fr');
    expect(ct('library.workCount', { count: 0 })).toBe('0 œuvre');
    expect(ct('library.workCount', { count: 2 })).toBe('2 œuvres');
  });

  it('has every literal ct(...) key in en, es, fr and zh Classic catalogs', () => {
    const sources = import.meta.glob<string>(
      ['./**/*.{ts,tsx}', '!./**/*.test.{ts,tsx}', '!./i18n.ts', '!./i18n/**'],
      { query: '?raw', import: 'default', eager: true },
    );
    const catalogs: Record<string, unknown> = {
      en: classicEn,
      es: classicEs,
      fr: classicFr,
      zh: classicZh,
    };
    const missing: string[] = [];
    for (const [file, text] of Object.entries(sources)) {
      for (const [, key] of text.matchAll(/\bct\(\s*['"]([a-zA-Z]\w*(?:\.\w+)+)['"]/g)) {
        for (const { code } of LOCALES) {
          const dict = catalogs[code];
          const val = key.split('.').reduce<unknown>(
            (node, part) => (node as Record<string, unknown> | undefined)?.[part],
            dict,
          );
          if (typeof val !== 'string') missing.push(`${code}:${file}:${key}`);
        }
      }
    }
    expect(missing).toEqual([]);
  });

  it('names every period and genre of the catalogue in every locale', async () => {
    const periods = ['Medieval', 'Renaissance', 'Baroque', 'Classical', 'Early Romantic', 'Romantic', 'Late Romantic', '20th Century', 'Post-War', '21st Century'];
    const genres = ['Orchestral', 'Chamber', 'Keyboard', 'Vocal', 'Stage'];
    for (const { code } of LOCALES) {
      await setClassicLocale(code);
      for (const period of periods) expect(epochLabel(period)).not.toMatch(/^epochs\./);
      for (const genre of genres) expect(genreLabel(genre)).not.toMatch(/^genres\./);
    }
  });
});
