import { ArtistIcon, HomeIcon, NavigationSearchIcon, NavigationSettingsIcon, PlaylistIcon } from '../design/icons';
import { t } from '../lib/i18n';
import {
  configureNavigation,
  type NavigationConfig,
  type NavigationGroup,
  type PrimaryNavItem,
} from '../lib/navigation';
import { ct } from './i18n';

export const classicPrimaryNavigation: PrimaryNavItem[] = [
  {
    href: '/',
    label: () => t('nav.home'),
    end: true,
    icon: HomeIcon,
  },
  {
    href: '/composers',
    label: () => ct('nav.composers'),
    icon: () => <ArtistIcon />,
  },
  {
    href: '/search',
    label: () => ct('nav.search'),
    icon: NavigationSearchIcon,
  },
  {
    href: '/library',
    label: () => t('nav.library'),
    icon: () => <PlaylistIcon />,
  },
  {
    href: '/settings',
    label: () => t('nav.settings'),
    icon: NavigationSettingsIcon,
  },
];

export const classicNavigationGroups: NavigationGroup[] = [
  {
    id: 'browse',
    label: () => t('nav.application'),
    showHeading: false,
    hrefs: ['/', '/composers', '/search'],
  },
  {
    id: 'library',
    label: () => t('nav.library'),
    showHeading: false,
    hrefs: ['/library'],
  },
  {
    id: 'footer',
    label: () => t('nav.settings'),
    showHeading: false,
    footer: true,
    hrefs: ['/settings'],
  },
];

export const classicNavigationConfig: NavigationConfig = {
  items: classicPrimaryNavigation,
  groups: classicNavigationGroups,
  defaultBottom: ['/', '/composers', '/search', '/library', '/settings'],
  bottomStorageKey: 'classic:bottomNav',
  isEntityPath: (path) => /^\/(?:composer|work|recording|performer|playlist)\//.test(path),
};

export function configureClassicNavigation(): void {
  configureNavigation(classicNavigationConfig);
}
