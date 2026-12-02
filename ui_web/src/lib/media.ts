import { playerPlatform } from './playerPlatform';
import { batch, createSignal } from 'solid-js';
import { createStore, reconcile } from 'solid-js/store';
import { apiOrigin, mediaOrigin, artworkUrl } from './config';
import { previewFallbacks, rejectedPreviews } from './artworkHints';
import { ROW_ARTWORK, podcastArtworkCandidates, sizedPodcastArtwork } from './podcastArtwork';
export { artworkFallback, rejectPreviewArtwork } from './artworkHints';

interface ArtworkMetadata {
  id: string;
  artwork_revision?: string;
  artwork_width?: number;
  artwork_height?: number;
  artwork_scope?: string;
}
const [previewArtwork, setPreviewArtwork] = createSignal<Record<string, { url: string; width: number; height: number }>>({});
export function registerPreviewArtwork(id: string, art?: { url: string; width: number; height: number }): void {
  if (!art || !Number.isFinite(art.width) || !Number.isFinite(art.height) || art.width <= 0 || art.height <= 0 || rejectedPreviews.has(art.url) || previewArtwork()[id]?.url === art.url) return;
  setPreviewArtwork(previous => Object.fromEntries([...Object.entries(previous).filter(([key]) => key !== id), [id, art]].slice(-256)));
}
function previewCover(id: string, fallback?: string): string | undefined {
  const best = previewArtwork()[id];
  if (!best || !fallback || best.url === fallback || rejectedPreviews.has(best.url)) return artworkUrl(fallback);
  try {
    const old = new URL(fallback);
    if (!['img.youtube.com', 'i.ytimg.com'].includes(old.hostname)) return artworkUrl(fallback);
    const match = old.pathname.match(/^\/vi(?:_webp)?\/([A-Za-z0-9_-]{11})\/(maxresdefault|hq720|sddefault|hqdefault|mqdefault|default)\.(?:jpg|webp)$/);
    const candidate = new URL(best.url);
    if (!match || match[1] !== id || candidate.protocol !== 'https:' || candidate.username || candidate.password || !['img.youtube.com', 'i.ytimg.com'].includes(candidate.hostname)
        || !candidate.pathname.startsWith(`/vi/${id}/`) && !candidate.pathname.startsWith(`/vi_webp/${id}/`)) return artworkUrl(fallback);
    const floor = ({ maxresdefault: 720, hq720: 720, sddefault: 480, hqdefault: 360, mqdefault: 180, default: 90 } as Record<string, number>)[match[2]];
    if (Math.min(best.width, best.height) <= floor) return artworkUrl(fallback);
    previewFallbacks.set(best.url, fallback);
    if (previewFallbacks.size > 256) previewFallbacks.delete(previewFallbacks.keys().next().value!);
    return best.url;
  } catch { return artworkUrl(fallback); }
}
const [artworkMetadata, setArtworkMetadata] = createStore<Record<string, ArtworkMetadata>>({});
const artworkFields = (track: ArtworkMetadata): ArtworkMetadata => ({
  id: track.id, artwork_revision: track.artwork_revision, artwork_width: track.artwork_width,
  artwork_height: track.artwork_height, artwork_scope: track.artwork_scope,
});
const MAX_URL_CACHE = 2048;
const coverUrlCache = new Map<string, string>();
const candidatesCache = new Map<string, string | undefined>();

function rememberUrl<V>(cache: Map<string, V>, key: string, value: V): V {
  if (cache.size >= MAX_URL_CACHE) cache.delete(cache.keys().next().value!);
  cache.set(key, value);
  return value;
}

export function registerArtworkMetadata(tracks: ArtworkMetadata[]): void {
  coverUrlCache.clear();
  candidatesCache.clear();
  setArtworkMetadata(reconcile(Object.fromEntries(tracks.map(track => [track.id, artworkFields(track)]))));
  if (!tracks.length) { setPreviewArtwork({}); previewFallbacks.clear(); rejectedPreviews.clear(); }
}

/** Apply accepted delta metadata without rebuilding entries for every track. */
export function patchArtworkMetadata(tracks: ArtworkMetadata[], removed: string[]): void {
  if (!tracks.length && !removed.length) return;
  coverUrlCache.clear();
  candidatesCache.clear();
  batch(() => {
    for (const id of removed) setArtworkMetadata(id, undefined!);
    for (const track of tracks) setArtworkMetadata(track.id, reconcile(artworkFields(track)));
  });
}

export function artworkCandidates(src?: string | null): string | undefined {
  if (!src) return undefined;
  const origin = mediaOrigin();
  const cacheKey = `${origin}|${src}`;
  if (candidatesCache.has(cacheKey)) return candidatesCache.get(cacheKey);
  const podcast = podcastArtworkCandidates(src);
  if (podcast) return rememberUrl(candidatesCache, cacheKey, podcast);
  const base = `${origin}/api/static/cover/`;
  if (!src.startsWith(base)) return rememberUrl(candidatesCache, cacheKey, undefined);
  const [identity, query = ''] = src.slice(base.length).split('?');
  const id = decodeURIComponent(identity);
  const meta = artworkMetadata[id];
  const cap = meta?.artwork_width && meta?.artwork_height
    ? Math.min(meta.artwork_width, meta.artwork_height) : 1280;
  const seen = new Set<number>();
  const result = [160, 320, 640, 960, 1280].flatMap(size => {
    const actual = Math.min(size, cap);
    if (seen.has(actual)) return [];
    seen.add(actual);
    const params = new URLSearchParams(query);
    params.set('size', String(size));
    params.set('fit', 'square');
    if (meta?.artwork_revision) params.set('rev', meta.artwork_revision);
    return [`${base}${identity}?${params} ${actual}w`];
  }).join(', ');
  return rememberUrl(candidatesCache, cacheKey, result);
}

