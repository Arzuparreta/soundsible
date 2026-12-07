import { createResource } from 'solid-js';
import { actions, state } from '../stores';
import { SETTINGS_CATALOG, type SectionCatalog, type SettingCapabilities } from '../lib/settingsCatalog';
import { accessibleSections, type SettingsGroupSpec } from '../lib/settingsIndex';
import { associationUrl } from '../lib/trackShare';
import { t } from '../lib/i18n';
import { isAdmin } from '../lib/session';
import { hasPlayerFeature } from '../lib/playerPlatform';
import {
  CommonAboutSection,
  CommonAccessibilitySection,
  CommonAccountSection,
  CommonAppearanceSection,
  CommonDevicesSection,
  CommonDownloadsSection,
  UsersPanel,
  settingsIcon,
  type SettingsSection,
} from '../shell/commonSettings';
import { ActionRow, SegmentedRow, SettingsGroup, SwitchRow } from '../shell/SettingsRows';
import type { ShellSettingsConfig } from '../shell/productConfig';
import { toast } from '../lib/toast';
import {
  classicApi,
  developerTracesEnabled,
  preferOriginalTitles,
  setDeveloperTracesEnabled,
  setPreferOriginalTitles,
} from './api';
import { ct } from './i18n';
import { SoundsibleImportPanel } from './SoundsibleImportPanel';
import { openTraceInspector } from './TraceInspector';

const svg = settingsIcon;

function ClassicCatalogueSection() {
  const [prefs] = createResource(async () => {
    try {
      const loaded = await classicApi.preferences();
      setPreferOriginalTitles(loaded.title_language_mode === 'original');
      setDeveloperTracesEnabled(Boolean(loaded.developer_traces));
      return loaded;
    } catch {
      return null;
    }
  });

  const setTitleMode = async (mode: 'app' | 'original') => {
    const prev = preferOriginalTitles();
    setPreferOriginalTitles(mode === 'original');
    try {
      await classicApi.updatePreferences({ title_language_mode: mode });
    } catch {
      setPreferOriginalTitles(prev);
      toast.error(ct('app.errorLoad'));
    }
  };

  const toggleTraces = async () => {
    const next = !developerTracesEnabled();
    setDeveloperTracesEnabled(next);
    try {
      await classicApi.updatePreferences({ developer_traces: next });
    } catch {
      setDeveloperTracesEnabled(!next);
      toast.error(ct('app.errorLoad'));
    }
  };

  const toggleLoudness = async () => {
    await actions.setVolumeLeveling(!state.playback.volumeLeveling);
  };

  return (
    <div data-loaded={prefs.loading ? undefined : '1'}>
      <SettingsGroup label={ct('settings.catalogueGroup')}>
        <SegmentedRow<'app' | 'original'>
          label={ct('settings.titleLanguageLabel')}
          hint={ct('settings.titleLanguageHint')}
          value={preferOriginalTitles() ? 'original' : 'app'}
          options={[
            { value: 'app', label: ct('settings.titleLanguageApp') },
            { value: 'original', label: ct('settings.titleLanguageOriginal') },
          ]}
          onChange={(mode) => void setTitleMode(mode)}
        />
      </SettingsGroup>

      <SettingsGroup label={ct('settings.playbackGroup')}>
        <SwitchRow
          label={ct('settings.loudnessLabel')}
          hint={ct('settings.loudnessHint')}
          checked={state.playback.volumeLeveling}
          onChange={() => void toggleLoudness()}
        />
      </SettingsGroup>

      <SettingsGroup label={ct('settings.diagnosticsGroup')}>
        <SwitchRow
          label={ct('settings.tracesLabel')}
          hint={ct('settings.tracesHint')}
          checked={developerTracesEnabled()}
          onChange={() => void toggleTraces()}
        />
        <ActionRow
          label={ct('settings.tracesOpen')}
          onClick={() => openTraceInspector()}
        />
      </SettingsGroup>
    </div>
  );
}

function ClassicImportSection() {
  return <SoundsibleImportPanel />;
}

export const CLASSIC_SETTINGS_CATALOG: Record<string, SectionCatalog> = {
  classic: {
    title: 'classic.settings.catalogueGroup',
    blurb: 'classic.settings.catalogueBlurb',
    settings: [
      { id: 'classic-titles', label: 'classic.settings.titleLanguageLabel', hint: 'classic.settings.titleLanguageHint' },
      { id: 'classic-loudness', label: 'classic.settings.loudnessLabel', hint: 'classic.settings.loudnessHint' },
      { id: 'classic-traces', label: 'classic.settings.tracesLabel', hint: 'classic.settings.tracesHint' },
    ],
  },
  import: {
    title: 'classic.settings.importTitle',
    blurb: 'classic.settings.importBlurb',
    settings: [],
  },
  appearance: SETTINGS_CATALOG.appearance,
  accessibility: SETTINGS_CATALOG.accessibility,
  downloads: SETTINGS_CATALOG.downloads,
  devices: SETTINGS_CATALOG.devices,
  about: SETTINGS_CATALOG.about,
  account: SETTINGS_CATALOG.account,
  users: SETTINGS_CATALOG.users,
};

