import { DownloadIcon } from '../../design/icons';
import { OverflowIcon } from '../../design/OverflowIcon';
import type { MenuEvent } from '../../lib/menuEvent';
import { Control, IconButton } from '../../design/Control';
import { ListRow } from '../../design/ListRow';
import { ArtistLinks } from './MusicLinks';
import { trackMusic, type MusicLinkIntent } from '../../lib/musicNavigation';
import { mobileListLayout } from '../../lib/listLayout';
import { MusicListRow } from './MusicListRow';
import { openTrackMenu } from './trackActions';
import { openPlaylistPicker } from './PlaylistPicker';
import { openMetadataEditor } from './MetadataEditor';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import { createMemo, Show } from 'solid-js';
import type { Track } from '../../types/music';
import { rowSubtitle, type RowCredit } from '../lib/rowCredit';
import { t } from '../../lib/i18n';
import styles from '../../design/SongRow.module.css';
import { formatDuration } from '../../lib/format';
import { savedFromTrack } from '../../lib/saved';
import { trackKeys } from '../../lib/playbackIdentity';
import { actions, isSavedKeys } from '../../stores';
import { player } from '../../stores/player';
import { playerPlatform } from '../../lib/playerPlatform';
import { songStatus } from '../lib/songStatus';
import { FavouriteButton } from './FavouriteButton';
import { ProgressRing } from '../../design/ProgressRing';
import { CollectionButton } from './CollectionButton';

export interface SongRowProps {
  track: Track;
  music?: MusicLinkIntent;
  /** 1-based list position; omit to hide the index column. */
  index?: number;
  /** Resolved cover URL; falls back to track.cover, then a gradient placeholder. */
  cover?: string;
  /** False where every row would show the same picture: an album's songs. */
  artwork?: boolean;
  /** What the second line names; the artist unless the page already says it. */
  credit?: RowCredit;
  /** Optional compact type marker used by mixed result lists. */
  badge?: string;
  active?: boolean;
  favouritesKnown?: boolean;
  /** When false, the row hides its heart (podcast episodes). */
  favouritable?: boolean;
  onPlay?: (track: Track) => void;
  compact?: boolean;
  actionLabel?: string;
  primaryAction?: { label: string; onSelect: () => void };
  busy?: boolean;
  onDragStart?: (event: DragEvent) => void;
  /** When set, exposes the context menu (⋯ button, long-press, right-click).
   * The event (when present) lets the menu anchor a popover at the cursor. */
  onMenu?: (track: Track, ev?: MenuEvent) => void;
  /** Pickers have one action and must suppress the default mobile menu too. */
  hideMenu?: boolean;
  /** When true, indicates whether each song has been downloaded offline/locally yet. */
  downloadStatus?: boolean;
}

/**
 * Dense, pro song row. Fine-grained reactivity: toggling `active`/`favorite`
 * updates only the affected node — no row or list re-render.
 *
 * Context menu: a ⋯ button (always), plus long-press (touch) and right-click
 * (pointer) — restoring the action menu the legacy UI had on every row.
 */
