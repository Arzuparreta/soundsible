import { registerPlugin } from '@capacitor/core';
import { createSignal, onCleanup, onMount, Show } from 'solid-js';
import { confirmDialog } from '../../lib/confirm';
import { t } from '../../lib/i18n';
import { discardOverlays, OverlayOutlet } from '../../lib/overlay';
import { clearTabMemory } from '../../lib/tabMemory';
import { toast } from '../../lib/toast';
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

type StationShell = typeof import('./AndroidStart').default;
type DeviceShell = typeof import('./DevicePlayer').default;
type ActiveShell =
  | { mode: 'station'; selection: Selection; Component: StationShell }
  | { mode: 'device'; selection: Selection; Component: DeviceShell };

let stationModule: StationShell | undefined;
let deviceModule: DeviceShell | undefined;
async function loadShell(mode: 'station'): Promise<StationShell>;
async function loadShell(mode: 'device'): Promise<DeviceShell>;
async function loadShell(mode: Mode): Promise<StationShell | DeviceShell>;
async function loadShell(mode: Mode): Promise<StationShell | DeviceShell> {
  if (mode === 'device') return deviceModule ??= (await import('./DevicePlayer')).default;
  return stationModule ??= (await import('./AndroidStart')).default;
}

function shellFor(selection: Selection, Component: StationShell | DeviceShell): ActiveShell {
  return selection.mode === 'device'
    ? { mode: 'device', selection, Component: Component as DeviceShell }
    : { mode: 'station', selection, Component: Component as StationShell };
}

export default function AndroidRoot(props: {
  initial: Selection;
  installation: NativeInstallation;
}) {
  const [active, setActive] = createSignal<ActiveShell>();
  let disposed = false;
  let switching = false;
  disableEngine();
  onCleanup(() => { disposed = true; });
  onCleanup(attachNativeBack(() => toast.error(t('common.loadFailed'))));
  onMount(() => {
    void loadShell(props.initial.mode).then(
      Component => { if (!disposed && !active()) setActive(shellFor(props.initial, Component)); },
      () => { if (!disposed) { toast.error(t('common.loadFailed')); window.__SOUNDSIBLE_BOOT__?.fail(); } },
    );
  });

  async function select(mode: Mode) {
    if (switching) return;
    switching = true;
    let restoreStation: (() => void) | undefined;
    try {
      const leavingStation = (active()?.mode ?? props.initial.mode) === 'station';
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
      const preloaded = await loadShell(mode);
      if (disposed) return;
      restoreStation = disableEngine();
      const next = await appMode.select({ mode });
      const resolved = next.mode === mode ? preloaded : await loadShell(next.mode);
      if (disposed) return;
      disableEngine();
      discardOverlays();
      clearTabMemory();
      history.replaceState(null, '', '#/');
      setActive(shellFor(next, resolved));
    } catch { restoreStation?.(); toast.error(t('common.loadFailed')); }
    finally { switching = false; }
  }

  return <>
    <Show when={active()} keyed>{current => current.mode === 'device'
      ? <current.Component installation={props.installation} generation={current.selection.generation}
          stationConfigured={!!current.selection.stationConfigured} switchLibrary={() => select('station')} />
      : <current.Component installation={props.installation} switchLibrary={() => select('device')} />
    }</Show>
    <OverlayOutlet />
  </>;
}
