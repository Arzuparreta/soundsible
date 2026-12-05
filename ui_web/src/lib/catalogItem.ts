import { catalogTrack, itemArtist, releasePosition } from './catalogTrack';
export { catalogReleaseEvidence } from './catalogTrack';
import { catalogMusic } from './musicNavigation';
import { createSignal } from 'solid-js';
import { api } from './api';
import { toast } from './toast';
import { t } from './i18n';
import { guardDjPick } from './djErrand';
import { actions, isPlayingItem, ownedTrackForItem, state } from '../stores';
import { player } from '../stores/player';
import { catalogItemKeys } from './playbackIdentity';
import type { CatalogItem, Track } from '../types/music';
import type { ContextTrack, PlaybackContextDescriptor } from './playbackQueue';

export { itemArtist, catalogPreviewId } from './catalogTrack';
/**
 * The track a catalog row plays. A file the library holds wins over a stream,
 * by the same identity rule that marks the row as downloaded: the row may know
 * the file only through a linked video or the entry it was saved as.
 */
export function itemToTrack(item: CatalogItem): Track | null {
  const direct = catalogTrack(item, state.library);
  if (direct && direct.source !== 'preview') return direct;
  const owned = ownedTrackForItem(item);
  if (!owned || owned.source === 'preview') return direct;
  return item.raw?.recommendation ? { ...owned, recommendation: item.raw.recommendation } : owned;
}

/** Catalog row currently being matched to a YouTube video, if any. Read it in a
 * tracking scope to put a spinner on exactly the row that was tapped. */
const [resolvingItemId, setResolvingItemId] = createSignal<string | null>(null);
export { resolvingItemId };

let resolveAborter: AbortController | undefined;

/** Drop any in-flight resolve (route teardown). */
export function cancelCatalogResolve(): void {
  resolveAborter?.abort();
  resolveAborter = undefined;
  setResolvingItemId(null);
}

/**
 * Play a catalog row, resolving it to a YouTube video first if needed.
 *
 * Deezer/MusicBrainz rows carry no video id, so playing one costs a server-side
 * search. Three properties matter, and every surface that plays catalog rows
 * gets them from here rather than reimplementing them:
 *
 * - **Idempotent.** Tapping the row that is already resolving does nothing.
 * - **Last click wins.** A new pick aborts the previous resolve, so a slow
 *   first choice cannot hijack playback seconds after the user moved on.
 * - **Visible.** `resolvingItemId` marks the row, so the wait shows up under
 *   the finger instead of as a toast.
 *
 * With `queue`, the row plays from its own place in it and the whole of the
 * queue becomes the context, in its order: the rows before it are what
 * "previous" goes back to, the rows after it are what follows. Rows that still
 * need matching keep their place as references the player matches shortly
 * before it reaches them — only the row that was tapped is matched up front.
 * Without `queue` the row is a selection of its own.
 */
export async function playCatalogItem(
  item: CatalogItem,
  queue?: CatalogItem[],
  context?: PlaybackContextDescriptor,
): Promise<void> {
  const artist = itemArtist(item);
  if (!artist || !item.title) return;

  const play = (track: Track) => {
    if (!queue) {
      player().actions.playTrack(track);
      return;
    }
    const { tracks, index } = catalogContext(queue, item, track);
    player().actions.playFrom(tracks, index, { context });
  };

  const existing = itemToTrack(item);
  if (existing) {
    cancelCatalogResolve();
    play(existing);
    return;
  }

  if (resolvingItemId() === item.id) return;
  resolveAborter?.abort();
  resolveAborter = new AbortController();
  const signal = resolveAborter.signal;
  const pickIsCurrent = guardDjPick();
  setResolvingItemId(item.id);
  try {
    const track = await resolveCatalogTrack(item, signal);
    if (signal.aborted || !pickIsCurrent()) return;
    if (!track) throw new Error('not-found');
    play(track);
  } catch (err) {
    if (signal.aborted || !pickIsCurrent() || (err instanceof Error && err.name === 'AbortError')) return;
    toast.error(t('search.noPreview'));
  } finally {
    if (!signal.aborted) setResolvingItemId(null);
  }
}

/**
 * A catalog row as a context song: playable when it already is, otherwise a
 * reference in its place that the player matches before reaching it. Rows that
 * name no song at all — no artist, no title — cannot become either.
 */
export function catalogContextTrack(item: CatalogItem): ContextTrack | null {
  const playable = itemToTrack(item);
  if (playable) return playable;
  const artist = itemArtist(item);
  if (!artist || !item.title) return null;
  const music = catalogMusic(item);
  return {
    id: `pending:${item.id}`,
    title: item.title,
    artist,
    album: item.album,
    artists: item.raw?.artists,
    album_artist: item.raw?.album_artist,
    ...releasePosition(item),
    deezer_artist_id: music.deezerArtistId,
    deezer_album_id: music.deezerAlbumId,
    duration: item.duration,
    cover: item.cover,
    source: 'preview',
    originKeys: catalogItemKeys(item),
    recommendation: item.raw?.recommendation,
    item_id: item.item_id ?? undefined,
    pendingResolve: { catalogItemId: item.id, ...catalogRecordingQuery(item, artist) },
  };
}

