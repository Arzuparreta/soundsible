import { ArtistIcon, HomeIcon, NavigationSearchIcon, PlaylistIcon } from '../design/icons';
import { t } from '../lib/i18n';
import {
  configureNavigation,
  type NavigationConfig,
  type NavigationGroup,
  type PrimaryNavItem,
} from '../lib/navigation';
import { ct } from './i18n';

const SettingsIcon = () => (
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
);

export const classicPrimaryNavigation: PrimaryNavItem[] = [
  {
    href: '/',
    label: () => ct('nav.home'),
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
    label: () => ct('nav.library'),
    icon: () => <PlaylistIcon />,
  },
  {
    href: '/settings',
    label: () => ct('nav.settings'),
    icon: SettingsIcon,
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
    label: () => ct('nav.library'),
    showHeading: false,
    hrefs: ['/library'],
  },
  {
    id: 'footer',
    label: () => ct('nav.settings'),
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
  isEntityPath: (path) => /^\/(?:composer|work|recording|performer)\//.test(path),
};

export function configureClassicNavigation(): void {
  configureNavigation(classicNavigationConfig);
}
