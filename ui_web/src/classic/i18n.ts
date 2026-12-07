import { locale, setLocale, t, type Locale, type ProductStringCatalog } from '../lib/i18n';
import { classicEn, en as classicEnRoot } from './i18n/en';

export type ClassicLocale = Locale;

export { classicEn };

export const classicProductStrings: ProductStringCatalog = {
  id: 'classic',
  en: classicEnRoot,
  loaders: {
    es: () => import('./i18n/es').then((m) => m.es),
    fr: () => import('./i18n/fr').then((m) => m.fr),
    zh: () => import('./i18n/zh').then((m) => m.zh),
  },
};

export function classicLocale(): ClassicLocale {
  return locale();
}

export async function setClassicLocale(next: ClassicLocale): Promise<void> {
  await setLocale(next);
}

export function ct(key: string, params?: Record<string, string | number>): string {
  const prefixed = `classic.${key}`;
  const resolved = t(prefixed, params);
  if (resolved !== prefixed) return resolved;
  const fallback = key.split('.').reduce<unknown>(
    (node, part) => (node as Record<string, unknown> | undefined)?.[part],
    classicEn,
  );
  if (typeof fallback !== 'string') return key;
  if (!params) return fallback;
  return fallback.replace(/\{(\w+)\}/g, (_, name: string) => String(params[name] ?? `{${name}}`));
}
