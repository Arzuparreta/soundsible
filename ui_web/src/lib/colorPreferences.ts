import { resolveAccentSource } from '../boot/appearancePolicy.js';
import { createSignal } from 'solid-js';
import { CUSTOM_COLORS_KEY, deriveCustomColors, parseCustomColors, readCustomColors,
  readSavedCustomColors, stampCustomColors } from '../boot/customColors.js';
import { COLOR_MODE_QUERY, CUSTOM_SCHEME_KEY, customColorMode, readCustomScheme,
  resolveColorMode, selectedColorMode } from '../boot/colorMode.js';
import { isTheme, loadTheme, THEME_COLORS, type ColorMode, type ResolvedTheme, type Theme } from '../boot/themes';

export type CustomColors = NonNullable<ReturnType<typeof parseCustomColors>>;
export type DesktopVariants = Record<ResolvedTheme, Record<string, string>>;
export type AccentSource = 'artwork' | 'fixed';
export const ACCENT_SOURCE_KEY = 'soundsible:accent-source';

function readAccentSource(): AccentSource | undefined {
  try {
    const value = localStorage.getItem(ACCENT_SOURCE_KEY);
    if (value === 'fixed' || value === 'artwork') return value;
  } catch { /* Storage is optional. */ }
}

const [preferredAccent, setPreferredAccent] = createSignal(readAccentSource());
const [customScheme, setCustomScheme] = createSignal(readCustomScheme());
export const effectiveAccentSource = (theme: Theme): AccentSource =>
  resolveAccentSource(preferredAccent(), theme === 'custom');

const [staticAppearance, setStaticAppearance] = createSignal<{ scheme: ResolvedTheme; color: string }>();
export { staticAppearance };

export function saveAccentSource(source: AccentSource): void {
  setPreferredAccent(source);
  try { localStorage.setItem(ACCENT_SOURCE_KEY, source); } catch { /* Session preference. */ }
}

export function saveCustomScheme(scheme: ColorMode): void {
  setCustomScheme(scheme);
  try { localStorage.setItem(CUSTOM_SCHEME_KEY, scheme); } catch { /* Session preference. */ }
}

export function reloadAppearanceOptions(): void {
  setPreferredAccent(readAccentSource());
  setCustomScheme(readCustomScheme());
}

export function effectiveCustomScheme(): ColorMode | undefined {
  return customScheme() ?? customColorMode(undefined, Boolean(readSavedCustomColors()));
}

export function appearanceMode(theme: Theme): ColorMode | undefined {
  return selectedColorMode(theme, effectiveCustomScheme());
}

export function resolveAppearance(theme: Theme, seeds: CustomColors) {
  const mode = appearanceMode(theme);
  const preference = resolveColorMode(mode);
  const palette = theme === 'custom' ? deriveCustomColors(seeds, preference) : null;
  const scheme = palette?.scheme ?? preference!;
  return { mode, palette, scheme, color: palette?.tokens['bg-base'] ?? THEME_COLORS[scheme] };
}

export function applyAppearance({ palette, scheme, color }: ReturnType<typeof resolveAppearance>) {
  const root = document.documentElement;
  stampCustomColors(palette);
  if (root.dataset.theme !== scheme) root.dataset.theme = scheme;
  const meta = document.querySelector('meta[name="theme-color"]');
  if (meta?.getAttribute('content') !== color) meta?.setAttribute('content', color);
  const appearance = { scheme, color };
  setStaticAppearance(previous => previous?.scheme === scheme && previous.color === color ? previous : appearance);
  return appearance;
}

export function paintTheme(theme: Theme, colors: CustomColors) {
  return applyAppearance(resolveAppearance(theme, colors));
}

/** The visibility callback recovers OS events missed while a PWA was suspended. */
export function observeSystemColorMode(refresh: () => void): () => void {
  const media = window.matchMedia?.(COLOR_MODE_QUERY);
  const visible = () => { if (document.visibilityState === 'visible') refresh(); };
  if (media?.addEventListener) media.addEventListener('change', refresh);
  else media?.addListener?.(refresh);
  document.addEventListener('visibilitychange', visible);
  return () => {
    if (media?.removeEventListener) media.removeEventListener('change', refresh);
    else media?.removeListener?.(refresh);
    document.removeEventListener('visibilitychange', visible);
  };
}

export function persistTheme(theme: Theme, colors: CustomColors, edited = false): void {
  if (theme === 'custom' && !customScheme() && !readSavedCustomColors()) saveCustomScheme('system');
  try {
    if (theme === 'custom' || edited) localStorage.setItem(CUSTOM_COLORS_KEY, JSON.stringify(colors));
    localStorage.setItem('theme', theme);
  } catch { /* The setting remains usable for this session. */ }
}

interface Appearance {
  theme: Theme;
  colors: CustomColors;
}

type SetAppearance = (theme: Theme, colors?: CustomColors, persist?: boolean) => void;
interface AppearanceAutomation {
  get(): Appearance;
  set(preference: unknown): Appearance;
}

declare global {
  interface Window { soundsibleAppearance?: AppearanceAutomation }
}

/** Device-local automation, with the same validation and live apply path as Settings. */
export function installAppearanceAutomation(read: () => Appearance, apply: SetAppearance): () => void {
  const get = () => {
    const { theme, colors } = read();
    return { theme, colors: { ...colors } };
  };
  const api: AppearanceAutomation = {
    get,
    set(preference) {
      const { theme, colors } = (preference ?? {}) as Partial<Appearance>;
      const seeds = colors === undefined ? undefined : parseCustomColors(colors);
      if (!isTheme(theme) || seeds === null) {
        throw new TypeError('Expected a theme and an optional pair of hex colors.');
      }
      apply(theme, seeds);
      return get();
    },
  };
  window.soundsibleAppearance = api;
  const sync = (event: StorageEvent) => {
    if (event.storageArea !== localStorage) return;
    if (event.key === ACCENT_SOURCE_KEY || event.key === null) setPreferredAccent(readAccentSource());
    const previousScheme = customScheme();
    if (event.key === CUSTOM_SCHEME_KEY || event.key === null) setCustomScheme(readCustomScheme());
    if (event.key !== null && event.key !== 'theme' && event.key !== CUSTOM_COLORS_KEY && event.key !== CUSTOM_SCHEME_KEY) return;
    const theme = loadTheme();
    const colors = readCustomColors();
    const current = read();
    if ((theme === 'custom' && previousScheme !== customScheme()) || theme !== current.theme || colors.canvas !== current.colors.canvas || colors.accent !== current.colors.accent) {
      apply(theme, colors, false);
    }
  };
  window.addEventListener('storage', sync);
  return () => {
    if (window.soundsibleAppearance === api) delete window.soundsibleAppearance;
    window.removeEventListener('storage', sync);
  };
}