const CLASSIC_SECTIONS: SettingsSection[] = [
  {
    id: 'classic',
    title: () => ct('settings.catalogueGroup'),
    blurb: () => ct('settings.catalogueBlurb'),
    tone: 'accent',
    icon: () =>
      svg(
        <>
          <path d="M9 18V5l12-2v13" />
          <circle cx="6" cy="18" r="3" />
          <circle cx="18" cy="16" r="3" />
        </>,
      ),
    content: () => <ClassicCatalogueSection />,
  },
  {
    id: 'import',
    title: () => ct('settings.importTitle'),
    blurb: () => ct('settings.importBlurb'),
    tone: 'info',
    icon: () =>
      svg(
        <>
          <path d="M12 3v12M7 10l5 5 5-5M5 20h14" />
        </>,
      ),
    content: () => <ClassicImportSection />,
  },
  {
    id: 'appearance',
    title: () => t(SETTINGS_CATALOG.appearance.title),
    blurb: () => t(SETTINGS_CATALOG.appearance.blurb),
    tone: 'info',
    icon: () =>
      svg(
        <>
          <circle cx="12" cy="12" r="4" />
          <path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M4.93 19.07l1.41-1.41M17.66 6.34l1.41-1.41" />
        </>,
      ),
    content: () => <CommonAppearanceSection />,
  },
  {
    id: 'accessibility',
    title: () => t(SETTINGS_CATALOG.accessibility.title),
    blurb: () => t(SETTINGS_CATALOG.accessibility.blurb),
    tone: 'accent',
    icon: () =>
      svg(
        <>
          <circle cx="12" cy="5" r="2" />
          <path d="M5 9h14M12 9v6l-3 5M12 15l3 5" />
        </>,
      ),
    content: () => <CommonAccessibilitySection />,
  },
  {
    id: 'downloads',
    title: () => t(SETTINGS_CATALOG.downloads.title),
    blurb: () => t(SETTINGS_CATALOG.downloads.blurb),
    tone: 'success',
    adminOnly: true,
    icon: () =>
      svg(
        <>
          <path d="M12 3v12M7 10l5 5 5-5M4 19h16" />
        </>,
      ),
    content: () => <CommonDownloadsSection />,
  },
  {
    id: 'devices',
    title: () => t(SETTINGS_CATALOG.devices.title),
    blurb: () => t(SETTINGS_CATALOG.devices.blurb),
    tone: 'info',
    icon: () =>
      svg(
        <>
          <rect x="3" y="4" width="18" height="12" rx="2" />
          <path d="M8 20h8M12 16v4" />
        </>,
      ),
    content: () => <CommonDevicesSection />,
  },
  {
    id: 'about',
    title: () => t(SETTINGS_CATALOG.about.title),
    blurb: () => t(SETTINGS_CATALOG.about.blurb),
    tone: 'neutral',
    icon: () =>
      svg(
        <>
          <circle cx="12" cy="12" r="9" />
          <path d="M12 11v5M12 8v.01" />
        </>,
      ),
    content: () => <CommonAboutSection />,
  },
  {
    id: 'account',
    title: () => t(SETTINGS_CATALOG.account.title),
    blurb: () => t(SETTINGS_CATALOG.account.blurb),
    tone: 'accent',
    icon: () =>
      svg(
        <>
          <circle cx="12" cy="8" r="3.5" />
          <path d="M5 20a7 7 0 0 1 14 0" />
        </>,
      ),
    content: () => <CommonAccountSection />,
  },
  {
    id: 'users',
    title: () => t(SETTINGS_CATALOG.users.title),
    blurb: () => t(SETTINGS_CATALOG.users.blurb),
    tone: 'info',
    adminOnly: true,
    icon: () =>
      svg(
        <>
          <path d="M16 19v-1a4 4 0 00-4-4H7a4 4 0 00-4 4v1" />
          <circle cx="9.5" cy="7" r="3" />
          <path d="M21 19v-1a4 4 0 00-3-3.87M16.5 4.13a4 4 0 010 7.75" />
        </>,
      ),
    content: () => <UsersPanel />,
  },
];

const CLASSIC_GROUPS: SettingsGroupSpec[] = [
  { label: () => ct('settings.catalogueGroup'), ids: ['classic', 'import', 'appearance', 'accessibility'] },
  { label: () => ct('settings.componentsGroup'), ids: ['downloads', 'devices', 'about'] },
  { label: () => ct('settings.accountGroup'), ids: ['account', 'users'] },
];

export function classicVisibleSections(): SettingsSection[] {
  return accessibleSections(CLASSIC_SECTIONS, isAdmin());
}

export function classicSettingsCapabilities(): SettingCapabilities {
  return {
    admin: isAdmin(),
    sharedLinks: associationUrl() != null,
    station: hasPlayerFeature('stationCatalog'),
  };
}

export const classicSettingsConfig: ShellSettingsConfig = {
  sections: classicVisibleSections,
  groups: () => CLASSIC_GROUPS,
  catalog: CLASSIC_SETTINGS_CATALOG,
  capabilities: classicSettingsCapabilities,
};
