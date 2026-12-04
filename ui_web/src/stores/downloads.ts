/**
 * The download queue as the engine reports it, and what the UI derives from it.
 *
 * `applyDownloadEvent` runs on every `downloader_update` frame — several times
 * a second per active download — so its writes go through the store's path API
 * rather than rebuilding the queue array.
 */

import { batch, createMemo, createRoot } from 'solid-js';
import { unwrap } from 'solid-js/store';
import { setState, state } from './core';
import { syncLibrarySoon } from './library';
import { t as tr } from '../lib/i18n';
import type { DownloadState } from '../lib/downloadProgress';
import type { CompletedDownload, DownloadEvent, DownloadQueueItem } from '../types/download';

const recentTimers = new Set<ReturnType<typeof setTimeout>>();
export function clearDownloadTimers(): void {
  for (const timer of recentTimers) clearTimeout(timer);
  recentTimers.clear();
}

/** Push a "just finished" entry to the recent strip and auto-expire it. */
export function addRecentCompleted(entry: CompletedDownload): void {
  if (state.downloads.recent.some((r) => r.id === entry.id)) return;
  setState('downloads', 'recent', (r) => [entry, ...r].slice(0, 5));
  const timer = setTimeout(() => {
    recentTimers.delete(timer);
    setState('downloads', 'recent', (r) => r.filter((x) => x.id !== entry.id));
  }, 5000);
  recentTimers.add(timer);
}

/** Ids the socket changed, one set per queue snapshot still in flight. */
const snapshotsInFlight = new Set<Set<string>>();

/**
 * Start fetching a whole-queue snapshot. The engine computes it when the
 * request arrives, so a row the socket updates before the response lands is
 * newer in the store than in the snapshot: an episode whose download failed
 * at once had its `failed` event overwritten by the `pending` row of the
 * reload its own enqueue had started, and stayed "Downloading" until the
 * page was reloaded. `apply` keeps those rows as the socket left them.
 */
export function beginQueueSnapshot(): { apply(queue: DownloadQueueItem[]): DownloadQueueItem[]; end(): void } {
  const touched = new Set<string>();
  snapshotsInFlight.add(touched);
  return {
    apply(queue) {
      if (!touched.size) return queue;
      const live = new Map(unwrap(state.downloads.queue).map((item) => [item.id, item]));
      const merged: DownloadQueueItem[] = [];
      for (const item of queue) {
        if (!touched.has(item.id)) merged.push(item);
        // Absent from the live queue: the socket reported it completed.
        else if (live.has(item.id)) merged.push({ ...item, ...live.get(item.id) });
      }
      const listed = new Set(queue.map((item) => item.id));
      for (const id of touched) {
        const row = live.get(id);
        if (row && !listed.has(id)) merged.push({ ...row });
      }
      return merged;
    },
    end() { snapshotsInFlight.delete(touched); },
  };
}

/** Merge one `downloader_update` socket payload into the live queue. Mirrors the
 * legacy `mergeDownloaderEvent`: completed items leave the queue; unknown ids are
 * appended (covers events that arrive before the initial seed). */
