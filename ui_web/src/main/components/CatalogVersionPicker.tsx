import { For } from 'solid-js';
import { Control } from '../../design/Control';
import { itemArtist } from '../../lib/catalogTrack';
import { t } from '../../lib/i18n';
import { openOverlay } from '../../lib/overlay';
import type { CatalogItem } from '../../types/music';
import styles from './CatalogVersionPicker.module.css';

interface CatalogVersion {
  videoId: string;
  title: string;
  channel: string;
}

function CatalogVersionPicker(props: {
  trackLabel: string;
  versions: CatalogVersion[];
  onSelect: (videoId: string) => void;
}) {
  return (
    <div class={styles.versions}>
      <header class={styles.versionsHead}>
        <h2>{t('search.chooseVersion')}</h2>
        <p>{t('search.chooseVersionHint', { title: props.trackLabel })}</p>
      </header>
      <div class={styles.versionList}>
        <For each={props.versions}>
          {(version) => (
            <Control class={styles.candidate} onClick={() => props.onSelect(version.videoId)}>
              <span class={styles.candidateTitle}>{version.title}</span>
              <span class={styles.candidateSub}>{version.channel}</span>
            </Control>
          )}
        </For>
      </div>
    </div>
  );
}

export function openCatalogVersionPicker(item: CatalogItem, versions: CatalogVersion[], onSelect: (videoId: string) => void) {
  const artist = itemArtist(item);
  const trackLabel = artist ? `${item.title} — ${artist}` : item.title;
  return openOverlay((close) => (
    <CatalogVersionPicker
      trackLabel={trackLabel}
      versions={versions.slice(0, 5)}
      onSelect={(videoId) => close(() => onSelect(videoId))}
    />
  ), { ariaLabel: () => t('search.chooseVersion') });
}
