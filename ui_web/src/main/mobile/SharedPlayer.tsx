import { batch, createEffect, createSignal, onCleanup, type Accessor, type Component } from 'solid-js';
import { reconcile } from 'solid-js/store';
import { bindNativeSession, type User } from '../../lib/session';
import { playerPlatform } from '../../lib/playerPlatform';
import { invalidateLibrarySync } from '../../stores/library';
import { actions, setResumeState, setState } from '../../stores';
import type { PlayerActions } from '../../stores/contracts';
import type { RemotePlaybackState } from '../../lib/api';
import type { ProgramCommand, ProgramState } from '../lib/program/runtime';
import type { CatalogAlbum, Track } from '../../types/music';
import { syncSavedEntities } from '../../lib/savedEntities';
import { cancelCatalogResolve } from '../../lib/catalogItem';
import { endDjErrand } from '../../lib/djErrand';
import { availableLibrary, availableProgram, offlineCatalog, preferOfflineTracks, type OfflineState } from './offline';
import NativePlayerShell, { type NativeInstallation } from './NativePlayerShell';
import type { NativeDeviceState } from './devices';

export default function SharedPlayer(props: {
  account: User;
  installation: NativeInstallation;
  program: Accessor<ProgramState | null>;
  execute(command: ProgramCommand): Promise<void>;
  connected: Accessor<boolean>;
  offline: Accessor<OfflineState | null>;
  disconnected: Accessor<boolean>;
  device: Accessor<NativeDeviceState | null>;
  resumeOffer: Accessor<RemotePlaybackState | null>;
  overrides: Partial<PlayerActions>;
  platform: Omit<NonNullable<ReturnType<typeof playerPlatform>>, 'clientAlbums'>;
  live: Component;
  leave(): Promise<void>;
  /** The account changed its name, username or password. */
  accountChanged(user: User): Promise<void>;
}) {
  onCleanup(bindNativeSession(props.account, props.leave, props.accountChanged));
  const [offlineAlbums, setOfflineAlbums] = createSignal<CatalogAlbum[]>([]);
  onCleanup(() => {
    cancelCatalogResolve();
    endDjErrand(false);
  });

  const program = {
    program: props.program,
    execute: props.execute,
    available(tracks: Track[], index: number) {
      if (props.platform.remote()) return { tracks, index };
      const copies = props.offline();
      if (!props.disconnected()) return preferOfflineTracks(tracks, index, copies);
      return copies ? availableProgram(tracks, index, copies) : { tracks: [], index: -1 };
    },
  };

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
  return <NativePlayerShell program={program} actions={props.overrides}
    platform={{ ...props.platform, clientAlbums: () => props.disconnected() ? offlineAlbums() : undefined }}
    installation={props.installation} live={props.live} />;
}
