import { catalogCollectionLabel } from '../lib/catalogCollection';
import { ArtistLinks } from './MusicLinks';
import { catalogMusic } from '../lib/musicNavigation';
import { mobileListLayout } from '../lib/listLayout';
import { MusicListRow } from './MusicListRow';
import { openEntryMenu } from './entryActions';
import { createMemo, Show } from 'solid-js';
import { itemArtist, itemBusy, itemToTrack } from '../lib/catalogItem';
import { coverUrl } from '../lib/media';
import { savedFromCatalogItem } from '../lib/saved';
import { formatDuration } from '../lib/format';
import { ARRANGING_DOWNLOAD } from '../lib/downloadProgress';
import { t } from '../lib/i18n';
import type { MenuEvent } from '../lib/menuEvent';
import { IconButton } from '../design/Control';
import { ListRow } from '../design/ListRow';
import { OverflowIcon } from '../design/OverflowIcon';
import { isSavedItem } from '../stores';
import type { CatalogItem, RecommendationContext } from '../types/music';
import { rowSubtitle, type RowCredit } from '../lib/rowCredit';
import { CollectionButton } from './CollectionButton';
import { FavouriteButton } from './FavouriteButton';
import { Spinner } from './Spinner';
import styles from './CatalogResultRow.module.css';

export interface CatalogResultRowProps {
  item: CatalogItem;
  active?: boolean;
  saving?: boolean;
  index?: number;
  showLibraryStatus?: boolean;
  /** What the second line names. An artist's page lists the album, an album's
   * page names an artist only on the songs that credit someone else. */
  credit?: RowCredit;
  /** False where every row would show the same picture: an album's songs. */
  artwork?: boolean;
  onPlay: () => void;
  onDownload: () => void;
  onNotInterested?: () => void;
  onUndoNotInterested?: () => void;
  onLessFromArtist?: (artist: string) => void;
  onUndoLessFromArtist?: (artist: string) => void;
}

/** Shared external-catalog song row used by Search, Artist and Album. */
export function CatalogResultRow(props: CatalogResultRowProps) {
  const entry = createMemo(() => savedFromCatalogItem(props.item));
  const busy = () => itemBusy(props.item);
  const openMenu = (event?: MenuEvent) => openEntryMenu(entry(), {
    item: props.item,
    music: catalogMusic(props.item),
    track: itemToTrack(props.item) ?? undefined,
    recommendation: props.item.raw?.recommendation as RecommendationContext | undefined,
    onDownload: props.onDownload,
    onNotInterested: props.onNotInterested,
    onUndoNotInterested: props.onUndoNotInterested,
    onLessFromArtist: props.onLessFromArtist,
    onUndoLessFromArtist: props.onUndoLessFromArtist,
    busy: props.saving,
  }, event);
  const credit = () => props.credit ?? 'artist';
  const cover = () => props.item.cover || (props.item.track_id ? coverUrl(props.item.track_id, 'thumb') : undefined);

  return (
    <Show when={!mobileListLayout()} fallback={<MusicListRow playback title={props.item.title}
      subtitle={rowSubtitle(credit(), { ...props.item, artist: props.item.subtitle || itemArtist(props.item) })}
      music={credit() === 'artist' ? catalogMusic(props.item) : undefined} seed={props.item.id} cover={cover()} artwork={props.artwork}
      annotation={props.showLibraryStatus ? catalogCollectionLabel(props.item) : undefined}
      index={props.index} active={props.active} busy={busy()} entry={entry()}
      download={props.saving ? ARRANGING_DOWNLOAD : undefined}
      onActivate={props.onPlay} onMenu={openMenu} />}>
      <ListRow
        data-catalog-row
        aria-busy={busy()}
        class={styles.row}
        coverClass={styles.cover}
        metaClass={styles.meta}
        titleButtonClass={styles.titleButton}
        titleClass={styles.title}
        title={props.item.title}
        active={props.active}
        onActivate={props.onPlay}
        onMenu={openMenu}
        leading={
          <Show when={props.index != null}>
            <span class={styles.index}>{props.index}</span>
          </Show>
        }
        artwork={props.artwork}
        seed={props.item.id}
        cover={cover()}
        coverOverlay={
          <Show when={busy()}>
            <span class={styles.coverBusy}>
              <Spinner size={18} />
            </span>
          </Show>
        }
        subtitle={
          <span class={styles.subtitleLine}>
            <Show when={credit() === 'artist'}>
              <ArtistLinks class={styles.subtitle} music={catalogMusic(props.item)} fallback={props.item.subtitle || itemArtist(props.item)} />
            </Show>
            <Show when={credit() === 'album' && props.item.album}>
              <span class={styles.subtitle}>{props.item.album}</span>
            </Show>
            <Show when={props.showLibraryStatus && catalogCollectionLabel(props.item)}>{label =>
              <span class={styles.collectionStatus}>{label()}</span>
            }</Show>
          </span>
        }
        trailing={
          <>
            <span class={styles.duration}>{formatDuration(props.item.duration)}</span>
            <span class={styles.actionStripe}>
              <Show when={props.artwork === false && busy()}><Spinner size={14} /></Show>
              <Show when={isSavedItem(props.item)}>
                <FavouriteButton favourite={entry()} compact />
              </Show>
              <CollectionButton
                entry={entry()}
                compact
                busy={props.saving}
                onDownload={props.onDownload}
              />
              <IconButton
                data-row-menu
                class={styles.iconBtn}
                label={`${t('songRow.ariaMore')}: ${props.item.title}`}
                onClick={(event) => {
                  event.stopPropagation();
                  openMenu(event);
                }}
              >
                <OverflowIcon />
              </IconButton>
            </span>
          </>
        }
      />
    </Show>
  );
}
