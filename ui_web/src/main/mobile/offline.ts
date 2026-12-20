import { collectionId } from '../../lib/collectionIdentity';
import { registerPlugin, type PluginListenerHandle } from '@capacitor/core';
import type { CatalogAlbum, CatalogArtist, Track, PlaylistMap } from '../../types/music';
import type { User } from '../../lib/session';
import { programTrack } from '../lib/program/tracks';

export interface OfflineItem { track: Track; state: 'queued' | 'downloading' | 'ready' | 'error'; bytes: number; total: number; error: string }
export interface OfflineState { user: User | null; items: OfflineItem[]; usedBytes: number; limitBytes: number; autoOffline?: boolean; playlists: PlaylistMap }
export type OfflineCommand =
  | { action: 'state' }
  | { action: 'prepare'; tracks: Track[]; playlists: PlaylistMap }
  | { action: 'remove'; ids: string[] }
  | { action: 'limit'; bytes: number }
  | { action: 'autoOffline'; enabled: boolean };
export const offline = registerPlugin<{
  command(command: OfflineCommand & { generation: number }): Promise<OfflineState>;
  addListener(event: 'offlineChanged', listener: (event: { generation: number }) => void): Promise<PluginListenerHandle>;
}>('SoundsibleOffline');
export const acquiredMusic = (tracks: Track[]): Track[] => tracks.filter(track => programTrack(track)?.source === 'local');
export function availableLibrary(state: OfflineState): { tracks: Track[]; playlists: PlaylistMap } {
  const tracks = state.items.filter(item => item.state === 'ready').map(item => item.track);
  const ids = new Set(tracks.flatMap(track => [collectionId(track), track.id]));
  return { tracks, playlists: Object.fromEntries(Object.entries(state.playlists ?? {}).map(([name, rows]) => [name, rows.filter(id => ids.has(id))]).filter(([, rows]) => rows.length)) };
}

/** The saved subset carries the engine's album and artist IDs when available. */
export function offlineCatalog(tracks: Track[]): { albums: CatalogAlbum[]; artists: CatalogArtist[] } {
  const albums = new Map<string, CatalogAlbum>();
  const artists = new Map<string, CatalogArtist>();
  const artistAlbums = new Map<string, Set<string>>();
  for (const track of tracks) {
    if (track.in_library === false) continue;
    const albumArtist = track.album_artist || track.artist;
    const artistId = track.artist_id || `offline:${track.artist}`;
    const artist = artists.get(artistId) ?? { id: artistId, name: track.artist, track_count: 0, album_count: 0, cover_track_id: track.id };
    artist.track_count++;
    artists.set(artistId, artist);
    if (!track.album) continue;
    const albumId = track.album_id || `offline:${albumArtist}:${track.album}`;
    const album = albums.get(albumId) ?? {
      id: albumId, title: track.album, album_artist: albumArtist, track_count: 0, duration: 0,
      is_compilation: albumArtist !== track.artist, cover_track_id: track.id, year: track.year, genre: track.genre,
    };
    album.track_count++;
    album.duration += track.duration ?? 0;
    albums.set(albumId, album);
    const records = artistAlbums.get(artistId) ?? new Set<string>();
    records.add(albumId);
    artistAlbums.set(artistId, records);
    artist.album_count = records.size;
  }
  return { albums: [...albums.values()], artists: [...artists.values()] };
}

function readyOfflineLookup(state: OfflineState) {
  const byId = new Map<string, Track>();
  const byItemId = new Map<string, Track>();
  const byYoutubeId = new Map<string, Track>();
  for (const item of state.items) {
    if (item.state !== 'ready') continue;
    byId.set(item.track.id, item.track);
    if (item.track.item_id) byItemId.set(item.track.item_id, item.track);
    if (item.track.youtube_id) byYoutubeId.set(item.track.youtube_id, item.track);
  }
  return (track: Track): Track | undefined => {
    const isPodcast = Boolean(
      track.podcast_episode_guid || (track as { media_kind?: string }).media_kind === 'podcast_episode',
    );
    if (isPodcast) return undefined;
    return byId.get(track.id)
      ?? (track.item_id ? byItemId.get(track.item_id) : undefined)
      ?? ((track.youtube_id || track.source === 'preview') ? byYoutubeId.get(track.youtube_id ?? track.id) : undefined);
  };
}

/** Prefer verified local offline copies over remote stream variants even when online. */
export function preferOfflineTracks(
  tracks: Track[],
  index: number,
  state: OfflineState | null | undefined,
): { tracks: Track[]; index: number } {
  if (!state) return { tracks, index };
  const findCopy = readyOfflineLookup(state);
  return {
    tracks: tracks.map(track => {
      const copy = findCopy(track);
      if (!copy) return track;
      const isRemoteVariant = track.source === 'preview' || Boolean((track as { pendingResolve?: unknown }).pendingResolve);
      if (!isRemoteVariant && track.id === copy.id) return track;
      return track.item_id && !copy.item_id ? { ...copy, item_id: track.item_id } : copy;
    }),
    index,
  };
}

export function availableProgram(tracks: Track[], index: number, state: OfflineState): { tracks: Track[]; index: number } {
  const findCopy = readyOfflineLookup(state);
  const resolved = tracks.map(track => {
    const copy = findCopy(track);
    if (!copy) return null;
    const isRemoteVariant = track.source === 'preview' || Boolean((track as { pendingResolve?: unknown }).pendingResolve);
    return isRemoteVariant || track.id !== copy.id ? copy : track;
  });
  if (!resolved[index]) return { tracks: [], index: -1 };
  return {
    tracks: resolved.filter((track): track is Track => track !== null),
    index: resolved.slice(0, index).filter(Boolean).length,
  };
}
