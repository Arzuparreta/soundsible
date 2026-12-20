import { createSignal, Show, type JSX } from 'solid-js';
import { actions, state } from '../stores';
import { api } from '../lib/api';
import { copyText } from '../lib/clipboard';
import { confirmDialog } from '../lib/confirm';
import { t } from '../lib/i18n';
import { playerPlatform } from '../lib/playerPlatform';
import { promptDialog } from '../lib/prompt';
import { searchHistoryEnabled, setSearchHistoryEnabled } from '../lib/searchHistory';
import { changePassword, isAdmin, logout, updateProfile, user } from '../lib/session';
import { toast } from '../lib/toast';
import { associationUrl } from '../lib/trackShare';
import { AboutSettingsView } from './AboutSettingsView';
import { AccountSettingsView } from './AccountSettingsView';
import { AppearanceSettingsView } from './AppearanceSettingsView';
import { ComponentsNotice } from './ComponentsNotice';
import { openConnect } from './DeviceSheet';
import { DisplayPreferences } from './DisplayPreferences';
import { DownloadsSettingsView, type DownloadQuality } from './DownloadsSettingsView';
import { HapticSettingsView } from './HapticSettingsView';
import { PairedDevicesPanel } from './PairDevice';
import { passwordDialog } from './passwordDialog';
import { ScrobblingPanel } from './ScrobblingPanel';
import { SettingsLoad } from './SettingsLoad';
import { ActionRow, InputRow, MonoValue, SettingsGroup, SwitchRow } from './SettingsRows';
import { UpdateNotice } from './UpdateNotice';
import { UsersPanel } from './UsersPanel';
import { SETTINGS_CATALOG, type SectionCatalog } from '../lib/settingsCatalog';
import { useProductConfig, type ShellSettingsSection } from './productConfig';

export type { ShellSettingsSection as SettingsSection };

export const settingsIcon = (path: JSX.Element) => (
  <svg
    viewBox="0 0 24 24"
    fill="none"
    stroke="currentColor"
    stroke-width="1.8"
    stroke-linecap="round"
    stroke-linejoin="round"
    aria-hidden="true"
  >
    {path}
  </svg>
);

export function CommonAccountSection() {
  const editName = async () => {
    const me = user();
    if (!me) return;
    const name = await promptDialog({
      title: t('account.changeName'),
      inputLabel: t('account.name'),
      initial: me.display_name,
      confirmLabel: t('common.save'),
    });
    if (!name || name.trim() === me.display_name) return;
    try {
      await updateProfile({ display_name: name.trim() });
      toast.success(t('account.nameChanged'));
    } catch {
      toast.error(t('account.nameFailed'));
    }
  };

  const editUsername = async () => {
    const me = user();
    if (!me) return;
    const name = await promptDialog({
      title: t('account.changeUsername'),
      message: t('account.usernameHint'),
      inputLabel: t('account.username'),
      initial: me.username,
      confirmLabel: t('common.save'),
    });
    if (!name || name.trim() === me.username) return;
    try {
      await updateProfile({ username: name.trim() });
      toast.success(t('account.usernameChanged'));
    } catch {
      toast.error(t('account.usernameFailed'));
    }
  };

  const updatePassword = async () => {
    const me = user();
    if (!me) return;
    const current = me.has_password
      ? await promptDialog({
          title: t('account.changePassword'),
          inputLabel: t('account.currentPassword'),
          confirmLabel: t('common.continue'),
        })
      : '';
    if (current === null) return;
    const next = await passwordDialog({
      title: t('account.changePassword'),
      message: t('account.passwordHint'),
      confirmLabel: t('common.save'),
    });
    if (!next) return;
    try {
      await changePassword(current ?? '', next);
      toast.success(t('account.passwordChanged'));
    } catch {
      toast.error(t('account.passwordFailedHint'));
    }
  };

  const signOut = async () => {
    const ok = await confirmDialog({
      title: t('account.signOut'),
      message: t('account.signOutConfirm'),
      confirmLabel: t('account.signOut'),
    });
    if (ok) await logout();
  };

  return (
    <>
      <AccountSettingsView
        user={user()}
        historyEnabled={searchHistoryEnabled()}
        onName={() => void editName()}
        onUsername={() => void editUsername()}
        onPassword={() => void updatePassword()}
        onLogout={() => void signOut()}
        onHistoryChange={() => setSearchHistoryEnabled(!searchHistoryEnabled())}
      />
      <Show when={playerPlatform()}>
        {(native) => (
          <SettingsGroup>
            <ActionRow
              label={t('android.changeServer')}
              hint={native().origin()}
              onClick={async () => {
                if (
                  await confirmDialog({
                    title: t('android.changeServer'),
                    message: t('account.signOutConfirm'),
                    confirmLabel: t('common.continue'),
                  })
                ) {
                  native().changeServer?.();
                }
              }}
            />
          </SettingsGroup>
        )}
      </Show>
    </>
  );
}

