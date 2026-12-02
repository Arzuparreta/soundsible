import { registerPlugin } from '@capacitor/core';
import { createSignal, lazy, onCleanup, Show, Suspense } from 'solid-js';
import { confirmDialog } from '../lib/confirm';
import { t } from '../lib/i18n';
import { discardOverlays, OverlayOutlet } from '../lib/overlay';
import { clearTabMemory } from '../lib/tabMemory';
import { toast } from '../lib/toast';
import { state } from '../stores';
import type { createNativeAppearance } from './appearance';
import type { createNativeFeedback } from './feedback';
import { attachNativeBack } from './back';
import { disableEngine } from './engine';

type Mode = 'device' | 'station';
interface Selection { mode: Mode; generation: number }
export const appMode = registerPlugin<{
  state(): Promise<Selection>;
  select(options: { mode: Mode }): Promise<Selection>;
}>('SoundsibleAppMode');

const Station = lazy(() => import('./AndroidStart'));
const Device = lazy(() => import('./DevicePlayer'));

export default function AndroidRoot(props: {
  initial: Selection;
  appearance: ReturnType<typeof createNativeAppearance>;
  feedback: ReturnType<typeof createNativeFeedback>;
}) {
  const [selection, setSelection] = createSignal(props.initial);
  let switching = false;
  disableEngine();
  onCleanup(attachNativeBack(() => toast.error(t('common.loadFailed'))));

  async function select(mode: Mode) {
    if (switching) return;
    switching = true;
    try {
      if (state.playback.isPlaying && !await confirmDialog({
        title: t(mode === 'device' ? 'standalone.switchToDevice' : 'standalone.switchToStation'),
        message: t('standalone.switchConfirm'),
        confirmLabel: t('common.continue'),
      })) return;
      const next = await appMode.select({ mode });
      disableEngine();
      discardOverlays();
      clearTabMemory();
      history.replaceState(null, '', '#/');
      setSelection(next);
    } catch { toast.error(t('common.loadFailed')); }
    finally { switching = false; }
  }

  return <>
    <Suspense>
      <Show when={selection().mode === 'device'} fallback={
        <Station appearance={props.appearance} feedback={props.feedback} switchLibrary={() => select('device')} />
      }>
        <Device appearance={props.appearance} generation={selection().generation} switchLibrary={() => select('station')} />
      </Show>
    </Suspense>
    <OverlayOutlet />
  </>;
}
