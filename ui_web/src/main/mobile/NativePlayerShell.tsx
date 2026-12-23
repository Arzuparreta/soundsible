import { createEffect, onCleanup, type Component } from 'solid-js';
import { PlayerRoutes } from '../AuthenticatedPlayer';
import { setPlayerPlatform, type PlayerPlatform } from '../../lib/playerPlatform';
import { actions, disposeStore, initNativeStore, nowPlayingOpen, resumeState, setNowPlayingOpen, setState } from '../../stores';
import type { PlayerActions } from '../../stores/contracts';
import { registerNativeBack } from './backNavigation';
import { createNativeProgramStore } from './programStore';

import type { createNativeAppearance } from './appearance';
import type { createNativeFeedback } from './feedback';

export interface NativeInstallation {
  appearance: ReturnType<typeof createNativeAppearance>;
  feedback: ReturnType<typeof createNativeFeedback>;
}

export default function NativePlayerShell(props: {
  program: Parameters<typeof createNativeProgramStore>[0];
  actions: Partial<PlayerActions>;
  platform: PlayerPlatform;
  live?: Component;
  installation: NativeInstallation;
}) {
  setPlayerPlatform(props.platform);
  const { appearance, feedback } = props.installation;
  initNativeStore({
    ...createNativeProgramStore(props.program),
    ...props.actions,
    setTheme: appearance.setTheme,
    setInterfaceSize(value) { appearance.setInterfaceSize(value); setState('interfaceSize', value); },
    setHighContrast(value) { appearance.setHighContrast(value); setState('highContrast', value); },
    setHaptics(value) { feedback.setEnabled(value); setState('haptics', value); },
  });
  createEffect(() => setState({ theme: appearance.theme(), customColors: appearance.colors() }));
  setState({ interfaceSize: appearance.interfaceSize(), highContrast: appearance.highContrast(), haptics: feedback.enabled() });
  registerNativeBack(() => {
    if (resumeState()) {
      actions.dismissResume();
      return true;
    }
    if (nowPlayingOpen()) {
      setNowPlayingOpen(false);
      return true;
    }
    if (!window.location.hash || window.location.hash === '#/') return false;
    history.back();
    return true;
  });
  onCleanup(() => { setPlayerPlatform(undefined); disposeStore(); });
  return <PlayerRoutes live={props.live} />;
}
