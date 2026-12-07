import { createSignal, type JSX } from 'solid-js';

export interface PrimaryNavItem {
  href: string;
  label: () => string;
  end?: boolean;
  icon: () => JSX.Element;
}

export interface NavigationGroup {
  id: string;
  label: () => string;
  showHeading: boolean;
  secondary?: boolean;
  footer?: boolean;
  hrefs: readonly string[];
}

export interface NavigationConfig {
  items: readonly PrimaryNavItem[];
  groups: readonly NavigationGroup[];
  defaultBottom: readonly string[];
  legacyDestinations?: Readonly<Record<string, string>>;
  isEntityPath?: (path: string) => boolean;
  bottomStorageKey?: string;
}

const emptyConfig: NavigationConfig = {
  items: [],
  groups: [],
  defaultBottom: ['/'],
};

const [navConfig, setNavConfig] = createSignal<NavigationConfig>(emptyConfig);
const listeners = new Set<(config: NavigationConfig) => void>();

export function configureNavigation(config: NavigationConfig): void {
  setNavConfig(() => config);
  for (const listener of listeners) listener(config);
}

export function onNavigationConfigured(listener: (config: NavigationConfig) => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export function navigationConfig(): NavigationConfig {
  return navConfig();
}

export function navigationItems(): readonly PrimaryNavItem[] {
  return navConfig().items;
}

export function navigationGroups(): readonly NavigationGroup[] {
  return navConfig().groups;
}

export function defaultBottomNavigation(): readonly string[] {
  return navConfig().defaultBottom;
}

export function isEntityPath(path: string): boolean {
  return navConfig().isEntityPath?.(path) ?? false;
}

/** Top-level destination owning `path`, or `''` for neutral entity pages. */
export function primaryDestination(path: string): string {
  if (isEntityPath(path)) return '';
  if (path === '/') return '/';
  return navigationItems().find(
    (item) => item.href !== '/' && (path === item.href || path.startsWith(`${item.href}/`)),
  )?.href ?? path;
}
