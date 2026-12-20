import { For, Show } from 'solid-js';
import { t } from '../../lib/i18n';
import { openOverlay } from '../../lib/overlay';
import type { MenuAction } from '../../design/ActionMenu';
import { Control } from '../../design/Control';
import type { Track } from '../../types/music';
import { ProgressRing } from '../../design/ProgressRing';
import { countedFraction } from '../../lib/downloadProgress';
import styles from './OfflineManager.module.css';
import { acquiredMusic, type OfflineItem, type OfflineState, type OfflineCommand } from './offline';

export function matchesOfflineTrack(candidate: Track, itemTrack: Track): boolean {
  if (itemTrack.id === candidate.id) return true;
  if (candidate.item_id && itemTrack.item_id === candidate.item_id) return true;
  const yt = candidate.youtube_id ?? (candidate.source === 'preview' ? candidate.id : undefined);
  return Boolean(yt && itemTrack.youtube_id === yt);
}

export function trackOfflineState(track: Track, state: OfflineState | null): OfflineItem['state'] | 'none' {
  const items = state?.items ?? [];
  return items.find(item => matchesOfflineTrack(track, item.track))?.state ?? 'none';
}

export function offlineActions(tracks: Track[], state: () => OfflineState | null, execute: (command: OfflineCommand) => Promise<void>, generation: () => number): MenuAction[] {
  const captured = generation();
  const local = acquiredMusic(tracks);
  if (!local.length) return [];
  const items = state()?.items ?? [];
  const matched = (track: Track) => items.find(item => matchesOfflineTrack(track, item.track));
  const existing = local.map(matched).filter((item): item is OfflineItem => item !== undefined);
  const pending = existing.some(item => item.state === 'queued' || item.state === 'downloading');
  const ready = local.every(track => matched(track)?.state === 'ready');
  const run = (command: OfflineCommand) => { if (captured === generation()) void execute(command); };
  return [
    { label: t('android.offlineAvailable'), selected: ready, disabled: ready || pending, onSelect: () => run({ action: 'prepare', tracks: local, playlists: state()?.playlists ?? {} }) },
    ...(existing.length ? [{ label: t(pending ? 'android.offlineCancel' : 'android.offlineRemove'), onSelect: () => run({ action: 'remove', ids: existing.map(item => item.track.id) }) }] : []),
  ];
}
const space = (bytes: number) => `${(bytes / 1024 / 1024).toFixed(1)} MB`;
export function openOfflineManager(state: () => OfflineState | null, execute: (command: OfflineCommand) => Promise<void>) {
  const autoEnabled = () => state()?.autoOffline !== false;
  openOverlay(close => <section class={styles.manager} data-testid="android-offline-manager">
    <h2>{t('android.offlineManage')}</h2><button onClick={() => close()}>{t('common.close')}</button>
    <p>{space(state()?.usedBytes ?? 0)} / {space(state()?.limitBytes ?? 0)}</p>
    <div class={styles.setting}>
      <span>
        <strong>{t('android.offlineAutoDownload')}</strong>
        <small>{t('android.offlineAutoDownloadHint')}</small>
      </span>
      <Control
        role="switch"
        aria-checked={autoEnabled()}
        aria-label={t('android.offlineAutoDownload')}
        class={styles.toggle}
        classList={{ [styles.toggleOn]: autoEnabled() }}
        onClick={() => void execute({ action: 'autoOffline', enabled: !autoEnabled() })}
      >
        <span class={styles.toggleThumb} aria-hidden="true" />
      </Control>
    </div>
    <label>{t('android.offlineSpace')} <select value={state()?.limitBytes} onChange={event => void execute({ action: 'limit', bytes: Number(event.currentTarget.value) })}>
      <For each={[512 * 1024 ** 2, 2 * 1024 ** 3, 8 * 1024 ** 3]}>{bytes => <option value={bytes}>{space(bytes)}</option>}</For>
    </select></label>
    <Show when={state()?.items.length} fallback={<p>{t('android.offlineEmpty')}</p>}>
      <p>{state()?.items.filter(item => item.state === 'ready').length} / {state()?.items.length} · {t('android.offlineReady')}</p>
      <For each={state()?.items}>{item => <div class={styles.item}><p>{item.track.title} · {item.track.artist}</p>
        <Show when={item.state === 'queued' || item.state === 'downloading'}>
          <ProgressRing tone="download" class={styles.ring} label={t('android.offlinePreparing')}
            progress={item.state === 'downloading' ? countedFraction(item.bytes, item.total) : null} />
        </Show>
        <Show when={item.state === 'ready'}><small>{t('android.offlineAvailable')}</small></Show>
        <Show when={item.state === 'error'}><p role="status">{t(item.error === 'storage' ? 'android.offlineRemovalFailed' : item.error === 'space' ? 'android.offlineNoSpace' : item.error === 'permission' ? 'android.permissionDenied' : item.error === 'integrity' ? 'android.offlineIntegrity' : 'android.offlineFailed')}</p><Show when={item.error !== 'storage'}><button onClick={() => void execute({ action: 'prepare', tracks: [item.track], playlists: state()?.playlists ?? {} })}>{t('common.retry')}</button></Show></Show>
        <button onClick={() => void execute({ action: 'remove', ids: [item.track.id] })}>{t(item.state === 'queued' || item.state === 'downloading' ? 'android.offlineCancel' : 'android.offlineRemove')}</button>
      </div>}</For>
    </Show>
  </section>, { ariaLabel: t('android.offlineManage') });
}
