import { createEffect, createRoot, createSignal, on } from 'solid-js';
import { toast } from '../lib/toast';
import { classicApi, preferOriginalTitles } from './api';
import { classicLocale, ct } from './i18n';
import { workTitle } from './labels';
import type {
  ClassicComposer,
  ClassicLibrarySnapshot,
  ClassicPerformerCredit,
  ClassicPlaylist,
  ClassicRecording,
  ClassicWork,
} from './types';

/**
 * The listener's Classic library, loaded once and shared by every screen: what
 * is saved, the playlists and the listening history. Saving and removing
 * change it at once and roll back if the engine refuses, so a heart or a
 * "Saved" button never waits on the network.
 */

export type SavedKind = 'work' | 'recording' | 'composer' | 'performer';

const EMPTY: ClassicLibrarySnapshot = { works: [], recordings: [], composers: [], performers: [], playlists: [], history: [] };

const store = createRoot(() => {
  const [snapshot, setSnapshot] = createSignal<ClassicLibrarySnapshot>(EMPTY);
  const [loaded, setLoaded] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  // The engine names saved works in the language asked for, so a new language
  // or title preference asks again for what is already loaded.
  createEffect(on(() => [classicLocale(), preferOriginalTitles()], () => {
    if (loaded()) void loadClassicLibrary(true);
  }, { defer: true }));
  return { snapshot, setSnapshot, loaded, setLoaded, failed, setFailed };
});

let pending: Promise<void> | null = null;

/** Loads the library, once unless `force`. */
export function loadClassicLibrary(force = false): Promise<void> {
  if (pending && !force) return pending;
  pending = classicApi.library()
    .then((next) => { store.setSnapshot(next); store.setLoaded(true); store.setFailed(false); })
    .catch(() => { store.setFailed(true); pending = null; });
  return pending;
}

export const classicLibrary = {
  snapshot: () => { void loadClassicLibrary(); return store.snapshot(); },
  loaded: store.loaded,
  failed: store.failed,
  reload: () => loadClassicLibrary(true),
};

const LIST: Record<SavedKind, 'works' | 'recordings' | 'composers' | 'performers'> = {
  work: 'works',
  recording: 'recordings',
  composer: 'composers',
  performer: 'performers',
};

export function isSaved(kind: SavedKind, id: string): boolean {
  return (classicLibrary.snapshot()[LIST[kind]] as { id: string }[]).some((item) => item.id === id);
}

type SavedItem = ClassicWork | ClassicRecording | ClassicComposer | ClassicPerformerCredit;

/** Saves or removes an item, showing the change before the engine confirms it. */
export async function toggleSaved(kind: SavedKind, item: SavedItem): Promise<void> {
  const list = LIST[kind];
  const before = store.snapshot();
  const saved = isSaved(kind, item.id);
  store.setSnapshot({
    ...before,
    [list]: saved
      ? (before[list] as { id: string }[]).filter((entry) => entry.id !== item.id)
      : [item, ...(before[list] as SavedItem[])],
  });
  try {
    const response = saved
      ? await classicApi.removeLibraryItem(kind, item.id)
      : await classicApi.saveLibraryItem(kind, item);
    if (response.library) store.setSnapshot(response.library);
  } catch {
    store.setSnapshot(before);
    toast.error(ct('app.actionFailed'));
  }
}

export function playlistById(id: string): ClassicPlaylist | undefined {
  return classicLibrary.snapshot().playlists.find((playlist) => playlist.id === id);
}

export async function createPlaylist(name: string): Promise<ClassicPlaylist | null> {
  const clean = name.trim();
  if (!clean) return null;
  try {
    const created = await classicApi.createPlaylist(clean);
    const playlist = { ...created, items: created.items ?? [] };
    store.setSnapshot((prev) => ({ ...prev, playlists: [playlist, ...prev.playlists] }));
    return playlist;
  } catch {
    toast.error(ct('app.actionFailed'));
    return null;
  }
}

export async function deletePlaylist(id: string): Promise<boolean> {
  const before = store.snapshot();
  store.setSnapshot({ ...before, playlists: before.playlists.filter((playlist) => playlist.id !== id) });
  try {
    await classicApi.deletePlaylist(id);
    return true;
  } catch {
    store.setSnapshot(before);
    toast.error(ct('app.actionFailed'));
    return false;
  }
}

/** Adds a work — in one recording, when given — to a playlist. */
export async function addToPlaylist(
  playlist: ClassicPlaylist,
  work: ClassicWork,
  recording?: ClassicRecording | null,
): Promise<void> {
  try {
    await classicApi.addPlaylistItem(playlist.id, {
      work_id: work.id,
      recording_id: recording?.id ?? null,
      title: workTitle(work),
      work,
      recording: recording ?? undefined,
    });
    toast.success(ct('library.addedToPlaylist', { name: playlist.name }));
    void loadClassicLibrary(true);
  } catch {
    toast.error(ct('app.actionFailed'));
  }
}

export async function removeFromPlaylist(playlistId: string, itemId: string): Promise<void> {
  const before = store.snapshot();
  store.setSnapshot({
    ...before,
    playlists: before.playlists.map((playlist) => playlist.id === playlistId
      ? { ...playlist, items: playlist.items.filter((item) => item.item_id !== itemId) }
      : playlist),
  });
  try {
    const response = await classicApi.removePlaylistItem(playlistId, itemId);
    if (response.playlists) store.setSnapshot((prev) => ({ ...prev, playlists: response.playlists }));
  } catch {
    store.setSnapshot(before);
    toast.error(ct('app.actionFailed'));
  }
}

/** After an import or a play: the history and saved items changed on the engine. */
export function invalidateClassicLibrary(): void {
  void loadClassicLibrary(true);
}