export function CommonAppearanceSection() {
  return <AppearanceSettingsView theme={state.theme} colors={state.customColors} onTheme={actions.setTheme} />;
}

export function CommonAccessibilitySection(props: { extra?: () => JSX.Element } = {}) {
  return (
    <SettingsGroup>
      <DisplayPreferences />
      <HapticSettingsView enabled={state.haptics} onChange={actions.setHaptics} />
      {props.extra?.()}
    </SettingsGroup>
  );
}

export function CommonDownloadsSection() {
  const [quality, setQuality] = createSignal<DownloadQuality>('high');
  const [autoUpdateYtdlp, setAutoUpdateYtdlp] = createSignal(false);
  const [autoUpdateCurlCffi, setAutoUpdateCurlCffi] = createSignal(false);

  const load = async () => {
    const c = await api.getDownloaderConfig();
    if (c.quality) setQuality(c.quality as DownloadQuality);
    if (typeof c.auto_update_ytdlp === 'boolean') setAutoUpdateYtdlp(c.auto_update_ytdlp);
    if (typeof c.auto_update_curl_cffi === 'boolean') setAutoUpdateCurlCffi(c.auto_update_curl_cffi);
  };

  const changeQuality = async (q: DownloadQuality) => {
    const previous = quality();
    setQuality(q);
    try {
      await api.setDownloaderConfig({ quality: q });
      toast.success(t('settings.toast.qualityUpdated'));
    } catch {
      setQuality(previous);
      toast.error(t('settings.toast.notSaved'));
    }
  };

  const toggleAutoYtdlp = async () => {
    const next = !autoUpdateYtdlp();
    setAutoUpdateYtdlp(next);
    try {
      await api.setDownloaderConfig({ auto_update_ytdlp: next });
    } catch {
      setAutoUpdateYtdlp(!next);
      toast.error(t('settings.toast.notSaved'));
    }
  };

  const toggleAutoCurlCffi = async () => {
    const next = !autoUpdateCurlCffi();
    setAutoUpdateCurlCffi(next);
    try {
      await api.setDownloaderConfig({ auto_update_curl_cffi: next });
    } catch {
      setAutoUpdateCurlCffi(!next);
      toast.error(t('settings.toast.notSaved'));
    }
  };

  return (
    <SettingsLoad load={load}>
      <DownloadsSettingsView
        quality={quality()}
        autoUpdateYtdlp={autoUpdateYtdlp()}
        autoUpdateCurlCffi={autoUpdateCurlCffi()}
        onQuality={changeQuality}
        onToggleYtdlp={toggleAutoYtdlp}
        onToggleCurlCffi={toggleAutoCurlCffi}
      />
    </SettingsLoad>
  );
}

export function CommonDevicesSection(props: { extraGroups?: () => JSX.Element } = {}) {
  const sharedLinks = associationUrl();
  return (
    <>
      <SettingsGroup label={t('settings.group.thisDevice')}>
        <InputRow
          anchor="device-name"
          label={t('settings.deviceName')}
          hint={t('settings.note.device')}
          value={state.device.device_name}
          onInput={(value) => actions.setDeviceName(value)}
        />
        <ActionRow label={t('deviceSheet.managePlayback')} onClick={openConnect} />
        <Show when={playerPlatform()}>
          {(native) => (
            <>
              <ActionRow label={t('android.offlineManage')} onClick={() => native().openOffline?.()} />
              <Show when={native().autoOffline}>
                <SwitchRow
                  label={t('android.offlineAutoDownload')}
                  hint={t('android.offlineAutoDownloadHint')}
                  checked={native().autoOffline!()}
                  onChange={() => void native().setAutoOffline?.(!native().autoOffline!())}
                />
              </Show>
            </>
          )}
        </Show>
        <Show when={sharedLinks}>
          <ActionRow
            anchor="shared-links"
            label={t('settings.openSharedLinks')}
            hint={t('settings.sharedLinks')}
            onClick={() => window.location.assign(sharedLinks!)}
          />
        </Show>
      </SettingsGroup>

      {props.extraGroups?.()}

      <SettingsGroup anchor="paired-devices" label={t('settings.pairedDevices')} note={t('settings.pairNote')}>
        <PairedDevicesPanel />
      </SettingsGroup>
    </>
  );
}

export function CommonVolumeLevelingRow(props: {
  checked?: boolean;
  onChange?: () => void;
} = {}) {
  return (
    <SwitchRow
      anchor="volume-leveling"
      label={t('settings.volumeLeveling')}
      hint={t('settings.note.volumeLeveling')}
      checked={props.checked ?? state.playback.volumeLeveling}
      onChange={props.onChange ?? (() => void actions.setVolumeLeveling(!state.playback.volumeLeveling))}
    />
  );
}

