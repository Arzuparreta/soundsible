import type { CatalogItem } from '../types/music';
import { api } from './api';
import { itemArtist } from './catalogTrack';
import { t } from './i18n';
import { catalogItemKeys } from './playbackIdentity';
import { toast } from './toast';
import { actions } from '../stores';
import { refreshAfterEnqueue, withDownloadRequest } from '../stores/downloads';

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
    identity_keys: catalogItemKeys(item),
    ...evidence,
  };
}

export function requestCatalogDownload(item: CatalogItem, evidence: ReleaseEvidence, videoId?: string) {
  const artist = itemArtist(item);
  if (!artist || !item.title) return Promise.resolve(undefined);
  const request = catalogSaveRequest(item, artist, evidence);
  return withDownloadRequest(request.identity_keys, async current => {
    const response = await api.saveCatalogItem({ ...request, confirm_video_id: videoId });
    if (!current()) return;
    if (response.status === 'queued') {
      if (response.video_id) actions.linkCatalogItem(item.id, response.video_id);
      await refreshAfterEnqueue(actions.loadDownloads, current, response.queue_id);
    }
    return current() ? response : undefined;
  });
}

export function createCatalogDownload(releaseEvidence: (item: CatalogItem) => ReleaseEvidence) {
  return async (item: CatalogItem) => {
    try {
      const response = await requestCatalogDownload(item, releaseEvidence(item));
      if (!response) return;
      if (response.status === 'queued') {
        toast.success(t('search.addedToDownloads'));
      } else if (response.status === 'needs_review') {
        toast.info(t('search.chooseVersion'));
      } else {
        toast.error(t('search.notSaved'));
      }
    } catch {
      toast.error(t('search.notSaved'));
    }
  };
}
