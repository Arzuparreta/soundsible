import type { RuntimeLifetime } from '../lib/runtimeLifetime';
import { api } from "../lib/api";
import { toast } from "../lib/toast";
import { savedFromTrack } from "../lib/saved";
import { trackKeys } from "../lib/playbackIdentity";
import { t as tr } from "../lib/i18n";
import type { Track, PlaylistMap, LibrarySettings } from "../types/music";
import { readHandshake, sendStationCommand } from "../lib/contract";
import { endLibraryEdit, syncLibrary } from "./library";
import { isSavedKeys } from "./identity";
import { state, setState } from "./core";
import type { PlayerActions } from "./contracts";
export interface PlaylistsPorts {
  actions: Pick<PlayerActions, 'toggleSaved'>;
}

/** Owns playlists behaviour; cross-domain work enters through explicit ports. */
export function createPlaylists(ports: PlaylistsPorts, lifetime: RuntimeLifetime) {
  function applyPlaylistMutation(res: {
    playlists?: PlaylistMap;
    settings?: LibrarySettings;
    items?: Track[];
    files?: Track[];
    saved?: import("../types/music").SavedEntry[];
  }): void {
    endLibraryEdit();
    if (res.playlists) setState('playlists', res.playlists);
    if (res.settings) setState('librarySettings', res.settings);
    if (res.items) setState('collectionItems', res.items);
    if (res.files) setState('library', res.files);
    if (res.saved) setState('saved', res.saved);
  }
  const domainActions = {
    async createPlaylist(name: string): Promise<boolean> {
      const isCurrent = lifetime.capture();
      const clean = name.trim();
      if (!clean) return false;
      if (state.playlists[clean]) {
        toast.error(tr('toast.playlistExists'));
        return false;
      }
      try {
        applyPlaylistMutation(await api.createPlaylist(clean));
        if (!isCurrent()) {
          return false;
        }
        toast.success(tr('toast.playlistCreated'));
        return true;
      } catch {
        if (!isCurrent()) {
          return false;
        }
        toast.error(tr('toast.playlistCreateFailed'));
        return false;
      }
    },
    async deletePlaylist(name: string): Promise<boolean> {
      const isCurrent = lifetime.capture();
      try {
        applyPlaylistMutation(await api.deletePlaylist(name));
        if (!isCurrent()) {
          return false;
        }
        toast.success(tr('toast.playlistDeleted'));
        return true;
      } catch {
        if (!isCurrent()) {
          return false;
        }
        toast.error(tr('toast.playlistDeleteFailed'));
        return false;
      }
    },
    async renamePlaylist(name: string, newName: string): Promise<boolean> {
      const isCurrent = lifetime.capture();
      const clean = newName.trim();
      if (!clean || clean === name) return false;
      try {
        applyPlaylistMutation(await api.renamePlaylist(name, clean));
        if (!isCurrent()) {
          return false;
        }
        toast.success(tr('toast.playlistRenamed'));
        return true;
      } catch {
        if (!isCurrent()) {
          return false;
        }
        toast.error(tr('toast.playlistRenameFailed'));
        return false;
      }
    },
    async duplicatePlaylist(name: string): Promise<void> {
      const isCurrent = lifetime.capture();
      try {
        const session = await readHandshake();
        if (!isCurrent()) return;
        const copySuffix = tr('toast.playlistDuplicateSuffix');
        const numberedCopySuffix = tr('toast.playlistDuplicateSuffixN');
        if (session?.account && !session.account.scopes.includes('library:write')) {
          throw new Error('Playlist duplication requires library write access');
        }
        if (session?.capabilities.includes('playlist_duplication')) {
          const id = state.librarySettings.playlist_ids?.[name];
          if (!id) throw new Error('Playlist reference unavailable');
          const result = await sendStationCommand('duplicate_playlist', {
            ref: `playlist:${id}`,
            copy_suffix: copySuffix,
            numbered_copy_suffix: numberedCopySuffix,
          });
          if (!isCurrent()) return;
          if (result.status !== 'done') throw new Error('Playlist duplication did not complete');
          endLibraryEdit();
          await syncLibrary();
        } else {
          const ids = state.playlists[name];
          if (!Object.hasOwn(state.playlists, name)) throw new Error('Playlist not found');
          let copy = name + copySuffix;
          let n = 2;
          while (Object.hasOwn(state.playlists, copy)) {
            copy = name + numberedCopySuffix.replace('{n}', String(n++));
          }
          await api.createPlaylist(copy);
          if (!isCurrent()) return;
          const result = await api.setPlaylistTracks(copy, ids);
          if (!isCurrent()) return;
          applyPlaylistMutation(result);
        }
        if (!isCurrent()) {
          return;
        }
        toast.success(tr('toast.playlistDuplicated'));
      } catch {
        if (!isCurrent()) {
          return;
        }
        toast.error(tr('toast.playlistDuplicateFailed'));
      }
    },
    async addToPlaylist(name: string, track: Track): Promise<void> {
      const isCurrent = lifetime.capture();
      if ((state.playlists[name] ?? []).includes(track.item_id ?? track.id)) {
        toast.info(tr('toast.alreadyInPlaylist'));
        return;
      }
      try {
        applyPlaylistMutation(await api.addTrackToPlaylist(name, track.id, state.collectionItems !== null ? savedFromTrack(track) : undefined));
        if (!isCurrent()) {
          return;
        }

        // A playlist membership is a durable claim on the song, same as a
        // favourite — a track played from Auto Mode/DJ or a search result has
        // no other way to stay resolvable once the session that played it ends.
        if (state.collectionItems === null && !isSavedKeys(trackKeys(track))) ports.actions.toggleSaved(savedFromTrack(track));
        emitPlaylistAdded(name, track);
        toast.success(tr('toast.addedToPlaylist', {
          name
        }));
      } catch {
        if (!isCurrent()) {
          return;
        }
        toast.error(tr('toast.addToPlaylistFailed'));
      }
    },
    async addTracksToPlaylist(name: string, tracks: readonly Track[]): Promise<void> {
      const isCurrent = lifetime.capture();
      const existing = state.playlists[name] ?? [];
      const existingSet = new Set(existing);
      const unique: Track[] = [];
      for (const track of tracks) {
        const key = track.item_id ?? track.id;
        if (existingSet.has(key)) continue;
        existingSet.add(key);
        unique.push(track);
      }
      if (!unique.length) {
        toast.info(tr('toast.alreadyInPlaylist'));
        return;
      }
      if (unique.length === 1) {
        await this.addToPlaylist(name, unique[0]);
        return;
      }
      try {
        const needsEntryPerTrack = state.collectionItems !== null
          || unique.some(track => track.source === 'preview' && !track.item_id);
        let addedCount = 0;
        if (needsEntryPerTrack) {
          let latest: Awaited<ReturnType<typeof api.addTrackToPlaylist>> | undefined;
          for (const track of unique) {
            latest = await api.addTrackToPlaylist(
              name,
              track.id,
              state.collectionItems !== null ? savedFromTrack(track) : undefined,
            );
            if (!isCurrent()) return;
            addedCount++;
            if (state.collectionItems === null && !isSavedKeys(trackKeys(track))) {
              ports.actions.toggleSaved(savedFromTrack(track));
            }
            emitPlaylistAdded(name, track);
          }
          if (latest) applyPlaylistMutation(latest);
        } else {
          const result = await api.setPlaylistTracks(name, [
            ...existing,
            ...unique.map(track => track.item_id ?? track.id),
          ]);
          if (!isCurrent()) return;
          applyPlaylistMutation(result);
          addedCount = unique.length;
          for (const track of unique) {
            if (!isSavedKeys(trackKeys(track))) ports.actions.toggleSaved(savedFromTrack(track));
            emitPlaylistAdded(name, track);
          }
        }
        toast.success(
          addedCount === 1
            ? tr('toast.addedToPlaylist', { name })
            : tr('toast.addedTracksToPlaylist', { count: addedCount, name }),
        );
      } catch {
        if (!isCurrent()) return;
        toast.error(tr('toast.addToPlaylistFailed'));
      }
    },
    async removeFromPlaylist(name: string, trackId: string): Promise<void> {
      const isCurrent = lifetime.capture();
      try {
        applyPlaylistMutation(await api.removeTrackFromPlaylist(name, trackId));
        if (!isCurrent()) {
          return;
        }
        toast.success(tr('toast.removedFromPlaylist'));
      } catch {
        if (!isCurrent()) {
          return;
        }
        toast.error(tr('toast.removeFromPlaylistFailed'));
      }
    },
    async reorderPlaylistTracks(name: string, ids: string[]): Promise<boolean> {
      const isCurrent = lifetime.capture();
      try {
        applyPlaylistMutation(await api.setPlaylistTracks(name, ids));
        if (!isCurrent()) {
          return false;
        }
        return true;
      } catch {
        if (!isCurrent()) {
          return false;
        }
        toast.error(tr('toast.reorderFailed'));
        return false;
      }
    },
    async reorderPlaylists(order: string[]): Promise<void> {
      const isCurrent = lifetime.capture();
      const prev = state.playlists;
      try {
        applyPlaylistMutation(await api.reorderPlaylists(order));
        if (!isCurrent()) {
          return;
        }
      } catch {
        if (!isCurrent()) {
          return;
        }
        endLibraryEdit();
        setState('playlists', prev);
        toast.error(tr('toast.reorderFailed'));
      }
    },
    async setPlaylistCover(name: string, coverTrackId: string | null): Promise<void> {
      const isCurrent = lifetime.capture();
      try {
        applyPlaylistMutation(await api.setPlaylistCover(name, coverTrackId));
        if (!isCurrent()) {
          return;
        }
        toast.success(tr('toast.playlistCoverUpdated'));
      } catch {
        if (!isCurrent()) {
          return;
        }
        toast.error(tr('toast.playlistCoverFailed'));
      }
    }
  };
  function emitPlaylistAdded(name: string, track: Track): void {
    void api.emitDiscoveryEvent('music_added_to_playlist', {
      media_type: 'music_track',
      track_id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      youtube_id: track.youtube_id,
      playlist_name: name,
      source: track.source === 'preview' ? 'preview' : 'library',
    }).catch(lifetime.guard(() => {}));
  }

  return {
    actions: domainActions
  };
}
