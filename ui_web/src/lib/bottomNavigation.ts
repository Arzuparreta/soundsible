import { createSignal } from 'solid-js';
import { defaultBottomNavigation, navigationConfig, navigationItems, onNavigationConfigured } from './navigation';

const DEFAULT_KEY = 'navigation:bottom';

function storageKey(): string {
  return navigationConfig().bottomStorageKey ?? DEFAULT_KEY;
}

export function resolveBottomNavigation(value: unknown): string[] {
  const defaults = [...defaultBottomNavigation()];
  const items = navigationItems();
  const legacy = navigationConfig().legacyDestinations ?? {};
  if (items.length === 0) return defaults;
  if (!Array.isArray(value) || new Set(value).size !== value.length) return defaults;
  const normalized: string[] = [];
  for (const entry of value) {
    if (typeof entry !== 'string') return defaults;
    const href = legacy[entry] ?? entry;
    if (normalized.includes(href)) {
      if (entry in legacy) continue;
      return defaults;
    }
    normalized.push(href);
  }
  if (
    normalized.length < 3 ||
    normalized.length > 5 ||
    !normalized.every((href) => items.some((item) => item.href === href))
  ) {
    return defaults;
  }
  return normalized;
}

function load(): string[] {
  if (navigationItems().length === 0) return [...defaultBottomNavigation()];
  try {
    return resolveBottomNavigation(JSON.parse(localStorage.getItem(storageKey()) ?? 'null'));
  } catch {
    return [...defaultBottomNavigation()];
  }
}

export const [bottomNavigation, updateBottomNavigation] = createSignal(load());

onNavigationConfigured(() => {
  updateBottomNavigation(load());
});

export function setBottomNavigation(value: string[]): void {
  const next = resolveBottomNavigation(value);
  updateBottomNavigation(next);
  try {
    localStorage.setItem(storageKey(), JSON.stringify(next));
  } catch {
    /* Session preference still applies. */
  }
}
