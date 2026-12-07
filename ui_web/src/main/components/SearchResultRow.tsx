import { mobileListLayout } from '../../lib/listLayout';
import type { MenuEvent } from '../../lib/menuEvent';
import { IconButton } from '../../design/Control';
import { ListRow } from '../../design/ListRow';
import { MusicListRow } from './MusicListRow';
import { openEntryMenu } from './entryActions';
import { createMemo, Show } from 'solid-js';
import type { SearchResult } from '../../types/music';
import { t } from '../../lib/i18n';
import { isSavedResult } from '../../stores';
import { savedFromSearchResult } from '../../lib/saved';
import { resultCredit } from '../../lib/queueDiscovery';
import { FavouriteButton } from './FavouriteButton';
import { CollectionButton } from './CollectionButton';
import { SimilarMusicIcon } from '../../design/icons';
import styles from './SearchResultRow.module.css';

function fmtDur(s?: number): string {
  if (s == null || !Number.isFinite(s)) return '';
  const m = Math.floor(s / 60);
  const x = Math.floor(s % 60);
  return `${m}:${x.toString().padStart(2, '0')}`;
}

export interface SearchResultRowProps {
  r: SearchResult;
  active: boolean;
  /** When set, shows a "radio / more like this" button. */
  onRadio?: () => void;
  /** Tap the row to preview-stream the result. */
  onPreview: () => void;
}

/**
 * One online (YouTube / YouTube-Music) search result. Shared by Discover and
 * the unified Search: tap to preview, ＋ to put it in your library, ⬇ to give
 * it a file, optional radio seed.
 *
 * The heart appears the moment the song is yours and not a second earlier —
 * marking a song out among the ones you have presupposes having it.
 */
export default function SearchResultRow(props: SearchResultRowProps) {
  const entry = createMemo(() => savedFromSearchResult(props.r));
  const openMenu = (event?: MenuEvent) => openEntryMenu(entry(), { onRadio: props.onRadio }, event);

  return (
    <Show when={!mobileListLayout()} fallback={<MusicListRow playback title={props.r.title} subtitle={resultCredit(props.r).artist} seed={props.r.id} cover={props.r.thumbnail}
      active={props.active} entry={entry()} onActivate={props.onPreview}
      onMenu={openMenu} />}>
      <ListRow
        trigger="row"
        class={styles.row}
        coverClass={styles.cover}
        metaClass={styles.meta}
        titleClass={styles.title}
        title={props.r.title}
        active={props.active}
        seed={props.r.id}
        cover={props.r.thumbnail}
        subtitle={<span class={styles.sub}>{resultCredit(props.r).artist}</span>}
        onActivate={props.onPreview}
        onMenu={openMenu}
        trailing={
          <>
            <span class={styles.dur}>{fmtDur(props.r.duration)}</span>
            <Show when={isSavedResult(props.r)}>
              <FavouriteButton favourite={entry()} compact />
            </Show>
            <Show when={props.onRadio}>
              <IconButton
                class={styles.iconBtn}
                label={t('searchResultRow.ariaRadio')}
                onClick={(e) => {
                  e.stopPropagation();
                  props.onRadio!();
                }}
              >
                <SimilarMusicIcon size={18} />
              </IconButton>
            </Show>
            <CollectionButton entry={entry()} compact />
          </>
        }
      />
    </Show>
  );
}
