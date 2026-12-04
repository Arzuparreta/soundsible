// @ts-check
// Shared by the first-paint script and the running player.
export const COLOR_SCHEMES = /** @type {const} */ (['dark', 'light']);
export const COLOR_MODES = /** @type {const} */ (['system', ...COLOR_SCHEMES]);
export const COLOR_MODE_QUERY = '(prefers-color-scheme: dark)';
export const CUSTOM_SCHEME_KEY = 'soundsible:custom-scheme';

/** @typedef {typeof COLOR_MODES[number]} ColorMode */

/** @returns {ColorMode | undefined} */
export function readCustomScheme() {
  try {
    const value = /** @type {ColorMode} */ (localStorage.getItem(CUSTOM_SCHEME_KEY));
    return COLOR_MODES.includes(value) ? value : undefined;
  } catch { return undefined; }
}

/** @param {ColorMode | undefined} mode @param {boolean} hasSavedColors */
export function customColorMode(mode, hasSavedColors) {
  return mode ?? (hasSavedColors ? undefined : 'system');
}

/** @param {ColorMode | 'custom'} theme @param {ColorMode | undefined} custom */
export function selectedColorMode(theme, custom) {
  return theme === 'custom' ? custom : theme;
}

export function systemPrefersDark() {
  return window.matchMedia?.(COLOR_MODE_QUERY)?.matches ?? true;
}

/** @param {ColorMode | undefined} mode */
export function resolveColorMode(mode) {
  return mode === 'system' ? (systemPrefersDark() ? 'dark' : 'light') : mode;
}
