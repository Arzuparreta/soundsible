import type { Track } from '../types/music';

export type ContinuationKind = 'off' | 'follow' | 'fixed';
export type FixedContinuation = { kind: 'fixed'; seed: Track };
export type Continuation = { kind: 'off' | 'follow' } | FixedContinuation;

/** A queue choice may pin only the occurrence the listener saw playing. */
export type ContinuationSelection = { kind: 'off' | 'follow' } | { kind: 'fixed'; queueId: string };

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
