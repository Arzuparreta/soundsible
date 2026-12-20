import { registerPlugin } from '@capacitor/core';
import { batch, createEffect, createMemo, createSignal, onCleanup, onMount } from 'solid-js';
import { reconcile } from 'solid-js/store';
import { t } from '../../lib/i18n';
import { confirmDialog } from '../../lib/confirm';
import { createIncomingLinks } from './incoming';
import type { PlayerPlatform } from '../../lib/playerPlatform';
import { createProgramRuntime, type ProgramState } from '../lib/program/runtime';
import { toast } from '../../lib/toast';
import { actions, setState } from '../../stores';
import type { PlayerActions } from '../../stores/contracts';
import type { PlaylistMap, Track } from '../../types/music';
import { nativeProgramTransport } from './playback';
import NativePlayerShell, { type NativeInstallation } from './NativePlayerShell';
import NativeSettingsAbout from './SettingsAbout';
import { offlineCatalog } from './offline';

interface Collection {
  tracks: Track[];
  favourites: string[];
  playlists: PlaylistMap;
}

interface DeviceScope { generation: number }
const deviceBridge = registerPlugin<{
  snapshot(options: DeviceScope): Promise<Collection>;
  favourite(options: DeviceScope & { id: string; favourite: boolean }): Promise<Collection>;
  playlist(options: DeviceScope & { previous?: string; name?: string; tracks?: string[] }): Promise<Collection>;
  remove(options: DeviceScope & { id: string }): Promise<Collection>;
  chooseAudio(options: DeviceScope): Promise<(Collection & { imported: number; skipped: number; failed: number }) | { cancelled: true }>;
}>('SoundsibleLibrary');

