import { t } from '../lib/i18n';
import { playerPlatform } from '../lib/playerPlatform';
import { player } from '../stores/player';
import type { Track } from '../types/music';

/** Pick a device to resolve and play this element on; loaded on use. */
export function openPlayOnDevice(track: Track): void {
  void import('./PlayOnDeviceSheet').then((m) => m.openPlayOnDeviceSheet(track));
}

/** The device sheet (control another device, move the music) is loaded on use. */
export function openConnect(): void {
  const native = playerPlatform();
  if (native) native.openDevices?.();
  else void import('./webConnect').then((m) => m.openWebConnectSheet());
}

/** What a device button says: the controlled device, or where devices are. */
export const connectLabel = () =>
  !player().remote ? t('settings.devices')
    : t(player().unreachable ? 'deviceSheet.offline' : 'deviceSheet.playingOnDevice', { device: player().deviceName });