export function CommonAboutSection(props: { extraRows?: () => JSX.Element } = {}) {
  const config = useProductConfig();
  return (
    <Show
      when={playerPlatform()}
      fallback={
        <>
          <AboutSettingsView
            online={state.online}
            brandLabel={config.brand.name()}
            version={<MonoValue>{t('settings.version')}</MonoValue>}
          >
            {props.extraRows?.()}
          </AboutSettingsView>
          <UpdateNotice admin={isAdmin()} />
          <Show when={config.componentsNotice}>
            {notice => (
              <ComponentsNotice
                admin={isAdmin()}
                crossLink={{
                  key: notice().crossLinkKey,
                  labelKey: notice().crossLinkKey === 'main'
                    ? 'components.openMain'
                    : 'components.openClassic',
                }}
              />
            )}
          </Show>
        </>
      }
    >
      {(native) => native().about()}
    </Show>
  );
}

/* ── Sections every product has ─────────────────────────────────────────
   Defined once: the icon, tone, wording and default content. A product lists
   them with `commonSection(id)` beside its own sections, and passes `content`
   only to add rows of its own around the common ones. */

export type CommonSectionId = 'appearance' | 'accessibility' | 'downloads' | 'devices' | 'scrobbling' | 'about' | 'account' | 'users';

const COMMON_SECTIONS: Record<CommonSectionId, Omit<ShellSettingsSection, 'id' | 'title' | 'blurb'>> = {
  appearance: {
    tone: 'info',
    icon: () => settingsIcon(<><circle cx="12" cy="12" r="9" /><path d="M12 3a9 9 0 0 0 0 18z" fill="currentColor" stroke="none" /></>),
    content: () => <CommonAppearanceSection />,
  },
  accessibility: {
    tone: 'success',
    icon: () => settingsIcon(<><circle cx="12" cy="12" r="9" /><path d="M12 7.5v.01M8.5 10.5h7M12 10.5V16M12 16l-1.8 2.5M12 16l1.8 2.5" /></>),
    content: () => <CommonAccessibilitySection />,
  },
  downloads: {
    tone: 'info',
    adminOnly: true,
    icon: () => settingsIcon(<path d="M12 4v11m0 0l-4-4m4 4l4-4M5 20h14" />),
    content: () => <CommonDownloadsSection />,
  },
  devices: {
    tone: 'neutral',
    icon: () => settingsIcon(<><rect x="3" y="5" width="12" height="9" rx="1.5" /><path d="M2 18h11" /><rect x="16" y="9" width="6" height="11" rx="1.5" /></>),
    content: () => <CommonDevicesSection />,
  },
  scrobbling: {
    tone: 'accent',
    icon: () => settingsIcon(<><path d="M5 19V9M10 19V5M15 19v-7" /><path d="M19 19v-4" /><path d="M17 8.5l2-2 2 2" /></>),
    content: () => <ScrobblingPanel />,
  },
  about: {
    tone: 'neutral',
    icon: () => settingsIcon(<><circle cx="12" cy="12" r="9" /><path d="M12 11v5M12 8v.01" /></>),
    content: () => <CommonAboutSection />,
  },
  account: {
    tone: 'accent',
    icon: () => settingsIcon(<><circle cx="12" cy="8" r="3.5" /><path d="M5 20a7 7 0 0 1 14 0" /></>),
    content: () => <CommonAccountSection />,
  },
  users: {
    tone: 'info',
    adminOnly: true,
    icon: () => settingsIcon(<><path d="M16 19v-1a4 4 0 00-4-4H7a4 4 0 00-4 4v1" /><circle cx="9.5" cy="7" r="3" /><path d="M21 19v-1a4 4 0 00-3-3.87M16.5 4.13a4 4 0 010 7.75" /></>),
    content: () => <UsersPanel />,
  },
};

/** A section both products have, with the product's own `content` when it adds rows. */
export function commonSection<Id extends CommonSectionId>(id: Id, content?: () => JSX.Element): ShellSettingsSection & { id: Id } {
  const entry = SETTINGS_CATALOG[id];
  return { id, title: () => t(entry.title), blurb: () => t(entry.blurb), ...COMMON_SECTIONS[id], ...(content ? { content } : {}) };
}

/** The search catalogue entries of the common sections a product lists. */
export function commonSettingsCatalog(ids: readonly CommonSectionId[]): Record<string, SectionCatalog> {
  return Object.fromEntries(ids.map((id) => [id, SETTINGS_CATALOG[id]]));
}

export { ScrobblingPanel, UsersPanel, copyText, toast };
