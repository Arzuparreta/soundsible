import { onCleanup, type Component } from 'solid-js';
import { PlayerRoutes } from '../AuthenticatedPlayer';
import { setPlayerPlatform, type PlayerPlatform } from '../lib/playerPlatform';
import { disposeStore, initNativeStore, nowPlayingOpen, setNowPlayingOpen } from '../stores';
import type { PlayerActions } from '../stores/contracts';
import { registerNativeBack } from './backNavigation';
import { createNativeProgramStore } from './programStore';

export default function NativePlayerShell(props: {
  program: Parameters<typeof createNativeProgramStore>[0];
  actions: Partial<PlayerActions>;
  platform: PlayerPlatform;
  live?: Component;
}) {
  setPlayerPlatform(props.platform);
  initNativeStore({ ...createNativeProgramStore(props.program), ...props.actions });
  registerNativeBack(() => {
    if (nowPlayingOpen()) {
      setNowPlayingOpen(false);
      return true;
    }
    if (!window.location.hash || window.location.hash === '#/') return false;
    history.back();
    return true;
  });
  onCleanup(() => { setPlayerPlatform(undefined); disposeStore(); });
  return <PlayerRoutes live={props.live} local={!!props.platform.localCollection} />;
}
