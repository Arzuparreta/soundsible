import { playbackYoutubeId } from './media';
import { isPodcastTrack } from './track';
import { cleanTrackShareText, trackShareCapsule, trackSharePolicy, validTrackShareDuration } from './trackSharePolicy.generated';

export const SOUNDSIBLE_SHARE_BRIDGE =
  import.meta.env.VITE_SOUNDSIBLE_SHARE_BRIDGE ||
  trackSharePolicy.bridge;

const VIDEO_ID = new RegExp(`^${trackSharePolicy.video}$`);
const CAPSULE = /^[A-Za-z0-9_-]+$/;
const MAX_CAPSULE_BYTES = trackSharePolicy.byteLimit;

export interface SharedTrack {
  id: string;
  title: string;
  artist?: string;
  album?: string;
  duration?: number;
  youtube_id?: string | null;
  source?: 'preview';
  unavailable?: boolean;
  media_kind?: string | null;
  podcast_episode_guid?: string | null;
}

export interface TrackShareCapsuleV1 {
  v: typeof trackSharePolicy.version;
  kind: typeof trackSharePolicy.kind;
  yt: string;
  title: string;
  artist: string;
  album?: string;
  duration?: number;
}

function isCapsule(value: unknown): value is TrackShareCapsuleV1 {
  if (!value || typeof value !== 'object') return false;
  const c = value as Record<string, unknown>;
  if (c.v !== trackSharePolicy.version || c.kind !== trackSharePolicy.kind || typeof c.yt !== 'string' || !VIDEO_ID.test(c.yt)) return false;
  if (!cleanTrackShareText(c.title) || typeof c.artist !== 'string' || c.artist.trim().length > trackSharePolicy.textLimit) return false;
  if (c.album !== undefined && !cleanTrackShareText(c.album)) return false;
  if (c.duration !== undefined && !validTrackShareDuration(c.duration)) return false;
  return Object.keys(c).every((key) =>
    ['v', 'kind', 'yt', 'title', 'artist', 'album', 'duration'].includes(key),
  );
}

export function capsuleForTrack(track: SharedTrack): TrackShareCapsuleV1 | null {
  return trackShareCapsule(
    playbackYoutubeId(track), track.unavailable === true, isPodcastTrack(track),
    track.title, track.artist, track.album, track.duration,
  );
}

export function encodeTrackCapsule(capsule: TrackShareCapsuleV1): string {
  if (!isCapsule(capsule)) throw new Error('Invalid Soundsible track capsule');
  const bytes = new TextEncoder().encode(JSON.stringify(capsule));
  if (bytes.byteLength > MAX_CAPSULE_BYTES) throw new Error('Soundsible track capsule is too large');
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

export function decodeTrackCapsule(encoded: string): TrackShareCapsuleV1 | null {
  if (!encoded || encoded.length > MAX_CAPSULE_BYTES * 2 || !CAPSULE.test(encoded)) return null;
  try {
    const base64 = encoded.replace(/-/g, '+').replace(/_/g, '/');
    const binary = atob(base64 + '='.repeat((4 - (base64.length % 4)) % 4));
    const bytes = Uint8Array.from(binary, (char) => char.charCodeAt(0));
    if (bytes.byteLength > MAX_CAPSULE_BYTES) return null;
    const value = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    return isCapsule(value) ? value : null;
  } catch {
    return null;
  }
}

export function shareUrlForTrack(track: SharedTrack): string | null {
  const capsule = capsuleForTrack(track);
  if (!capsule) return null;
  const base = SOUNDSIBLE_SHARE_BRIDGE.endsWith('/')
    ? SOUNDSIBLE_SHARE_BRIDGE
    : `${SOUNDSIBLE_SHARE_BRIDGE}/`;
  try { return `${base}#t=${encodeTrackCapsule(capsule)}`; }
  catch { return null; }
}

export function sharedCapsuleFromSearch(search: string): { encoded: string; capsule: TrackShareCapsuleV1 } | null {
  const encoded = new URLSearchParams(search).get('shared') || '';
  const capsule = decodeTrackCapsule(encoded);
  return capsule ? { encoded, capsule } : null;
}

export function sharedCapsuleFromHash(hash: string): { encoded: string; capsule: TrackShareCapsuleV1 } | null {
  const queryAt = hash.indexOf('?');
  return queryAt < 0 ? null : sharedCapsuleFromSearch(hash.slice(queryAt));
}

export function soundsiblePlayerBase(): string | null {
  if (typeof window === 'undefined' || /\/player\/desktop\/(?:$|[?#])/.test(window.location.href)) return null;
  const marker = '/player/';
  const index = window.location.pathname.indexOf(marker);
  if (index < 0) return null;
  return `${window.location.origin}${window.location.pathname.slice(0, index + marker.length)}`;
}

export function associationUrl(): string | null {
  const player = soundsiblePlayerBase();
  if (!player) return null;
  const bridge = SOUNDSIBLE_SHARE_BRIDGE.endsWith('/')
    ? SOUNDSIBLE_SHARE_BRIDGE
    : `${SOUNDSIBLE_SHARE_BRIDGE}/`;
  // Back to the submenu the association was started from, not the index.
  const returnTo = `${player}#/settings/devices`;
  return `${bridge}#register=${encodeURIComponent(player)}&return=${encodeURIComponent(returnTo)}`;
}
