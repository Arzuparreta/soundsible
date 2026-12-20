import { onCleanup } from 'solid-js';
import { openCatalogVersionPicker } from './CatalogVersionPicker';
import type { CatalogItem } from '../../types/music';
import { api } from '../../lib/api';
import { itemArtist } from '../../lib/catalogTrack';
import { t } from '../../lib/i18n';
import { catalogItemKeys } from '../../lib/playbackIdentity';
import { playerPlatform } from '../../lib/playerPlatform';
import { toast } from '../../lib/toast';
import { actions } from '../../stores';
import { refreshAfterEnqueue, withDownloadRequest } from '../../stores/downloads';

type ReleaseEvidence = Pick<Parameters<typeof api.saveCatalogItem>[0], 'album' | 'album_artist' | 'track_number' | 'disc_number' | 'year'>;

function catalogSaveRequest(item: CatalogItem, artist: string, evidence: ReleaseEvidence) {
  return {
    catalog_item_id: item.id,
    source: item.source,
    artist,
    title: item.title,
    duration: item.duration,
    cover: item.cover,
    external_ids: item.external_ids,
    ...(item.recording_ambiguous ? { recording_ambiguous: true } : {}),
    identity_keys: catalogItemKeys(item),
    ...evidence,
  };
}

function requestCatalogDownload(item: CatalogItem, evidence: ReleaseEvidence, videoId?: string) {
  const artist = itemArtist(item);
  if (!artist || !item.title) return Promise.resolve(undefined);
  const request = catalogSaveRequest(item, artist, evidence);
  return withDownloadRequest(request.identity_keys, async current => {
    const response = await api.saveCatalogItem({ ...request, confirm_video_id: videoId });
    if (!current()) return;
    if (response.status === 'queued') {
      if (response.video_id) actions.linkCatalogItem(item.id, response.video_id);
      playerPlatform()?.trackOfflineDownload?.({
        queueIds: response.queue_id ? [response.queue_id] : undefined,
        keys: [
          ...request.identity_keys,
          ...(response.video_id ? [`yt:${response.video_id}`] : []),
        ],
      });
      await refreshAfterEnqueue(actions.loadDownloads, current, response.queue_id);
    }
    return current() ? response : undefined;
  });
}

function candidateVideoId(candidate: Record<string, unknown>): string {
  return String(candidate.video_id || candidate.id || '');
}

export function createCatalogDownload(releaseEvidence: (item: CatalogItem) => ReleaseEvidence) {
  let closeVersions: (() => void) | undefined;
  let disposed = false;
  onCleanup(() => {
    disposed = true;
    closeVersions?.();
  });

  const saveItem = async (item: CatalogItem, videoId?: string) => {
    try {
      const response = await requestCatalogDownload(item, releaseEvidence(item), videoId);
      if (disposed || !response) return;
      if (response.status === 'queued') {
        toast.success(t('search.addedToDownloads'));
        return;
      }
      const candidates = response.candidates?.filter(candidateVideoId) ?? [];
      if (response.status === 'needs_review' && candidates.length) {
        closeVersions?.();
        closeVersions = openCatalogVersionPicker(item, candidates.map(candidate => ({
          videoId: candidateVideoId(candidate),
          title: String(candidate.title || ''),
          channel: String(candidate.channel || ''),
        })), selectedId => void saveItem(item, selectedId));
      } else {
        toast.error(t('search.notSaved'));
      }
    } catch {
      if (!disposed) toast.error(t('search.notSaved'));
    }
  };

  return saveItem;
}
