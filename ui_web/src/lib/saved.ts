import type { CatalogItem, SavedEntry, SearchResult, Track } from '../types/music';
import { catalogItemKeys, searchResultKeys, trackKeys } from './playbackIdentity';
import { resultCredit } from './queueDiscovery';
import { releasePosition } from './catalogTrack';

/** Saved-song descriptors. Canonical item IDs identify songs; provider keys are
 * admission evidence and a compatibility fallback for older engines. */

/** Stable identity travels separately from historical/provider keys in snapshots. */
export const savedIdentityKeys = (entry: SavedEntry): string[] =>
  entry.item_id ? [`item:${entry.item_id}`, ...entry.keys] : entry.keys;

/** Resolve one saved entity without choosing among shared provider identities. */
export function savedEntryForIdentity(entries: readonly SavedEntry[], keys: string[]): SavedEntry | null {
  const item = keys.find(key => key.startsWith('item:'));
  if (item) return entries.find(entry => entry.item_id === item.slice(5) || entry.keys.includes(item)) ?? null;
  // A file reference is more specific than shared provider evidence.
  for (const key of keys.filter(key => key.startsWith('lib:'))) {
    const matches = entries.filter(entry => entry.keys.includes(key));
    if (matches.length === 1) return matches[0];
  }
  const matches = entries.filter(entry => entry.keys.some(key => keys.includes(key)));
  return matches.length === 1 ? matches[0] : null;
}

/**
 * The saved collection, indexed for `savedEntryForIdentity`'s question.
 *
 * A row asks which saved entry it is every time it mounts. Scanning the array
 * for that made each row cost the size of the collection; the index is built
 * once per change to the collection and answered from two lookups.
 */
export interface SavedIdentityIndex {
  /** `item:` id → the first entry holding it, as `Array.find` would return. */
  byItem: ReadonlyMap<string, SavedEntry>;
  /** Any other key → its only entry, or `null` when several entries share it. */
  byKey: ReadonlyMap<string, SavedEntry | null>;
}

export function buildSavedIdentityIndex(entries: readonly SavedEntry[]): SavedIdentityIndex {
  const byItem = new Map<string, SavedEntry>();
  const byKey = new Map<string, SavedEntry | null>();
  for (const entry of entries) {
    if (entry.item_id && !byItem.has(entry.item_id)) byItem.set(entry.item_id, entry);
    for (const key of entry.keys) {
      if (key.startsWith('item:') && !byItem.has(key.slice(5))) byItem.set(key.slice(5), entry);
      const held = byKey.get(key);
      if (held === undefined) byKey.set(key, entry);
      else if (held !== entry) byKey.set(key, null);
    }
  }
  return { byItem, byKey };
}

/** `savedEntryForIdentity`, answered from the index: same rules, same result. */
export function savedEntryInIndex(index: SavedIdentityIndex, keys: string[]): SavedEntry | null {
  const item = keys.find(key => key.startsWith('item:'));
  if (item) return index.byItem.get(item.slice(5)) ?? null;
  for (const key of keys) {
    if (!key.startsWith('lib:')) continue;
    const only = index.byKey.get(key);
    if (only) return only;
  }
  let match: SavedEntry | null = null;
  for (const key of keys) {
    const held = index.byKey.get(key);
    if (held === undefined) continue;
    // A key several entries share, or a second entry: evidence that cannot
    // choose between saved songs chooses none.
    if (held === null || (match && match !== held)) return null;
    match = held;
  }
  return match;
}

/** The YouTube video id an entry can be streamed with, if it has one yet. */
export function savedVideoId(entry: SavedEntry): string | null {
  const key = entry.keys.find((k) => k.startsWith('yt:'));
  return key ? key.slice(3) : null;
}

const snapshot = (
  keys: string[],
  title: string,
  artist: string,
  extra: {
    album?: string; duration?: number; thumbnail?: string;
    album_artist?: string | null; track_number?: number | null; disc_number?: number | null; year?: number | null;
  },
): SavedEntry => {
  const entry: SavedEntry = { keys, title, artist };
  if (extra.album) entry.album = extra.album;
  if (extra.album_artist) entry.album_artist = extra.album_artist;
  // Bounded as the engine bounds them; anything else would be dropped there.
  const whole = (value: number | null | undefined, low: number, high: number) =>
    typeof value === 'number' && Number.isInteger(value) && value >= low && value <= high ? value : undefined;
  const trackNumber = whole(extra.track_number, 1, 999), discNumber = whole(extra.disc_number, 1, 99), year = whole(extra.year, 1000, 9999);
  if (trackNumber) entry.track_number = trackNumber;
  if (discNumber) entry.disc_number = discNumber;
  if (year) entry.year = year;
  if (typeof extra.duration === 'number' && Number.isFinite(extra.duration) && extra.duration > 0)
    entry.duration = Math.round(extra.duration);
  if (extra.thumbnail) entry.thumbnail = extra.thumbnail;
  return entry;
};

