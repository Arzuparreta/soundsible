import { For, onCleanup } from 'solid-js';
import { Control } from '../design/Control';
import { openOverlay } from './overlay';
import styles from './catalogDownload.module.css';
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

function requestCatalogDownload(item: CatalogItem, evidence: ReleaseEvidence, videoId?: string) {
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

  /**
   * The server found several uploads for a song and will not guess. The
   * shared overlay gives the choice focus, Escape and a return to the button
   * that asked; picking one saves it after the sheet has closed.
   */
  const chooseVersion = (item: CatalogItem, candidates: Array<Record<string, unknown>>) => {
    closeVersions?.();
    const credit = itemArtist(item);
    closeVersions = openOverlay((close) => (
      <div class={styles.versions}>
        <header class={styles.versionsHead}>
          <h2>{t('search.chooseVersion')}</h2>
          <p>{t('search.chooseVersionHint', { title: credit ? `${item.title} — ${credit}` : item.title })}</p>
        </header>
        <div class={styles.versionList}>
          <For each={candidates.slice(0, 5)}>
            {(candidate) => (
              <Control
                class={styles.candidate}
                type="button"
                onClick={() => close(() => void saveItem(item, candidateVideoId(candidate)))}
              >
                <span class={styles.candidateTitle}>{String(candidate.title || '')}</span>
                <span class={styles.candidateSub}>{String(candidate.channel || '')}</span>
              </Control>
            )}
          </For>
        </div>
      </div>
    ), { ariaLabel: () => t('search.chooseVersion') });
  };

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
        chooseVersion(item, candidates);
      } else {
        toast.error(t('search.notSaved'));
      }
    } catch {
      if (!disposed) toast.error(t('search.notSaved'));
    }
  };

  return saveItem;
}
