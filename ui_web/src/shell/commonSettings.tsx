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
import { ActionRow, InputRow, SettingsGroup, SwitchRow } from './SettingsRows';
import { UpdateNotice } from './UpdateNotice';
import { UsersPanel } from './UsersPanel';
import { useProductConfig, type ShellSettingsSection } from './productConfig';
import styles from './SettingsSections.module.css';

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
          {(native) => <ActionRow label={t('android.offlineManage')} onClick={() => native().openOffline?.()} />}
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
            version={<span class={styles.mono}>{t('settings.version')}</span>}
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

export { ScrobblingPanel, UsersPanel, copyText, toast };