/**
 * The context a tapped catalog row plays in, and where in it the row sits.
 *
 * Found by reference first — the surfaces hand over the very row from the list
 * they rendered — and by id after that. A row that is not in the list at all
 * still plays, first, ahead of the list.
 */
export function catalogContext(
  queue: CatalogItem[],
  item: CatalogItem,
  track: Track,
): { tracks: ContextTrack[]; index: number } {
  let position = queue.indexOf(item);
  if (position === -1) position = queue.findIndex((row) => row.id === item.id);
  const tracks: ContextTrack[] = [];
  let index = 0;
  if (position === -1) tracks.push(track);
  queue.forEach((row, rowIndex) => {
    if (rowIndex === position) {
      index = tracks.length;
      tracks.push(track);
      return;
    }
    const song = catalogContextTrack(row);
    if (song) tracks.push(song);
  });
  return { tracks, index };
}

export function catalogRecordingQuery(item: CatalogItem, artist = itemArtist(item)) {
  return {
    artist,
    title: item.title,
    duration: item.duration,
    ...(item.external_ids && Object.keys(item.external_ids).length ? { external_ids: item.external_ids } : {}),
    ...(item.recording_ambiguous ? { recording_ambiguous: true } : {}),
  };
}

/** One resolution path for individual and collection actions in every surface. */
export async function resolveCatalogTrack(item: CatalogItem, signal?: AbortSignal): Promise<Track | null> {
  const immediate = itemToTrack(item);
  if (immediate) return immediate;
  const artist = itemArtist(item);
  if (!artist || !item.title) return null;
  const resolved = await api.resolveCatalogItem(catalogRecordingQuery(item, artist), signal);
  if (signal?.aborted || !resolved.video_id) return null;
  actions.linkCatalogItem(item.id, resolved.video_id);
  // The engine knows the row as a song this library already holds as a file.
  const held = resolved.item_id ? state.library.find(track => track.item_id === resolved.item_id) : undefined;
  if (held) return item.raw?.recommendation ? { ...held, recommendation: item.raw.recommendation } : held;
  const music = catalogMusic(item);
  return {
    id: resolved.video_id, item_id: resolved.item_id ?? item.item_id ?? undefined, title: item.title, artist, album: item.album, artist_is_channel: false,
    artists: item.raw?.artists, album_artist: item.raw?.album_artist, ...releasePosition(item),
    deezer_artist_id: music.deezerArtistId, deezer_album_id: music.deezerAlbumId,
    duration: item.duration, cover: item.cover, source: 'preview', originKeys: catalogItemKeys(item),
    recommendation: item.raw?.recommendation,
  };
}

export async function useCatalogCollection(items: CatalogItem[], label: string, purpose: 'reference' | 'request' | 'change' | 'start', beforeQueueId?: string, isCurrent: () => boolean = () => true, reservedEpoch?: number, onChangeStarted?: () => void): Promise<boolean> {
  const pickIsCurrent = guardDjPick();
  const epoch = reservedEpoch ?? ((purpose === 'change' || purpose === 'start') ? player().actions.beginAutoSessionChange() : player().actions.autoSessionToken());
  const progress = toast.loading(t('collection.resolving'));
  const tracks: Track[] = [];
  const failed: string[] = [];
  for (let offset = 0; offset < items.length; offset += 3) {
    if (!player().autoMode.active || player().actions.autoSessionToken() !== epoch || !isCurrent() || !pickIsCurrent()) { progress.dismiss(); return false; }
    const batch = await Promise.all(items.slice(offset, offset + 3).map(async (item) => {
      try {
        const track = await resolveCatalogTrack(item);
        if (track) return track;
      } catch { /* Keep the rest of the collection and report the missing title. */ }
      failed.push(item.title);
      return null;
    }));
    tracks.push(...batch.filter((track): track is Track => track !== null));
  }
  if (!player().autoMode.active || player().actions.autoSessionToken() !== epoch || !isCurrent() || !pickIsCurrent()) { progress.dismiss(); return false; }
  progress.dismiss();
  if (purpose === 'start' || purpose === 'change') {
    if (failed.length) toast.error(t('musicExplorer.collectionFailed', { titles: failed.join(', ') }));
    if (!tracks.length) return false;
    if (purpose === 'start') return player().actions.startDjSelection(tracks, label);
    const changing = player().actions.changeAutoSession(tracks, label);
    onChangeStarted?.();
    return changing;
  }
  if (purpose === 'request') await player().actions.placeAutoTracks(tracks, beforeQueueId);
  else if (tracks.length) player().actions.addAutoSource(tracks, label);
  if (failed.length) toast.error(t('musicExplorer.collectionFailed', { titles: failed.join(', ') }));
  else if (purpose === 'reference' && tracks.length) toast.success(t('autoMode.source.added', { title: label }));
  return tracks.length > 0 && isCurrent() && player().actions.autoSessionToken() === epoch;
}

/** Whether a catalog row is mid-flight — being matched, or matched and buffering.
 * Both read the same to a listener: it is working. */
export function itemBusy(item: CatalogItem): boolean {
  if (resolvingItemId() === item.id) return true;
  return player().playback.isLoading && isPlayingItem(item);
}
