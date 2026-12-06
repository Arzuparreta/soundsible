import type { Track } from '../types/music';

/**
 * What NORMAL playback does once the listener's requests and collection run
 * out. The three kinds exclude each other: `off` stops there, `follow` is
 * Autoplay (similar music behind the collection) and `fixed` is Radio, which
 * replaces the collection with music generated from its seed. `null` in the
 * store means no choice this session, so the account's Autoplay default
 * applies. The names are the `playbackSession` v1 wire names.
 */
export type ContinuationKind = 'off' | 'follow' | 'fixed';
export type FixedContinuation = { kind: 'fixed'; seed: Track };
export type Continuation = { kind: 'off' | 'follow' } | FixedContinuation;

/** The Autoplay switch. Radio starts from a song's menu and has its own Stop. */
export type ContinuationSelection = { kind: 'off' | 'follow' };

export function fixedContinuation(track: Track): FixedContinuation {
  const { id, title, artist, album, duration, source, item_id, youtube_id, discovery_youtube_id } = track;
  return { kind: 'fixed', seed: { id, title, artist, album, duration, source, item_id, youtube_id, discovery_youtube_id } };
}

export function readContinuation(value: unknown): Continuation | null {
  if (!value || typeof value !== 'object') return null;
  const { kind, seed } = value as { kind?: string; seed?: Partial<Track> & { track_id?: string } };
  if (kind === 'off' || kind === 'follow') return { kind };
  if (kind !== 'fixed' || typeof seed?.id !== 'string' || !seed.id || seed.id.length > 512
      || typeof seed.title !== 'string' || typeof seed.artist !== 'string') return null;
  return fixedContinuation({
    id: seed.id, title: seed.title.slice(0, 512), artist: seed.artist.slice(0, 512),
    source: seed.source === 'preview' || (!seed.track_id && seed.youtube_id === seed.id) ? 'preview' : undefined,
    album: typeof seed.album === 'string' ? seed.album.slice(0, 512) : undefined,
    duration: typeof seed.duration === 'number' && Number.isFinite(seed.duration) ? seed.duration : undefined,
    item_id: typeof seed.item_id === 'string' ? seed.item_id.slice(0, 512) : undefined,
    youtube_id: typeof seed.youtube_id === 'string' ? seed.youtube_id.slice(0, 512) : undefined,
    discovery_youtube_id: typeof seed.discovery_youtube_id === 'string' ? seed.discovery_youtube_id.slice(0, 512) : undefined,
  });
}

export function continuationKind(override: Continuation | null | undefined, defaultEnabled: boolean): ContinuationKind {
  return override?.kind ?? (defaultEnabled ? 'follow' : 'off');
}