export default function SongRow(props: SongRowProps) {
  const openMenu = (ev?: MenuEvent) => props.onMenu?.(props.track, ev);
  /** Reactive key list for collection/favourite checks without building a full SavedEntry on every recycle. */
  const keys = createMemo(() => trackKeys(props.track));
  const resolveEntry = () => savedFromTrack(props.track);
  const music = createMemo(() => props.music ?? trackMusic(props.track));
  const credit = () => props.credit ?? 'artist';
  const holdingState = songStatus(keys);
  const playlistDownloadState = createMemo(() => {
    if (!props.downloadStatus || props.compact || props.favouritable === false) return null;
    const offlineState = playerPlatform()?.offlineStatus?.(props.track);
    if (offlineState) {
      if (offlineState === 'ready') return 'ready' as const;
      if (offlineState === 'queued' || offlineState === 'downloading') return 'downloading' as const;
      return 'missing' as const;
    }
    if (holdingState.holding === 'downloading') return 'downloading' as const;
    return holdingState.holding === 'owned' ? 'ready' as const : 'missing' as const;
  });

  const triggerPlaylistDownload = () => {
    const platform = playerPlatform();
    if (platform?.prepareOffline && props.track.source !== 'preview') {
      void platform.prepareOffline([props.track]);
      return;
    }
    const entry = resolveEntry();
    if (holdingState.holding === 'unsaved') actions.toggleSaved(entry);
    void actions.downloadSaved(entry);
  };

  const playlistDownloadBadge = () => {
    const state = playlistDownloadState();
    if (state === 'downloading') {
      return (
        <span
          class={styles.downloadMissing}
          data-playlist-download-status="downloading"
          aria-label={t('playlistDetail.downloadingSong', { title: props.track.title })}
        >
          <ProgressRing tone="download" size={16} />
        </span>
      );
    }
    if (state === 'missing') {
      return (
        <Control
          type="button"
          class={styles.downloadMissing}
          data-playlist-download-status="missing"
          aria-label={t('playlistDetail.downloadSong', { title: props.track.title })}
          title={t('playlistDetail.downloadSong', { title: props.track.title })}
          onClick={(event) => {
            event.stopPropagation();
            triggerPlaylistDownload();
          }}
        >
          <DownloadIcon size={16} />
        </Control>
      );
    }
    return undefined;
  };

  const onRowClick = () => {
    if (props.track.unavailable) return;
    props.onPlay?.(props.track);
  };

  /** What a screen reader announces for the row: what it is, then what
   * activating it does. The nested artist/menu buttons name themselves. */
  const label = () =>
    props.actionLabel ?? (props.track.artist
      ? t('songRow.ariaPlay', { title: props.track.title, artist: props.track.artist })
      : props.track.title);

  return (
    <Show when={!mobileListLayout()} fallback={<MusicListRow playback title={props.track.title}
      subtitle={rowSubtitle(credit(), props.track)}
      music={credit() === 'artist' ? music() : undefined} seed={props.track.id}
      cover={props.cover ?? props.track.cover} artwork={props.artwork} index={props.index} annotation={props.compact ? undefined : props.badge}
      active={props.active} disabled={props.track.unavailable} busy={props.busy || (props.active && player().playback.isLoading)}
      // A compact row carries no collection marks — the same trim the desktop
      // row makes — so the shared row is told there is no entry to mark.
      entry={props.compact || props.favouritable === false ? undefined : resolveEntry()}
      favouritesKnown={props.favouritesKnown} actionLabel={label()} primaryAction={props.primaryAction}
      holding={playlistDownloadBadge()}
      onActivate={onRowClick} onMenu={props.hideMenu ? undefined : (event) => props.onMenu
        ? props.onMenu(props.track, event)
        : openTrackMenu(props.track, { music: props.music, onAddToPlaylist: openPlaylistPicker, onEditMetadata: openMetadataEditor,
            onPlayOnDevice: openPlayOnDevice }, event)} />}>
      <ListRow
        data-song-row
        class={styles.row}
        coverClass={styles.cover}
        metaClass={styles.meta}
        titleButtonClass={styles.titleButton}
        titleClass={styles.title}
        compact={props.compact}
        active={props.active}
        disabled={props.track.unavailable}
        draggable={Boolean(props.onDragStart)}
        onDragStart={props.onDragStart}
        title={props.track.title}
        actionLabel={label()}
        onActivate={onRowClick}
        onMenu={props.onMenu ? openMenu : undefined}
        leading={
          <Show when={props.index != null}>
            <span class={styles.index}>{props.index}</span>
          </Show>
        }
        artwork={props.artwork}
        seed={props.track.id}
        cover={props.cover ?? props.track.cover}
        subtitle={
          <>
            <Show when={credit() === 'artist'}><ArtistLinks class={styles.artist} music={music()} /></Show>
            <Show when={credit() === 'album' && props.track.album}><span class={styles.artist}>{props.track.album}</span></Show>
          </>
        }
        badge={
          <Show when={props.badge && !props.compact}>
            <span class={styles.badge}>{props.badge}</span>
          </Show>
        }
        trailing={
          <>
            {/* The one row control that changes state: an arrow while the song has no
              * file, a spinner while it lands, nothing once it is on disk. Its
              * presence is how a streamed song announces itself — there is no second
              * badge saying the same thing. It deliberately sits before the stable
              * duration/heart/menu stripe, so appearing never shifts those controls. */}
            <Show when={props.downloadStatus && !props.compact && props.favouritable !== false} fallback={
              <Show when={!props.compact && props.favouritable !== false}>
                <CollectionButton keys={keys()} resolveEntry={resolveEntry} class={styles.rowCollect} hideOwned />
              </Show>
            }>
              {playlistDownloadBadge()}
            </Show>
            <div class={styles.actionStripe}>
              <Show when={props.busy}><ProgressRing size={14} /></Show>
              <Show when={props.primaryAction}>{(action) => <Control type="button" class={styles.primaryAction} disabled={props.busy} onClick={(event) => { event.stopPropagation(); action().onSelect(); }}>{action().label}</Control>}</Show>
              <Show when={!props.compact}><span class={styles.duration}>{formatDuration(props.track.duration)}</span></Show>
              {/* Downloaded or not, a song in the library gets a heart — the mark is
                * about which of your songs stand out, not about where they live. What
                * it never gets is a heart before it is yours: `entry()` is only saved
                * once the row is part of the collection. */}
              <Show when={!props.compact && props.favouritable !== false && isSavedKeys(keys())}>
                <FavouriteButton keys={keys()} resolveEntry={resolveEntry} class={styles.rowHeart} />
              </Show>
              <Show when={props.onMenu}>
                <IconButton
                  class={styles.iconBtn}
                  label={t('songRow.ariaMore')}
                  onClick={(e) => {
                    e.stopPropagation();
                    openMenu(e);
                  }}
                >
                  <OverflowIcon />
                </IconButton>
              </Show>
            </div>
          </>
        }
      />
    </Show>
  );
}
