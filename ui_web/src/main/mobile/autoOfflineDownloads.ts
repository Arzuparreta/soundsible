import { trackKeys } from '../../lib/playbackIdentity';
import type { DownloadEvent } from '../../types/download';
import type { Track } from '../../types/music';
import { acquiredMusic, type OfflineItem } from './offline';

export interface AutoOfflineTrackerDeps {
  enabled: () => boolean;
  canStartNow?: () => boolean;
  existingItems: () => readonly OfflineItem[];
  prepare: (tracks: Track[]) => void;
}

function keysForTrack(track: Track): string[] {
  const keys = new Set<string>(trackKeys(track));
  if (track.id) keys.add(`track:${track.id}`);
  return [...keys].filter(Boolean);
}

function asTrack(track: DownloadEvent['track']): Track | null {
  if (!track || typeof track.id !== 'string' || !track.id) return null;
  return track as Track;
}

function keysForEvent(detail: DownloadEvent): string[] {
  const keys = new Set<string>();
  for (const key of detail.identity_keys ?? []) if (key) keys.add(key);
  if (detail.video_id) keys.add(`yt:${detail.video_id}`);
  if (detail.song_str) keys.add(`url:${detail.song_str}`);
  const track = asTrack(detail.track);
  if (track) {
    for (const key of keysForTrack(track)) keys.add(key);
  }
  return [...keys];
}

function isPreparedOrPending(item: OfflineItem): boolean {
  return item.state === 'ready' || item.state === 'queued' || item.state === 'downloading';
}

/**
 * Tracks downloads initiated from Android and automatically queues local offline
 * copies once the server acquires the audio file.
 */
export function createAutoOfflineDownloads(deps: AutoOfflineTrackerDeps) {
  const pendingQueueIds = new Map<string, string[]>();
  const pendingKeys = new Set<string>();
  const awaitingSyncKeys = new Set<string>();

  function clearKeys(keys: readonly string[]) {
    for (const key of keys) {
      pendingKeys.delete(key);
      awaitingSyncKeys.delete(key);
    }
  }

  function prepareMissing(tracks: readonly Track[]): Track[] {
    const owned = acquiredMusic([...tracks]);
    if (!owned.length) return [];
    const preparedIds = new Set(deps.existingItems().filter(isPreparedOrPending).map((item) => item.track.id));
    const missing = owned.filter((track) => !preparedIds.has(track.id));
    if (missing.length) deps.prepare(missing);
    return owned;
  }

  return {
    track(request: { queueIds?: readonly string[]; keys?: readonly string[] }): void {
      if (!deps.enabled()) return;
      const cleanKeys = (request.keys ?? []).filter(Boolean);
      for (const key of cleanKeys) pendingKeys.add(key);
      for (const id of request.queueIds ?? []) {
        if (!id) continue;
        pendingQueueIds.set(id, cleanKeys);
      }
    },

    onDownloadEvent(detail: DownloadEvent): void {
      if (!detail.id && !detail.video_id && !detail.identity_keys?.length && !detail.song_str) return;
      const queueKeys = detail.id ? pendingQueueIds.get(detail.id) : undefined;
      const eventKeys = keysForEvent(detail);
      const matched = queueKeys !== undefined || eventKeys.some((key) => pendingKeys.has(key));
      if (!matched) return;

      if (detail.status === 'failed' || detail.status === 'interrupted') {
        if (detail.id) pendingQueueIds.delete(detail.id);
        clearKeys(queueKeys ?? []);
        clearKeys(eventKeys);
        return;
      }
      if (detail.status !== 'completed') return;

      if (detail.id) pendingQueueIds.delete(detail.id);
      for (const key of queueKeys ?? []) pendingKeys.delete(key);
      for (const key of eventKeys) pendingKeys.delete(key);

      if (!deps.enabled()) return;

      const candidate = asTrack(detail.track);
      const canRun = deps.canStartNow ? deps.canStartNow() : true;
      if (canRun && candidate && acquiredMusic([candidate]).length > 0) {
        prepareMissing([candidate]);
        clearKeys(keysForTrack(candidate));
        return;
      }

      for (const key of queueKeys ?? []) awaitingSyncKeys.add(key);
      for (const key of eventKeys) awaitingSyncKeys.add(key);
    },

    reconcileLibrary(library: readonly Track[]): void {
      if (!deps.enabled() || (deps.canStartNow && !deps.canStartNow())) return;
      if (!pendingKeys.size && !awaitingSyncKeys.size) return;

      const matched: Track[] = [];
      const consumedKeys: string[] = [];
      for (const track of library) {
        const keys = keysForTrack(track);
        const hitsPending = keys.some((key) => pendingKeys.has(key));
        const hitsAwaiting = keys.some((key) => awaitingSyncKeys.has(key));
        if (!hitsPending && !hitsAwaiting) continue;
        matched.push(track);
        consumedKeys.push(...keys);
      }
      if (!matched.length) return;
      clearKeys(consumedKeys);
      prepareMissing(matched);
    },

    clear(): void {
      pendingQueueIds.clear();
      pendingKeys.clear();
      awaitingSyncKeys.clear();
    },
  };
}
