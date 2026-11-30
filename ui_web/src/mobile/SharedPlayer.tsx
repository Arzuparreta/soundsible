import { batch, createEffect, createSignal, onCleanup, type Accessor, type Component } from 'solid-js';
import { reconcile } from 'solid-js/store';
import { PlayerRoutes } from '../AuthenticatedPlayer';
import { bindNativeSession, type User } from '../lib/session';
import { playerPlatform, setPlayerPlatform } from '../lib/playerPlatform';
import { invalidateLibrarySync } from '../stores/library';
import { actions, disposeStore, initNativeStore, nowPlayingOpen, setNowPlayingOpen, setResumeState, setState } from '../stores';
import type { PlayerActions } from '../stores/contracts';
import type { RemotePlaybackState } from '../lib/api';
import type { ProgramCommand, ProgramState } from '../lib/program/runtime';
import type { CatalogAlbum, Track } from '../types/music';
import { syncSavedEntities } from '../lib/savedEntities';
import { cancelCatalogResolve } from '../lib/catalogItem';
import { endDjErrand } from '../lib/djErrand';
import { registerNativeBack } from './backNavigation';
import { availableLibrary, availableProgram, offlineCatalog, type OfflineState } from './offline';
import { createNativeProgramStore } from './programStore';
import type { NativeDeviceState } from './devices';

export default function SharedPlayer(props: {
  account: User;
  program: Accessor<ProgramState | null>;
  execute(command: ProgramCommand): Promise<void>;
  connected: Accessor<boolean>;
  offline: Accessor<OfflineState | null>;
  disconnected: Accessor<boolean>;
  device: Accessor<NativeDeviceState | null>;
  resumeOffer: Accessor<RemotePlaybackState | null>;
  overrides: Partial<PlayerActions>;
  platform: Omit<NonNullable<ReturnType<typeof playerPlatform>>, 'offlineAlbums'>;
  live: Component;
  leave(): Promise<void>;
  /** The account changed its name, username or password. */
  accountChanged(user: User): Promise<void>;
}) {
  onCleanup(bindNativeSession(props.account, props.leave, props.accountChanged));
  const [offlineAlbums, setOfflineAlbums] = createSignal<CatalogAlbum[]>([]);
  setPlayerPlatform({ ...props.platform, offlineAlbums });
  onCleanup(() => {
    cancelCatalogResolve();
    endDjErrand(false);
    setPlayerPlatform(undefined);
    disposeStore();
  });

  const program = createNativeProgramStore({
    program: props.program,
    execute: props.execute,
    available(tracks: Track[], index: number) {
      if (!props.disconnected() || props.platform.remote()) return { tracks, index };
      const copies = props.offline();
      return copies ? availableProgram(tracks, index, copies) : { tracks: [], index: -1 };
    },
  });
  initNativeStore({ ...program, ...props.overrides });

  let lastOffline = false;
  createEffect(() => {
    if (props.disconnected()) {
      if (!lastOffline) invalidateLibrarySync();
      lastOffline = true;
      const copies = props.offline();
      const library = copies ? availableLibrary(copies) : { tracks: [], playlists: {} };
      const catalog = offlineCatalog(library.tracks);
      batch(() => {
        setOfflineAlbums(catalog.albums);
        setState('library', reconcile(library.tracks));
        setState('collectionItems', null);
        setState('catalog', { artists: catalog.artists, genres: [], years: [], ready: true, loading: false });
        setState('saved', []);
        setState('playlists', reconcile(library.playlists));
        setState({ libraryReady: true, libraryError: false, loading: false });
      });
    } else if (lastOffline) {
      lastOffline = false;
      void actions.syncLibrary();
    }
  });
  createEffect(() => {
    const device = props.device();
    if (device?.device_id) setState('device', {
      device_id: device.device_id, device_type: 'android', device_name: device.device_name ?? 'Android',
    });
    setState('online', props.connected() && !props.disconnected());
  });
  createEffect(() => setResumeState(props.resumeOffer()));
  createEffect(() => {
    if (props.disconnected()) return;
    void actions.syncLibrary();
    void actions.loadDownloads();
    void syncSavedEntities();
  });
  registerNativeBack(() => {
    if (nowPlayingOpen()) {
      setNowPlayingOpen(false);
      return true;
    }
    if (window.location.hash && window.location.hash !== '#/') {
      window.history.back();
      return true;
    }
    return false;
  });
  return <PlayerRoutes live={props.live} />;
}
