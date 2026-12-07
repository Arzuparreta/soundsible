import { createSignal, For, Show, onMount, type JSX } from 'solid-js';
import { openOverlay } from '../lib/overlay';
import { api, type Device } from '../lib/api';
import { state } from '../stores';
import { toast } from '../lib/toast';
import { t } from '../lib/i18n';
import type { Track } from '../types/music';
import styles from './DeviceSheet.module.css';
import { EmptyState } from './EmptyState';
import { SkeletonSurfaceRows } from '../design/SkeletonSurfaceRows';
import Button from '../design/Button';
import { Control } from '../design/Control';
import { deviceIcon } from './deviceIcon';
import { createResponsiveTap } from '../lib/responsiveTap';
import { remoteCommandMessage, remotePlayTracksArgs } from '../lib/remotePlayback';

const others = (devs: Device[]): Device[] => devs.filter((d) => d.device_id !== state.device.device_id);
const deviceName = (d: Device): string => d.device_name ?? t('deviceSheet.fallbackDevice');
const isOnline = (d: Device): boolean => Boolean(d.online ?? d.socket_active);

function createDeviceList(select: (devices: Device[]) => Device[]) {
  const [devs, setDevs] = createSignal<Device[]>([]);
  const [loading, setLoading] = createSignal(true);
  const [failed, setFailed] = createSignal(false);
  const load = async () => {
    setLoading(true);
    setFailed(false);
    try {
      const d = await api.listDevices();
      setDevs(select(d.devices ?? []));
    } catch {
      setFailed(true);
    } finally {
      setLoading(false);
    }
  };
  onMount(load);
  return { devs, loading, failed, load };
}

function DeviceListState(props: { list: ReturnType<typeof createDeviceList>; empty: string; children: JSX.Element }) {
  return (
    <Show when={!props.list.loading()} fallback={<SkeletonSurfaceRows coverClass={styles.icon} rowClass={styles.item} count={3} variant="device" />}>
      <Show
        when={!props.list.failed()}
        fallback={
          <EmptyState compact tone="danger">
            {t('common.loadFailed')} <Button variant="secondary" onClick={() => void props.list.load()}>{t('common.retry')}</Button>
          </EmptyState>
        }
      >
        <Show when={props.list.devs().length > 0} fallback={<EmptyState compact>{props.empty}</EmptyState>}>
          {props.children}
        </Show>
      </Show>
    </Show>
  );
}

/** Pick a device to resolve and play this element on. */
export function openPlayOnDeviceSheet(track: Track): void {
  openOverlay((close) => {
    const list = createDeviceList(others);
    const play = async (d: Device) => {
      close();
      const name = deviceName(d);
      const h = toast.loading(t('deviceSheet.sendingTo', { device: name }));
      try {
        const answer = await api.deviceCommand(d.device_id, 'play.tracks', remotePlayTracksArgs(track));
        if (answer.status === 'applied') h.update('success', t('deviceSheet.playingOn'));
        else h.update('error', remoteCommandMessage(answer, name));
      } catch {
        h.update('error', remoteCommandMessage(null, name));
      }
    };
    return (
      <div class={styles.sheet}>
        <header class={styles.head}>
          <span class={styles.title}>{t('deviceSheet.title')}</span>
        </header>
        <DeviceListState list={list} empty={t('deviceSheet.emptyOthers')}>
          <For each={list.devs()}>
            {(d) => {
              const tap = createResponsiveTap({ onTap: () => void play(d) });
              return (
                <Control class={styles.item} data-pressable {...tap}>
                  <span class={styles.icon}>{deviceIcon(d.form_factor, d.device_type)}</span>
                  <span class={styles.itemName}>{d.device_name ?? d.device_id}</span>
                  <Show when={isOnline(d)}>
                    <span class={styles.dot} aria-label={t('deviceSheet.ariaOnline')} />
                  </Show>
                </Control>
              );
            }}
          </For>
        </DeviceListState>
      </div>
    );
  });
}
