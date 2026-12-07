import { createResource } from 'solid-js';
import type { SectionCatalog, SettingCapabilities } from '../lib/settingsCatalog';
import { accessibleSections, type SettingsGroupSpec } from '../lib/settingsIndex';
import { associationUrl } from '../lib/trackShare';
import { t } from '../lib/i18n';
import { isAdmin } from '../lib/session';
import { hasPlayerFeature } from '../lib/playerPlatform';
import {
  CommonVolumeLevelingRow,
  commonSection,
  commonSettingsCatalog,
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
      toast.error(ct('app.actionFailed'));
    }
  };

  const toggleTraces = async () => {
    const next = !developerTracesEnabled();
    setDeveloperTracesEnabled(next);
    try {
      await classicApi.updatePreferences({ developer_traces: next });
    } catch {
      setDeveloperTracesEnabled(!next);
      toast.error(ct('app.actionFailed'));
    }
  };

  return (
    <div data-loaded={prefs.loading ? undefined : '1'}>
      <SettingsGroup>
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

      <SettingsGroup label={t('settings.playback')}>
        <CommonVolumeLevelingRow />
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
      { id: 'volume-leveling', label: 'settings.volumeLeveling', hint: 'settings.note.volumeLeveling', aliases: ['settings.volumeLevelingSearch'] },
      { id: 'classic-traces', label: 'classic.settings.tracesLabel', hint: 'classic.settings.tracesHint' },
    ],
  },
  import: {
    title: 'classic.settings.importTitle',
    blurb: 'classic.settings.importBlurb',
    settings: [],
  },
  ...commonSettingsCatalog(['appearance', 'accessibility', 'downloads', 'devices', 'about', 'account', 'users']),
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
  commonSection('appearance'),
  commonSection('accessibility'),
  commonSection('downloads'),
  commonSection('devices'),
  commonSection('about'),
  commonSection('account'),
  commonSection('users'),
];

const CLASSIC_GROUPS: SettingsGroupSpec[] = [
  { label: () => t('settings.group.preferences'), ids: ['classic', 'import', 'appearance', 'accessibility'] },
  { label: () => t('settings.group.system'), ids: ['downloads', 'devices', 'about'] },
  { label: () => t('settings.group.you'), ids: ['account', 'users'] },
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