/** An entry for a playable track — library or preview alike. */
export function savedFromTrack(track: Track): SavedEntry {
  const preview = track.source === 'preview';
  return { ...snapshot(trackKeys(track), track.title, track.artist, {
    album: track.album,
    duration: track.duration,
    // A library track's art comes from the engine and needs no snapshot; a
    // preview's is the only one it will have until downloaded.
    thumbnail: preview ? track.cover : undefined,
    // Its record is kept either way: deleting the file degrades the entry to
    // a preview, and downloading that again files it where it sat.
    album_artist: track.album_artist, track_number: track.track_number, disc_number: track.disc_number, year: track.year,
  }), ...(track.item_id ? { item_id: track.item_id } : {}) };
}

/** An entry for a catalog row (Deezer, MusicBrainz, YouTube, library).
 *
 * The artist fallback mirrors `itemArtist` in `lib/catalogItem.ts`; it is
 * repeated rather than imported to keep this module a leaf (importing it would
 * close a cycle back through the store, and these builders have to stay
 * testable on their own). */
export function savedFromCatalogItem(item: CatalogItem): SavedEntry {
  return {
    ...snapshot(catalogItemKeys(item), item.title, item.artist || item.subtitle || '', {
      album: item.album,
      duration: item.duration,
      thumbnail: item.cover,
      album_artist: typeof item.raw?.album_artist === 'string' ? item.raw.album_artist : undefined,
      ...releasePosition(item),
    }),
    ...(item.recording_ambiguous ? { recording_ambiguous: true } : {}),
  };
}

export function savedRecordingEvidence(entry: SavedEntry) {
  const namespaces = { deezer: 'deezer_id', isrc: 'isrc', mb: 'musicbrainz_id' } as const;
  const external_ids: Record<string, string> = {};
  for (const key of entry.keys) {
    const separator = key.indexOf(':');
    if (separator <= 0) continue;
    const field = namespaces[key.slice(0, separator) as keyof typeof namespaces];
    if (field && key.slice(separator + 1)) external_ids[field] ??= key.slice(separator + 1);
  }
  return {
    ...(Object.keys(external_ids).length ? { external_ids } : {}),
    ...(entry.recording_ambiguous ? { recording_ambiguous: true } : {}),
  };
}

/** An entry for an online (YouTube) search result. */
export function savedFromSearchResult(result: SearchResult): SavedEntry {
  return snapshot(searchResultKeys(result), result.title, resultCredit(result).artist, {
    duration: result.duration,
    thumbnail: result.thumbnail,
  });
}

/**
 * The playable track behind a saved song — the one place the "downloaded or
 * not" rule lives.
 *
 * Returns `null` only when the entry is genuinely unusable: no library match and
 * no title to show. That happens to pre-v2 entries whose track was deleted —
 * an id pointing at nothing, with nothing to say about itself.
 */
export function savedToTrack(
  entry: SavedEntry,
  libraryIndex: ReadonlyMap<string, Track>,
): Track | null {
  for (const key of entry.keys) {
    const owned = libraryIndex.get(key);
    if (owned) return owned;
  }

  if (!entry.title) return null;

  const videoId = savedVideoId(entry);
  return {
    // Without a video id the entry is still being resolved server-side; keep it
    // visible (it is a real saved song) but give it an id nothing will mistake
    // for a stream. `savedIsPlayable` is how callers tell the difference.
    id: videoId ?? entry.keys[0],
    item_id: entry.item_id,
    title: entry.title,
    artist: entry.artist ?? '',
    album: entry.album,
    album_artist: entry.album_artist,
    track_number: entry.track_number,
    disc_number: entry.disc_number,
    year: entry.year,
    duration: entry.duration,
    cover: entry.thumbnail,
    // The day you claimed the song, carried onto the track so a save and a
    // download can be ordered against each other at all.
    added_at: entry.added_at ?? null,
    source: 'preview',
    // Carry the saved identity, so the Deezer/search row this came from still
    // recognises itself as playing once the preview starts.
    originKeys: entry.keys,
  };
}

/** Can this saved song actually be streamed right now? False while a catalog
 * row saved without ever being played is still waiting on its server-side
 * resolve. */
export function savedIsPlayable(entry: SavedEntry, track: Track): boolean {
  return track.source !== 'preview' || savedVideoId(entry) !== null;
}
