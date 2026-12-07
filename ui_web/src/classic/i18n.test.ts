import { beforeEach, describe, expect, it } from 'vitest';
import { LOCALES, registerProductStrings } from '../lib/i18n';
import { classicEn, classicProductStrings, ct, setClassicLocale } from './i18n';
import { classicEs } from './i18n/es';
import { classicFr } from './i18n/fr';
import { classicZh } from './i18n/zh';

registerProductStrings(classicProductStrings);

beforeEach(async () => {
  await setClassicLocale('en');
});

describe('Classic translation dictionary completeness', () => {
  it('resolves dotted keys across all locales and interpolates parameters', async () => {
    expect(ct('home.movementsCount', { count: 4 })).toBe('4 movements');
    await setClassicLocale('es');
    expect(ct('home.movementsCount', { count: 4 })).toBe('4 movimientos');
    await setClassicLocale('fr');
    expect(ct('home.movementsCount', { count: 4 })).toBe('4 mouvements');
    await setClassicLocale('zh');
    expect(ct('home.movementsCount', { count: 4 })).toBe('4 个乐章');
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
});