export default function DevicePlayer(props: { installation: NativeInstallation; generation: number; stationConfigured: boolean; switchLibrary: () => Promise<void> }) {
  const scope = { generation: props.generation };
  const [collection, setCollection] = createSignal<Collection>({ tracks: [], favourites: [], playlists: {} });
  const catalog = createMemo(() => offlineCatalog(collection().tracks));
  const [program, setProgram] = createSignal<ProgramState | null>(null);
  const [pending, setPending] = createSignal(false);
  const runtime = createProgramRuntime(nativeProgramTransport, {
    state: setProgram,
    pending: setPending,
    error: () => { toast.error(t('standalone.playbackFailed')); },
  });

  let active = true;
  let importing = false;
  let tail = Promise.resolve();

  function apply(next: Collection) {
    if (!active) return;
    const fav = new Set(next.favourites);
    batch(() => {
      setCollection(next);
      setState('library', reconcile(next.tracks, { key: 'id' }));
      setState('playlists', reconcile(next.playlists));
      setState('saved', reconcile(next.tracks.filter(track => fav.has(track.id)).map(track => ({
        item_id: track.item_id, title: track.title, artist: track.artist, album: track.album, keys: [`lib:${track.id}`], favourite: true,
      })), { key: 'item_id' }));
      setState('catalog', { artists: catalog().artists, genres: [], years: [], ready: true, loading: false });
      setState({ libraryReady: true, libraryError: false, loading: false });
    });
  }

  function update(operation: () => Promise<Collection | undefined>): Promise<boolean> {
    const next = tail.then(async () => {
      if (!active) return false;
      const snapshot = await operation();
      if (snapshot) apply(snapshot);
      return true;
    }).catch(() => {
      if (active) toast.error(t('standalone.libraryFailed'));
      return false;
    });
    tail = next.then(() => {});
    return next;
  }

  function importAudio() {
    if (importing) return;
    importing = true;
    void update(async () => {
      const result = await deviceBridge.chooseAudio(scope);
      if (!active || 'cancelled' in result) return;
      if (result.failed) toast.error(t('standalone.importFailed', { count: result.failed }));
      if (result.imported) toast.success(t('standalone.imported', { count: result.imported }));
      if (!result.imported && result.skipped && !result.failed) toast.info(t('standalone.alreadyImported'));
      return result;
    }).finally(() => { importing = false; });
  }

  const libraryActions: Partial<PlayerActions> = {
    syncLibrary: () => update(() => deviceBridge.snapshot(scope)).then(() => {}),
    toggleFavouriteTrack(track) {
      void update(() => deviceBridge.favourite({ ...scope, id: track.id, favourite: !collection().favourites.includes(track.id) }));
    },
    toggleFavourite(entry) {
      const track = collection().tracks.find(row => row.item_id === entry.item_id);
      if (track) actions.toggleFavouriteTrack(track);
    },
    async removeCollectionTrack(track) { await actions.deleteTrack(track.id); },
    async deleteTrack(id) {
      await update(async () => {
        await runtime.execute({ action: 'retireSource', id });
        return deviceBridge.remove({ ...scope, id });
      });
    },
    createPlaylist: name => update(() => deviceBridge.playlist({ ...scope, name: name.trim(), tracks: [] })),
    renamePlaylist: (previous, name) => update(() => deviceBridge.playlist({ ...scope, previous, name: name.trim(), tracks: collection().playlists[previous] })),
    deletePlaylist: previous => update(() => deviceBridge.playlist({ ...scope, previous })),
    async duplicatePlaylist(previous) {
      await update(() => {
        const playlists = collection().playlists;
        let copy = `${previous} (2)`;
        for (let suffix = 3; Object.hasOwn(playlists, copy); suffix++) copy = `${previous} (${suffix})`;
        return deviceBridge.playlist({ ...scope, name: copy, tracks: playlists[previous] });
      });
    },
    async addToPlaylist(name, track) {
      await update(() => {
        const tracks = collection().playlists[name];
        if (!tracks || tracks.includes(track.id)) return Promise.resolve(undefined);
        return deviceBridge.playlist({ ...scope, previous: name, name, tracks: [...tracks, track.id] });
      });
    },
    async addTracksToPlaylist(name, tracks) {
      await update(() => {
        const existing = collection().playlists[name];
        if (!existing) return Promise.resolve(undefined);
        const existingSet = new Set(existing);
        const additions = tracks.map(t => t.id).filter(id => {
          if (existingSet.has(id)) return false;
          existingSet.add(id);
          return true;
        });
        if (!additions.length) return Promise.resolve(undefined);
        return deviceBridge.playlist({ ...scope, previous: name, name, tracks: [...existing, ...additions] });
      });
    },
    async removeFromPlaylist(name, id) {
      await update(() => deviceBridge.playlist({ ...scope, previous: name, name, tracks: collection().playlists[name]?.filter(track => track !== id) }));
    },
    reorderPlaylistTracks: (name, tracks) => update(() => deviceBridge.playlist({ ...scope, previous: name, name, tracks })),
  };
  const platform: PlayerPlatform = {
    librarySwitch: { label: () => t(props.stationConfigured ? 'standalone.returnToStation' : 'standalone.switchToStation'), hint: () => t('standalone.deviceActive'), select: props.switchLibrary },
    features: new Set(),
    bottomDestinations: ['/', '/songs', '/playlists', '/settings'],
    clientAlbums: () => catalog().albums,
    importAudio,
    coverUrl: id => `${window.location.origin}/__local-artwork/${encodeURIComponent(id)}`,
    offlineActions: () => [],
    origin: () => '', remote: () => false, remoteName: () => '', remoteUnreachable: () => false,
    can: command => !['transport.set_volume', 'transport.set_muted'].includes(command),
    pending, about: () => <NativeSettingsAbout />, share: async () => false, copy: async () => false,
  };
  const incoming = createIncomingLinks();
  const link = () => incoming.invitation.selection() ?? incoming.song.selection();
  let prompted: string | undefined;
  createEffect(() => {
    const target = link();
    if (!target || target.token === prompted) return;
    prompted = target.token;
    void confirmDialog({
      title: t('standalone.stationLink'),
      message: t('standalone.stationLinkHint'),
      confirmLabel: t('common.continue'),
    }).then(open => {
      if (!active || link()?.token !== target.token) return;
      if (open) return props.switchLibrary();
      const source = incoming.invitation.selection() ? incoming.invitation : incoming.song;
      return source.dismiss(target.token);
    }).catch(() => { if (active) toast.error(t('common.loadFailed')); });
  });

  let initialCatalogRequested = false;
  createEffect(() => {
    if (!program()?.ready || initialCatalogRequested) return;
    initialCatalogRequested = true;
    void update(() => deviceBridge.snapshot(scope)).then(ok => { if (!ok && active) setState({ loading: false, libraryError: true }); });
  });
  onMount(() => {
    void runtime.bind(props.generation);
    window.__SOUNDSIBLE_BOOT__?.complete();
  });
  onCleanup(() => { active = false; runtime.unbind(); });
  return <NativePlayerShell installation={props.installation} platform={platform} actions={libraryActions}
    program={{ program, execute: runtime.execute, available: (tracks, index) => ({ tracks, index }) }} />;
}
