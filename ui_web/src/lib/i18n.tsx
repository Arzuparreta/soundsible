import { createSignal } from 'solid-js';
import { en as shellEn, type ShellDict } from './i18n/shell/en';

export type Locale = 'en' | 'es' | 'zh' | 'fr';
type StringTree = Record<string, unknown>;

export interface ProductStringCatalog {
  id: string;
  en: StringTree;
  loaders?: Partial<Record<Exclude<Locale, 'en'>, () => Promise<StringTree>>>;
}

/** Locales offered in Settings, each with its own-language label so the picker
 * stays legible regardless of the active language. */
export const LOCALES: { code: Locale; label: string; native: string }[] = [
  { code: 'en', label: 'English', native: 'English' },
  { code: 'es', label: 'Spanish', native: 'Español' },
  { code: 'zh', label: 'Chinese', native: '中文' },
  { code: 'fr', label: 'French', native: 'Français' },
];

/**
 * Only the shared shell English strings ship in the initial login bundle.
 * Shell locale chunks and product-specific string catalogs load on demand.
 */
const shellLoaders: Record<Exclude<Locale, 'en'>, () => Promise<ShellDict>> = {
  es: () => import('./i18n/shell/es').then((m) => m.es),
  zh: () => import('./i18n/shell/zh').then((m) => m.zh),
  fr: () => import('./i18n/shell/fr').then((m) => m.fr),
};

const registeredProducts = new Map<string, ProductStringCatalog>();
const shellLocaleCache = new Map<Locale, StringTree>([['en', shellEn]]);
const productLocaleCache = new Map<string, Partial<Record<Locale, StringTree>>>();

function isPlainObject(value: unknown): value is StringTree {
  return Boolean(value) && typeof value === 'object' && !Array.isArray(value);
}

function mergeTrees(base: StringTree, overlay: StringTree): StringTree {
  const out: StringTree = { ...base };
  for (const [key, val] of Object.entries(overlay)) {
    const prev = out[key];
    out[key] = isPlainObject(prev) && isPlainObject(val) ? mergeTrees(prev, val) : val;
  }
  return out;
}

function buildCombinedLocale(l: Locale): StringTree {
  let combined = shellLocaleCache.get(l) ?? shellEn;
  for (const [id, catalog] of registeredProducts) {
    const overlay = l === 'en' ? catalog.en : (productLocaleCache.get(id)?.[l] ?? catalog.en);
    combined = mergeTrees(combined, overlay);
  }
  return combined;
}

// Read by `t()`, so a dictionary arriving or product registering re-renders
// whatever displayed fallback strings in the meantime.
const [dictionaries, setDictionaries] = createSignal<Partial<Record<Locale, StringTree>>>({ en: shellEn });

function rebuildLocale(l: Locale): void {
  const combined = buildCombinedLocale(l);
  setDictionaries((previous) => ({ ...previous, [l]: combined }));
}

/**
 * Register a product-specific string catalog (`main` or `classic`) so shared `t()`
 * and `tEn()` resolve product keys without shipping unused product strings in other builds.
 */
export function registerProductStrings(catalog: ProductStringCatalog): void {
  registeredProducts.set(catalog.id, catalog);
  if (!productLocaleCache.has(catalog.id)) {
    productLocaleCache.set(catalog.id, { en: catalog.en });
  } else {
    productLocaleCache.get(catalog.id)!.en = catalog.en;
  }
  rebuildLocale('en');
  for (const cachedLocale of shellLocaleCache.keys()) {
    if (cachedLocale !== 'en') rebuildLocale(cachedLocale);
  }
  const active = current();
  if (active !== 'en') void loadDictionary(active);
}

const pending = new Map<Locale, Promise<void>>();

function hasAllChunksFor(l: Locale): boolean {
  if (l === 'en') return true;
  if (!shellLocaleCache.has(l)) return false;
  for (const [id, catalog] of registeredProducts) {
    if (catalog.loaders?.[l] && !productLocaleCache.get(id)?.[l]) return false;
  }
  return Boolean(dictionaries()[l]);
}