interface TrackMediaIdentity {
  unavailable?: boolean;
  id: string;
  youtube_id?: string | null;
  source?: 'preview';
}

/** Bumped after a cover edit so `coverUrl` busts the browser image cache. */
const [coverVersion, setCoverVersion] = createSignal(0);
export const bustCovers = (): void => {
  coverUrlCache.clear();
  candidatesCache.clear();
  setCoverVersion((n) => n + 1);
};

/** Cover art for a library track (same-origin engine endpoint). Reads the
 * cover-version signal so thumbnails refresh reactively after a cover change.
 * Pass `size: 'thumb'` from list/grid rows to get a small resized JPEG instead
 * of the (often multi-MB) embedded original — full size stays the default for
 * now-playing/edit views. */
export const coverUrl = (id: string, size?: 'thumb'): string => {
  const deviceCover = import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY && playerPlatform()?.coverUrl;
  if (deviceCover) return deviceCover(id);
  const v = coverVersion();
  const origin = mediaOrigin();
  const cacheKey = `${origin}|${v}|${id}|${size ?? ''}`;
  const cached = coverUrlCache.get(cacheKey);
  if (cached !== undefined) return cached;
  const revision = artworkMetadata[id]?.artwork_revision;
  const scope = artworkMetadata[id]?.artwork_scope;
  const params = [scope ? `scope=${scope}` : '', size ? `size=${size}` : '', revision ? `rev=${revision}` : '', v ? `v=${v}` : ''].filter(Boolean).join('&');
  return rememberUrl(coverUrlCache, cacheKey, `${origin}/api/static/cover/${encodeURIComponent(id)}${params ? `?${params}` : ''}`);
};

interface TrackCoverIdentity {
  id: string;
  cover?: string;
  source?: 'preview';
}

/**
 * Artwork for a track, wherever that artwork actually lives.
 *
 * A song you saved but never downloaded is not a library track: it has no row
 * the engine knows about, so `/api/static/cover/<its id>` is a question about
 * something that has never existed and the answer is a placeholder at best.
 * Its artwork comes from the collection snapshot or the online source's
 * thumbnail. For a downloaded file the engine serves its artwork or the
 * shipped placeholder.
 *
 * This fork used to be written out at every call site — grids, rows, pickers —
 * and the playlist surfaces were simply the ones that never got the copy, so a
 * playlist opening on a saved-only song showed a blank card while the same song
 * drew fine one screen away. Same reasoning as `coverGradient` in `lib/cover.ts`:
 * one rule, one place. `playbackYoutubeId` below is its audio-side twin.
 *
 * Pass `size: 'thumb'` from list/grid rows; full size is for now-playing and
 * edit views. A preview's thumbnail is already small and has no size variants,
 * except a podcast episode's, which the engine draws at the size asked for.
 */
export const trackCoverUrl = (track: TrackCoverIdentity, size?: 'thumb'): string | undefined =>
  track.source === 'preview'
    ? (size === 'thumb' ? artworkUrl(sizedPodcastArtwork(track.cover, ROW_ARTWORK)) : previewCover(track.id, track.cover)) || undefined
    : coverUrl(track.id, size);

/** Whether a track has any artwork to show. Defined in terms of
 * `trackCoverUrl` rather than restating the rule, so the two cannot drift:
 * "has art" is exactly "asking for the art yields a URL". */
export const hasCoverArt = (track: TrackCoverIdentity): boolean =>
  trackCoverUrl(track) !== undefined;

/**
 * Audio stream for a library track.
 *
 * The URL for a track is the same every time it is played, and that is a
 * requirement rather than a detail. A media URL is a cache key: tagging each
 * play with its own attempt id — as this did, to make server and client
 * telemetry easy to join — gave every play a key nothing had ever seen, so the
 * browser could not reuse a byte of what it already had. Downloaded music was
 * re-fetched in full on every play, which on a LAN is invisible and over a
 * remote link is seconds of staring at a spinner. The engine sends an `ETag`
 * and answers a conditional request with a 304 in about a millisecond; keeping
 * the URL stable is what lets any of that happen.
 *
 * Telemetry is joined on the track and the clock instead. See
 * `scripts/playback_report.py`.
 */
export const streamUrl = (id: string): string =>
  `${apiOrigin()}/api/static/stream/${encodeURIComponent(id)}`;

/** Preview audio stream for a not-yet-downloaded YouTube video (Discover).
 * Stable for the same reason as `streamUrl`, and it matters at least as much
 * here: a preview the engine already cached to disk should never be proxied
 * twice. */
export const previewUrl = (videoId: string): string =>
  `${apiOrigin()}/api/preview/stream/${encodeURIComponent(videoId)}`;

/**
 * Return the YouTube identity used by playback for this track.
 *
 * Preview tracks are already resolved: their `id` is the exact video id sent
 * to `/api/preview/stream`. Some preview payloads also carry a `youtube_id`,
 * but it may describe an earlier seed or catalog row, so it must never take
 * precedence over the id that is actually playing.
 */
export const playbackYoutubeId = (track: TrackMediaIdentity): string | null =>
  track.unavailable ? null : track.source === 'preview' ? track.id : track.youtube_id || null;

/** Tokenized podcast episode stream (token minted via api.podcastPeek). */
export const podcastStreamUrl = (token: string): string =>
  `${apiOrigin()}/api/podcasts/stream/${encodeURIComponent(token)}`;
