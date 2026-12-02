import { registerPlugin } from '@capacitor/core';
import { batch, createMemo, createSignal, onCleanup, onMount } from 'solid-js';
import { reconcile } from 'solid-js/store';
import { PlayerRoutes } from '../AuthenticatedPlayer';
import { AppearanceSettingsView } from '../components/AppearanceSettingsView';
import { ViewHeader } from '../components/ViewHeader';
import { discardOverlays, OverlayOutlet } from '../lib/overlay';
import { t } from '../lib/i18n';
import { setPlayerPlatform } from '../lib/playerPlatform';
import { createProgramRuntime, type ProgramState } from '../lib/program/runtime';
import { toast } from '../lib/toast';
import { actions, disposeStore, initNativeStore, nowPlayingOpen, setNowPlayingOpen, setState, state } from '../stores';
import type { PlaylistMap, Track } from '../types/music';
import type { createNativeAppearance } from './appearance';
import { attachNativeBack } from './back';
import { registerNativeBack } from './backNavigation';
import { nativeProgramTransport } from './playback';
import { createNativeProgramStore } from './programStore';
import { offlineCatalog } from './offline';

interface Collection {
  tracks: Track[];
  favourites: string[];
  playlists: PlaylistMap;
}

const library = registerPlugin<{
  snapshot(): Promise<Collection>;
  favourite(options: { id: string; favourite: boolean }): Promise<Collection>;
  playlist(options: { previous?: string; name?: string; tracks?: string[] }): Promise<Collection>;
  remove(options: { id: string }): Promise<Collection>;
  chooseAudio(): Promise<(Collection & { imported: number; skipped: number; failed: number }) | { cancelled: true }>;
}>('SoundsibleLibrary');

function StandaloneSettings() {
  return <div class="view">
    <ViewHeader title={t('nav.settings')} />
    <div class="view-body">
      <AppearanceSettingsView theme={state.theme} colors={state.customColors} onTheme={actions.setTheme} />
    </div>
  </div>;
}

export default function Standalone(props: { appearance: ReturnType<typeof createNativeAppearance> }) {
  const [collection, setCollection] = createSignal<Collection>({ tracks: [], favourites: [], playlists: {} });
  const catalog = createMemo(() => offlineCatalog(collection().tracks));
  const [program, setProgram] = createSignal<ProgramState | null>(null);
  const [pending, setPending] = createSignal(false);
  const runtime = createProgramRuntime(nativeProgramTransport, {
    state: setProgram,
    pending: setPending,
    error: () => { toast.error(t('standalone.playbackFailed')); },
  });
  const controller = createNativeProgramStore({ program, execute: runtime.execute, available: (tracks, index) => ({ tracks, index }) });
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
      const result = await library.chooseAudio();
      if ('cancelled' in result) return;
      if (result.failed) toast.error(t('standalone.importFailed', { count: result.failed }));
      if (result.imported) toast.success(t('standalone.imported', { count: result.imported }));
      if (!result.imported && result.skipped && !result.failed) toast.info(t('standalone.alreadyImported'));
      return result;
    }).finally(() => { importing = false; });
  }

  initNativeStore({
    ...controller,
    syncLibrary: () => update(() => library.snapshot()).then(() => {}),
    setTheme(theme, colors) {
      props.appearance.setTheme(theme, colors);
      setState('theme', props.appearance.theme());
      setState('customColors', props.appearance.colors());
    },
    toggleFavouriteTrack(track) {
      void update(() => library.favourite({ id: track.id, favourite: !collection().favourites.includes(track.id) }));
    },
    toggleFavourite(entry) {
      const track = collection().tracks.find(row => row.item_id === entry.item_id);
      if (track) actions.toggleFavouriteTrack(track);
    },
    async removeCollectionTrack(track) { await actions.deleteTrack(track.id); },
    async deleteTrack(id) {
      await update(async () => {
        await runtime.execute({ action: 'retireSource', id });
        return library.remove({ id });
      });
    },
    createPlaylist: name => update(() => library.playlist({ name: name.trim(), tracks: [] })),
    renamePlaylist: (previous, name) => update(() => library.playlist({ previous, name: name.trim(), tracks: collection().playlists[previous] })),
    deletePlaylist: previous => update(() => library.playlist({ previous })),
    async duplicatePlaylist(previous) {
      await update(() => {
        const playlists = collection().playlists;
        let copy = `${previous} (2)`;
        for (let suffix = 3; Object.hasOwn(playlists, copy); suffix++) copy = `${previous} (${suffix})`;
        return library.playlist({ name: copy, tracks: playlists[previous] });
      });
    },
    async addToPlaylist(name, track) {
      await update(() => {
        const tracks = collection().playlists[name];
        if (!tracks || tracks.includes(track.id)) return Promise.resolve(undefined);
        return library.playlist({ previous: name, name, tracks: [...tracks, track.id] });
      });
    },
    async removeFromPlaylist(name, id) {
      await update(() => library.playlist({ previous: name, name, tracks: collection().playlists[name]?.filter(track => track !== id) }));
    },
    reorderPlaylistTracks: (name, tracks) => update(() => library.playlist({ previous: name, name, tracks })),
  });
  setState('theme', props.appearance.theme());
  setState('customColors', props.appearance.colors());
  setPlayerPlatform({
    localCollection: { albums: () => catalog().albums, importAudio },
    offlineActions: () => [], offlineOnly: () => false, offlineAlbums: () => [],
    origin: () => '', remote: () => false, remoteName: () => '', remoteUnreachable: () => false,
    can: command => !['transport.set_volume', 'transport.set_muted'].includes(command),
    pending, about: () => null, share: async () => false, copy: async () => false,
  });
  onMount(() => {
    void runtime.bind(0);
    void update(() => library.snapshot()).then(ok => { if (!ok && active) setState({ loading: false, libraryError: true }); });
    window.__SOUNDSIBLE_BOOT__?.complete();
  });
  const back = registerNativeBack(() => {
    if (nowPlayingOpen()) {
      setNowPlayingOpen(false);
      return true;
    }
    if (!window.location.hash || window.location.hash === '#/') return false;
    history.back();
    return true;
  });
  const removeNativeBack = attachNativeBack(() => toast.error(t('common.loadFailed')));
  onCleanup(() => {
    active = false;
    back();
    removeNativeBack();
    discardOverlays();
    runtime.unbind();
    setPlayerPlatform(undefined);
    disposeStore();
  });
  return <><PlayerRoutes local settings={StandaloneSettings} /><OverlayOutlet /></>;
}