/** Fetch a locale's shell + registered product dictionaries if missing. Resolves when usable. */
function loadDictionary(l: Locale): Promise<void> {
  if (l === 'en' || hasAllChunksFor(l)) return Promise.resolve();
  const inFlight = pending.get(l);
  if (inFlight) return inFlight;

  const jobs: Promise<void>[] = [];
  if (!shellLocaleCache.has(l)) {
    jobs.push(
      shellLoaders[l]().then((dict) => {
        shellLocaleCache.set(l, dict);
      }),
    );
  }
  for (const [id, catalog] of registeredProducts) {
    const loader = catalog.loaders?.[l];
    if (loader && !productLocaleCache.get(id)?.[l]) {
      jobs.push(
        loader().then((dict) => {
          const entry = productLocaleCache.get(id) ?? { en: catalog.en };
          entry[l] = dict;
          productLocaleCache.set(id, entry);
        }),
      );
    }
  }

  const task = Promise.all(jobs)
    .then(() => {
      rebuildLocale(l);
    })
    .catch(() => {
      // A failed chunk fetch leaves any loaded fallback in place rather than
      // blanking the interface.
      if (shellLocaleCache.has(l)) rebuildLocale(l);
    })
    .finally(() => {
      pending.delete(l);
      if (!hasAllChunksFor(l) && l === current()) {
        // A product registered while the chunk fetch was in flight.
      }
    });
  pending.set(l, task);
  return task;
}

const VALID: Locale[] = LOCALES.map((l) => l.code);

function detectInitial(): Locale {
  try {
    const stored = localStorage.getItem('lang') as Locale | null;
    if (stored && VALID.includes(stored)) return stored;
  } catch {
    /* ignore */
  }
  return 'en';
}

const [current, setCurrent] = createSignal<Locale>(detectInitial());

/** Reactive current locale. Call inside a tracking scope to react to changes. */
export function locale(): Locale {
  return current();
}

function applyDocumentLocale(l: Locale): void {
  if (typeof document === 'undefined') return;
  document.documentElement.lang = l;
}

/**
 * One-time bootstrap: syncs <html lang> and fetches the stored locale.
 *
 * Resolves once that dictionary is usable, so a caller that awaits it paints
 * in the right language instead of flashing English first.
 */
export function initLocale(): Promise<void> {
  applyDocumentLocale(current());
  return loadDictionary(current());
}

/**
 * Switch the active language, persisting it and updating <html lang>.
 *
 * Resolves when the new dictionary has loaded. The switch itself is immediate;
 * anything rendered before the chunk arrives shows English and re-renders.
 */
export function setLocale(l: Locale): Promise<void> {
  if (!VALID.includes(l) || l === current()) return Promise.resolve();
  setCurrent(l);
  try {
    localStorage.setItem('lang', l);
  } catch {
    /* ignore */
  }
  applyDocumentLocale(l);
  return loadDictionary(l);
}

function resolve(dict: StringTree, path: string): string {
  let node: unknown = dict;
  for (const part of path.split('.')) {
    if (node && typeof node === 'object' && part in (node as StringTree)) {
      node = (node as StringTree)[part];
    } else {
      return path;
    }
  }
  return typeof node === 'string' ? node : path;
}

function interpolate(template: string, params?: Record<string, string | number>): string {
  if (!params) return template;
  return template.replace(/\{(\w+)\}/g, (_, k) =>
    params[k] !== undefined ? String(params[k]) : `{${k}}`,
  );
}

/**
 * Translate a dotted key (e.g. `nav.library`) using the active locale, interpolating
 * `{name}` placeholders from `params`. Reactive: reading it in a tracking scope
 * re-runs when the locale changes. Falls back to the key itself if missing.
 */
export function t(key: string, params?: Record<string, string | number>): string {
  const dict = dictionaries()[current()] ?? dictionaries().en ?? shellEn;
  return interpolate(resolve(dict, key), params);
}

/**
 * The English wording of a key, whatever the active locale. Search uses it so
 * the technical terms people carry across languages ("password", "dark mode")
 * still find their setting. English ships in the entry chunk, so this is free.
 */
export function tEn(key: string, params?: Record<string, string | number>): string {
  return interpolate(resolve(dictionaries().en ?? shellEn, key), params);
}
