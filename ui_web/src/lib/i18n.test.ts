import { beforeEach, describe, expect, it } from 'vitest';
import { LOCALES, locale, registerProductStrings, setLocale, t, tEn } from './i18n';
import { en } from '../testing/strings/en';
import { en as shellEn } from './i18n/shell/en';

beforeEach(async () => {
  await setLocale('en');
});

describe('translation lookup', () => {
  it('resolves a dotted key from the active dictionary', () => {
    expect(t('nav.library')).toBe(en.nav.library);
  });

  it('returns the key itself when nothing matches', () => {
    expect(t('nav.doesNotExist')).toBe('nav.doesNotExist');
  });

  it('interpolates named parameters', () => {
    expect(t('nav.library', { unused: 1 })).toBe(en.nav.library);
  });

  it('merges product string catalogs without clobbering shell keys', async () => {
    registerProductStrings({
      id: 'test-product',
      en: { testProduct: { heading: 'Hello World' } },
      loaders: { es: async () => ({ testProduct: { heading: 'Hola Mundo' } }) },
    });
    expect(t('testProduct.heading')).toBe('Hello World');
    expect(tEn('testProduct.heading')).toBe('Hello World');
    expect(t('nav.home')).toBe(shellEn.nav.home);
    await setLocale('es');
    expect(t('testProduct.heading')).toBe('Hola Mundo');
    expect(tEn('testProduct.heading')).toBe('Hello World');
  });
});

describe('on-demand dictionaries', () => {
  it('switches language once the chunk has loaded', async () => {
    await setLocale('es');

    expect(locale()).toBe('es');
    expect(t('nav.library')).not.toBe(en.nav.library);
  });

  it('falls back to English for a locale still in flight', () => {
    // Deliberately not awaited: the switch is immediate, the dictionary is not.
    void setLocale('zh');

    expect(locale()).toBe('zh');
    expect(t('nav.library')).toBe(en.nav.library);
  });

  it('serves every advertised locale', async () => {
    for (const { code } of LOCALES) {
      await setLocale(code);
      expect(locale()).toBe(code);
      // A loaded dictionary answers a known key with a real string, not the key.
      expect(t('nav.library')).not.toBe('nav.library');
      expect(t('nav.home')).not.toBe('nav.home');
    }
  });

  it('localizes nav.home across all locales', async () => {
    const expected: Record<string, string> = { en: 'Home', es: 'Inicio', fr: 'Accueil', zh: '首页' };
    for (const { code } of LOCALES) {
      await setLocale(code);
      expect(t('nav.home')).toBe(expected[code]);
    }
  });

  it('reuses an already loaded dictionary', async () => {
    await setLocale('es');
    const first = t('nav.library');
    await setLocale('en');
    await setLocale('es');

    expect(t('nav.library')).toBe(first);
  });
});

describe('keys the source asks for', () => {
  /* A key missing from the dictionary does not fail anything: `t` hands the key
   * back and the screen shows `common.nothingPlaying` where a sentence belongs.
   * Component tests mock `t` to echo keys, so they cannot notice either. This
   * reads every literal key the app passes to `t`/`tr` and looks it up. */
  it('finds every shell/platform literal key in shell/en and every product key in main/en', () => {
    const sources = import.meta.glob<string>([
      '../**/*.{ts,tsx}',
      '!../**/*.test.{ts,tsx}',
      '!./i18n/**',
      '!../main/i18n/**',
      '!../tv/i18n/**',
      '!../testing/**',
      '!../classic/**',
    ], {
      query: '?raw', import: 'default', eager: true,
    });
    const missing: string[] = [];
    for (const [file, text] of Object.entries(sources)) {
      const isShellOrPlatform = /^\.\.\/(?:shell|design|lib|stores|boot)\//.test(file);
      const targetDict = isShellOrPlatform ? shellEn : en;
      for (const [, key] of text.matchAll(/\b(?:t|tr|tEn)\(\s*['"]([a-zA-Z]\w*(?:\.\w+)+)['"]/g)) {
        const value = key.split('.').reduce<unknown>((node, part) => (node as Record<string, unknown> | undefined)?.[part], targetDict);
        if (typeof value !== 'string') missing.push(`${file}: ${key}`);
      }
    }
    expect(Object.keys(sources).length).toBeGreaterThan(100);
    expect(missing).toEqual([]);
  });

  /* The shell catalogue ships in every app's first load, so a string in it
   * that only one product uses costs the others for nothing. A key the source
   * names literally belongs to the shell only if shared code (shell, design,
   * lib, stores, boot) uses it, or more than one product does. Keys built at
   * run time (`android.pairing.${code}`) cannot be attributed and are skipped. */
  it('keeps strings only one product uses out of the shell catalogue', () => {
    const sources = import.meta.glob<string>([
      '../**/*.{ts,tsx}',
      '!../**/*.test.{ts,tsx}',
      '!./i18n/**',
      '!../main/i18n/**',
      '!../tv/i18n/**',
      '!../classic/i18n/**',
      '!../testing/**',
    ], { query: '?raw', import: 'default', eager: true });
    const owner = (file: string) => /^\.\.\/(main|classic|tv)\//.exec(file)?.[1] ?? 'shared';
    const keys: string[] = [];
    const walk = (node: Record<string, unknown>, prefix: string) => {
      for (const [k, v] of Object.entries(node)) {
        if (v && typeof v === 'object') walk(v as Record<string, unknown>, `${prefix}${k}.`);
        else keys.push(`${prefix}${k}`);
      }
    };
    walk(shellEn, '');
    const productOnly: string[] = [];
    for (const key of keys) {
      const users = new Set<string>();
      for (const [file, text] of Object.entries(sources)) {
        if (text.includes(`'${key}'`) || text.includes(`"${key}"`) || text.includes(`\`${key}\``)) users.add(owner(file));
      }
      if (users.size === 1 && !users.has('shared')) productOnly.push(`${key} (${[...users][0]})`);
    }
    expect(keys.length).toBeGreaterThan(400);
    expect(productOnly).toEqual([]);
  });
});
