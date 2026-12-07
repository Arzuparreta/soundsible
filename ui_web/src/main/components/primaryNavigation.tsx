import { t } from '../../lib/i18n';
import { DownloadIcon, HomeIcon, menuIcons, NavigationSearchIcon } from '../../design/icons';
import {
  configureNavigation,
  isEntityPath as navIsEntityPath,
  primaryDestination as navPrimaryDestination,
  type NavigationConfig,
  type NavigationGroup,
  type PrimaryNavItem,
} from '../../lib/navigation';

export type { NavigationConfig, NavigationGroup, PrimaryNavItem };

/** Canonical destinations and icons; desktop and mobile choose their own grouping. */
export const primaryNavigation: PrimaryNavItem[] = [
  {
    href: '/', label: () => t('nav.home'), end: true,
    icon: HomeIcon,
  },
  {
    href: '/search',
    label: () => t('nav.search'),
    icon: NavigationSearchIcon,
  },
  {
    href: '/live',
    label: () => t('nav.live'),
    icon: () => (
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d="M8.5 8.5a5 5 0 017 7M5.7 5.7a9 9 0 0112.6 12.6" />
        <circle cx="12" cy="12" r="2" />
      </svg>
    ),
  },
  {
    href: '/playlists',
    label: () => t('nav.playlists'),
    icon: () => (
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d="M9 6h11M9 12h11M9 18h7M5 6v.01M5 12v.01M5 18v.01" />
      </svg>
    ),
  },
  {
    href: '/settings',
    label: () => t('nav.settings'),
    icon: () => (
      <svg
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="2"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
      >
        <path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z" />
        <circle cx="12" cy="12" r="3" />
      </svg>
    ),
  },
];

/** Library destinations reused by the desktop rail and mobile menus. */
export const libraryShortcuts: PrimaryNavItem[] = [
  {
    href: '/podcasts',
    label: () => t('nav.podcasts'),
    icon: () => (
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <circle cx="12" cy="11" r="1.2" />
        <path d="M17.5 17.5a7.8 7.8 0 1 0-11 0M15.2 14.8a4.6 4.6 0 1 0-6.4 0M12 14.5V21" />
      </svg>
    ),
  },
  {
    href: '/favourites',
    label: () => t('nav.favourites'),
    icon: () => (
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d="M12 21s-7-4.35-9.5-8.5C.9 9.6 2.2 6 5.5 6 7.6 6 9 7.5 12 10c3-2.5 4.4-4 6.5-4 3.3 0 4.6 3.6 3 6.5C19 16.65 12 21 12 21z" />
      </svg>
    ),
  },
  {
    href: '/downloads',
    label: () => t('nav.downloads'),
    icon: () => <DownloadIcon />,
  },
];

/** Direct collection destinations are also selectable in the bottom bar. */
export const libraryViews: PrimaryNavItem[] = [
  { href: '/songs', label: () => t('library.songs'), icon: () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 18V5l11-2v13M9 8l11-2"/><ellipse cx="6" cy="18" rx="3" ry="2"/><ellipse cx="17" cy="16" rx="3" ry="2"/></svg> },
  { href: '/albums', label: () => t('library.albums'), icon: menuIcons.album },
  { href: '/artists', label: () => t('library.artists'), icon: menuIcons.artist },
  { href: '/bookmarks', label: () => t('savedEntities.title'), icon: menuIcons.bookmark },
];
export const navigationItems = [...primaryNavigation, ...libraryShortcuts, ...libraryViews];
export const defaultBottomNavigation = ['/', '/favourites', '/search', '/settings'];

export const soundsibleLegacyDestinations: Readonly<Record<string, string>> = {
  '/library': '/',
  '/library?view=songs': '/songs',
  '/library?view=albums': '/albums',
  '/library?view=artists': '/artists',
  '/?saved=bookmarks': '/bookmarks',
  '/?saved=albums': '/bookmarks',
  '/?saved=artists': '/bookmarks',
};

export function isEntityPath(path: string): boolean {
  return /^\/(album|artist)\//.test(path);
}

/**
 * Top-level navigation destination that owns `path`, or `''` for neutral
 * entity pages (`/album/...`, `/artist/...`) that belong to no section.
 */
export function primaryDestination(path: string): string {
  configureSoundsibleNavigation();
  return navPrimaryDestination(path);
}

export const navigationGroups: NavigationGroup[] = [
  { id: 'primary', label: () => t('nav.mobile'), showHeading: false, hrefs: ['/', '/search', '/podcasts', '/live'] },
  {
    id: 'collection',
    label: () => t('nav.collection'),
    showHeading: true,
    secondary: true,
    hrefs: ['/songs', '/albums', '/artists', '/playlists', '/favourites'],
  },
  { id: 'utilities', label: () => t('nav.application'), showHeading: false, secondary: true, footer: true, hrefs: ['/downloads', '/settings'] },
];

export const soundsibleNavigationConfig: NavigationConfig = {
  items: navigationItems,
  groups: navigationGroups,
  defaultBottom: defaultBottomNavigation,
  legacyDestinations: soundsibleLegacyDestinations,
  isEntityPath,
  bottomStorageKey: 'navigation:bottom',
};

export function configureSoundsibleNavigation(): void {
  void navIsEntityPath;
  configureNavigation(soundsibleNavigationConfig);
}

configureSoundsibleNavigation();
