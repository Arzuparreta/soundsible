import type { RuntimeLifetime } from '../lib/runtimeLifetime';
import { api } from "../lib/api";
import { toast } from "../lib/toast";
import { downloadEvidence, isPodcastTrack } from "../lib/track";
import { savedRecordingEvidence, savedVideoId } from "../lib/saved";
import { trackKeys } from "../lib/playbackIdentity";
import { playerPlatform } from "../lib/playerPlatform";
import { t as tr } from "../lib/i18n";
import type { Track, SavedEntry } from "../types/music";
import { state, setState } from "./core";
import { beginQueueSnapshot, refreshAfterEnqueue, withDownloadRequest } from "./downloads";
import type { PlayerActions } from "./contracts";
export interface DownloadActionsPorts {
  actions: Pick<PlayerActions, 'loadDownloads'>;
}

/** Owns downloadActions behaviour; cross-domain work enters through explicit ports. */
export function createDownloadActions(ports: DownloadActionsPorts, lifetime: RuntimeLifetime) {
  let queueRead = 0;
  let appliedQueueRead = 0;

  async function changeAndReloadQueue(change: () => Promise<unknown>): Promise<void> {
    const isCurrent = lifetime.capture();
    try {
      await change();
      if (isCurrent()) await ports.actions.loadDownloads();
    } catch {
      if (!isCurrent()) return;
      toast.error(tr('toast.downloadOperationFailed'));
      void ports.actions.loadDownloads();
    }
  }

  async function enqueueTrack(track: Track, source: string, current: () => boolean): Promise<void> {
    if (state.library.some(t => t.youtube_id === track.id || t.id === track.id)) {
      toast.info(tr('toast.alreadyInLibrary'));
      return;
    }
    const t = toast.loading(tr('toast.addingDownloads'));
    try {
      const keys = trackKeys(track);
      const { ids } = await api.enqueueDownload([{
        source_type: 'youtube_url',
        song_str: `https://www.youtube.com/watch?v=${track.id}`,
        video_id: track.id,
        display_title: track.title,
        display_artist: track.artist,
        thumbnail_url: track.cover,
        duration_sec: track.duration,
        metadata_evidence: downloadEvidence(track),
        identity_keys: keys,
      }]);
      if (!current()) return;
      playerPlatform()?.trackOfflineDownload?.({ queueIds: ids, keys });
      void api.emitDiscoveryEvent('music_added_to_queue', {
        title: track.title,
        artist: track.artist,
        source,
        youtube_id: track.id,
      }).catch(() => {});
      t.update('success', tr('toast.addedToDownloads'));
      await refreshAfterEnqueue(ports.actions.loadDownloads, current, ids?.[0]);
    } catch {
      if (current()) t.update('error', tr('toast.addToDownloadsFailed'));
    }
  }

  const domainActions = {
    async downloadTrack(track: Track, source = 'library'): Promise<void> {
      if (track.source !== 'preview' || isPodcastTrack(track)) return;
      await withDownloadRequest(trackKeys(track), current => enqueueTrack(track, source, current));
    },
    async downloadSaved(entry: SavedEntry, source = 'library'): Promise<void> {
      const preview = (videoId: string): Track => ({
        id: videoId,
        title: entry.title ?? '',
        artist: entry.artist ?? '',
        album: entry.album,
        album_artist: entry.album_artist,
        track_number: entry.track_number,
        disc_number: entry.disc_number,
        year: entry.year,
        duration: entry.duration,
        cover: entry.thumbnail,
        source: 'preview',
        originKeys: entry.keys,
      });
      const known = savedVideoId(entry);
      if (known) {
        await domainActions.downloadTrack(preview(known), source);
        return;
      }
      const { title, artist } = entry;
      if (!title || !artist) {
        toast.error(tr('search.noPreview'));
        return;
      }
      await withDownloadRequest(entry.keys, async current => {
        const t = toast.loading(tr('collection.resolving'));
        try {
          const resolved = await api.resolveCatalogItem({ artist, title, duration: entry.duration, ...savedRecordingEvidence(entry) });
          if (!current()) return;
          if (!resolved.video_id) throw new Error('not-found');
          t.dismiss();
          const track = preview(resolved.video_id);
          await withDownloadRequest([`yt:${track.id}`], active => enqueueTrack(track, source, active));
        } catch {
          if (current()) t.update('error', tr('search.noPreview'));
        }
      });
    },
    async loadDownloads(): Promise<boolean> {
      const isCurrent = lifetime.capture();
      const read = ++queueRead;
      const snapshot = beginQueueSnapshot();
      try {
        const d = await api.getDownloadQueue();
        if (!isCurrent()) {
          return false;
        }
        if (read > appliedQueueRead) {
          appliedQueueRead = read;
          setState('downloads', {
            queue: snapshot.apply(d.queue ?? []),
            isProcessing: !!d.is_processing,
          });
        }
        return true;
      } catch {
        if (!isCurrent()) {
          return false;
        }

        // Engine down or unauthorized — leave whatever we have.
        return false;
      } finally {
        snapshot.end();
      }
    },
    retryDownload: (id: string) => {
      const queued = state.downloads.queue.find((item) => item.id === id);
      if (queued) {
        const keys = [
          ...(queued.identity_keys ?? []),
          ...(queued.video_id ? [`yt:${queued.video_id}`] : []),
          ...(queued.song_str ? [`url:${queued.song_str}`] : []),
        ];
        playerPlatform()?.trackOfflineDownload?.({ queueIds: [id], keys });
      }
      return changeAndReloadQueue(() => api.retryDownload(id));
    },
    async removeDownload(id: string): Promise<void> {
      const isCurrent = lifetime.capture();
      try {
        await api.removeDownload(id);
        if (!isCurrent()) {
          return;
        }
        setState('downloads', 'queue', q => q.filter(i => i.id !== id));
      } catch {
        if (!isCurrent()) {
          return;
        }
        toast.error(tr('toast.downloadOperationFailed'));
        void ports.actions.loadDownloads();
      }
    },
    clearFailedDownloads: () => changeAndReloadQueue(api.clearFailedDownloads),
    clearDownloads: () => changeAndReloadQueue(api.clearDownloads)
  };
  return {
    actions: domainActions
  };
}