export function applyDownloadEvent(detail: DownloadEvent): void {
  const { id, status, track, ...rest } = detail;
  if (!id) return;
  for (const touched of snapshotsInFlight) touched.add(id);
  if (status === 'completed') {
    const finished = state.downloads.queue.find((i) => i.id === id);
    const videoId = rest.video_id ?? finished?.video_id ?? (typeof track?.youtube_id === 'string' ? track.youtube_id : undefined);
    const identityKeys = rest.identity_keys ?? finished?.identity_keys;
    const song = rest.song_str ?? finished?.song_str;
    batch(() => {
      setState('downloads', 'queue', (q) => q.filter((i) => i.id !== id));
      if ((videoId || song || identityKeys?.length) && !state.downloads.landing.some((i) => i.id === id)) {
        setState('downloads', 'landing', (l) => [...l, {
          id, status, video_id: videoId, song_str: song, identity_keys: identityKeys, progress_percent: 100,
        }]);
      }
    });
    addRecentCompleted({
      id,
      title: track?.title ?? finished?.display_title ?? finished?.podcast_title ?? tr('toast.trackFallback'),
      artist: track?.artist ?? finished?.display_artist ?? finished?.podcast_show_title ?? '',
    });
    // A completed download is emitted by the server *after* it has written the
    // new track to library.json (see shared/api/__init__.py), so the library is
    // already authoritative here. Refresh it instead of waiting on the
    // `library_updated` file-watcher event, which has a 2s debounce and can miss
    // or coalesce filesystem events — that lag is why a freshly downloaded track
    // wouldn't show up until the user re-entered the Library view.
    //
    // Coalesced: `syncLibrary` alone allows one in-flight plus one queued, so a
    // twelve-track album still issued several full-library round trips while
    // the device was decoding audio.
    void syncLibrarySoon();
    return;
  }
  const index = state.downloads.queue.findIndex((item) => item.id === id);
  if (index === -1) {
    setState('downloads', 'queue', state.downloads.queue.length, {
      id,
      status: status ?? 'pending',
      ...rest,
    } as DownloadQueueItem);
    return;
  }
  // Progress events arrive several times a second per active download. Copying
  // the queue and respreading the row on each one re-ran every subscriber to
  // `downloads.queue`; a path write touches only the row that moved.
  setState('downloads', 'queue', index, {
    ...rest,
    status: status ?? state.downloads.queue[index].status,
  });
}

/**
 * Every download a song or an episode can be waiting on, by the identities the
 * queue carries, including the original catalog keys and episode enclosure.
 * Queued, downloading and landing items only — a failed or interrupted one is
 * not in flight, so its song offers the arrow again rather than spinning.
 *
 * The values are the store's own rows, so a progress write reaches only the
 * controls that read that row's percent. The index itself rebuilds when an
 * item joins, leaves or changes status, not on every progress frame.
 */
const inFlightIndex = createRoot(() => createMemo(() => {
  const index = new Map<string, DownloadQueueItem>();
  const add = (item: DownloadQueueItem) => {
    for (const key of item.identity_keys ?? []) index.set(key, item);
    if (item.video_id) index.set(`yt:${item.video_id}`, item);
    if (item.song_str) index.set(`url:${item.song_str}`, item);
  };
  for (const item of state.downloads.landing) add(item);
  for (const item of state.downloads.queue) {
    if (item.status === 'pending' || item.status === 'downloading') add(item);
  }
  return index;
}));

const requesting: DownloadState = { status: 'pending' };

/** Real queue progress wins over an outstanding request on any of its keys. */
export function downloadInFlight(keys: readonly string[]): DownloadState | null {
  const index = inFlightIndex();
  for (const key of keys) {
    const item = index.get(key);
    if (item) return item;
  }
  return keys.some(key => state.downloads.requesting[key]) ? requesting : null;
}

/** Show work from the tap through the handoff to the engine. The token scopes
 * cleanup and late answers to the action that reserved these keys. */
export async function withDownloadRequest<T>(keys: readonly string[], work: (current: () => boolean) => Promise<T>): Promise<T | undefined> {
  if (!keys.length || downloadInFlight(keys)) return;
  const token = Symbol();
  const current = () => state.downloads.requesting[keys[0]] === token;
  batch(() => {
    for (const key of keys) setState('downloads', 'requesting', key, token);
  });
  try {
    return await work(current);
  } finally {
    if (current()) batch(() => {
      for (const key of keys) setState('downloads', 'requesting', key, undefined);
    });
  }
}

/** Very short jobs can finish before the first queue read. Look for their
 * file before removing the request's feedback in that case. */
export async function refreshAfterEnqueue(loadQueue: () => Promise<boolean>, current: () => boolean, id?: string): Promise<void> {
  await loadQueue();
  if (current() && id && !state.downloads.queue.some(item => item.id === id)) await syncLibrarySoon();
}

/** The download in flight for a podcast episode, by its enclosure URL. */
export const downloadForEpisode = (enclosureUrl: string | undefined): DownloadState | null =>
  enclosureUrl ? downloadInFlight([`url:${enclosureUrl}`]) : null;

/** Reactive download tallies — call inside a tracking scope (createMemo). */
export function downloadCounts(): { active: number; failed: number } {
  let active = 0;
  let failed = 0;
  for (const i of state.downloads.queue) {
    if (i.status === 'failed' || i.status === 'interrupted') failed++;
    else active++;
  }
  return { active, failed };
}
