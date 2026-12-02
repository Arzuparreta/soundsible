import { registerPlugin } from '@capacitor/core';
import { createSignal, lazy, onCleanup, Show, Suspense } from 'solid-js';
import { confirmDialog } from '../lib/confirm';
import { t } from '../lib/i18n';
import { discardOverlays, OverlayOutlet } from '../lib/overlay';
import { clearTabMemory } from '../lib/tabMemory';
import { toast } from '../lib/toast';
import { playback } from './playback';
import { nativeLive } from './live';
import type { NativeInstallation } from './NativePlayerShell';
import { attachNativeBack } from './back';
import { disableEngine } from './engine';

type Mode = 'device' | 'station';
interface Selection { mode: Mode; generation: number; stationConfigured?: boolean; downloading?: boolean }
export const appMode = registerPlugin<{
  state(options?: { activity: boolean }): Promise<Selection>;
  select(options: { mode: Mode }): Promise<Selection>;
}>('SoundsibleAppMode');

const Station = lazy(() => import('./AndroidStart'));
const Device = lazy(() => import('./DevicePlayer'));

export default function AndroidRoot(props: {
  initial: Selection;
  installation: NativeInstallation;
}) {
  const [selection, setSelection] = createSignal(props.initial);
  let switching = false;
  disableEngine();
  onCleanup(attachNativeBack(() => toast.error(t('common.loadFailed'))));

  async function select(mode: Mode) {
    if (switching) return;
    switching = true;
    let restoreStation: (() => void) | undefined;
    try {
      const leavingStation = selection().mode === 'station';
      const [local, live, activity] = await Promise.all([
        playback.state().catch(() => undefined),
        leavingStation ? nativeLive.liveState().catch(() => undefined) : undefined,
        leavingStation ? appMode.state({ activity: true }).catch(() => undefined) : undefined,
      ]);
      const stopsLocalWork = local?.playWhenReady ||
        (leavingStation && (local?.items?.length || live?.host?.session || live?.listener?.session || activity?.downloading));
      if (stopsLocalWork && !await confirmDialog({
        title: t(mode === 'device' ? 'standalone.switchToDevice' : 'standalone.switchToStation'),
        message: t(leavingStation ? 'standalone.switchStationConfirm' : 'standalone.switchConfirm'),
        confirmLabel: t('common.continue'),
      })) return;
      restoreStation = disableEngine();
      const next = await appMode.select({ mode });
      disableEngine();
      discardOverlays();
      clearTabMemory();
      history.replaceState(null, '', '#/');
      setSelection(next);
    } catch { restoreStation?.(); toast.error(t('common.loadFailed')); }
    finally { switching = false; }
  }

  return <>
    <Suspense>
      <Show when={selection().mode === 'device'} fallback={
        <Station installation={props.installation} switchLibrary={() => select('device')} />
      }>
        <Device installation={props.installation} generation={selection().generation} stationConfigured={!!selection().stationConfigured} switchLibrary={() => select('station')} />
      </Show>
    </Suspense>
    <OverlayOutlet />
  </>;
}
