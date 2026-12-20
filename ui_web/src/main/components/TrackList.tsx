import { trackMusic } from '../../lib/musicNavigation';
import type { JSX } from 'solid-js';
import type { MenuEvent } from '../../lib/menuEvent';
import { useNavigate } from '@solidjs/router';
import { isPlayingTrack } from '../../stores';
import { player } from '../../stores/player';
import SongRow from './SongRow';
import { CollectionRows, CollectionSurface } from '../../shell/CollectionView';
import { openTrackMenu, type TrackMenuContext } from './trackActions';
import { openPlaylistPicker } from './PlaylistPicker';
import { openMetadataEditor } from './MetadataEditor';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import { trackCoverUrl } from '../../lib/media';
import { isPodcastTrack } from '../../lib/track';
import { t as tr } from '../../lib/i18n';
import type { Track } from '../../types/music';
import type { PlaybackContextDescriptor } from '../../lib/playbackQueue';
import type { TrackSelectionController } from '../lib/trackSelection';
import styles from './TrackList.module.css';
import { SkeletonRows } from './Skeleton';
import { EmptyState } from '../../shell/EmptyState';

/** The menu of a song in the library, wherever a list of them shows it: the
 * dialogs it can open, and a way to the song's artist and album. A list adds
 * its own entries through `extra`, e.g. a playlist's "Remove from playlist". */
export function openLibraryTrackMenu(track: Track, navigate: (path: string) => void, extra?: Partial<TrackMenuContext>, event?: MenuEvent) {
  openTrackMenu(track, {
    navigate,
    music: trackMusic(track, 'library'),
    onAddToPlaylist: openPlaylistPicker,
    onEditMetadata: openMetadataEditor,
    onPlayOnDevice: openPlayOnDevice,
    ...extra,
  }, event);
}

/**
 * Reusable virtualized song list. Shared by Library, Favourites and Search.
 * Reads playback/favourites/actions from the single store; only visible rows
 * render, and only the affected node updates on play/favourite changes.
 *
 * `menu` lets a view extend the row's context menu (e.g. a playlist passes
 * `playlistName` + `onRemoveFromPlaylist`); `navigate` is always wired here.
 */
export default function TrackList(props: {
  tracks: Track[];
  loading?: boolean;
  empty?: JSX.Element;
  menu?: Partial<TrackMenuContext>;
  context?: PlaybackContextDescriptor;
  selection?: TrackSelectionController;
  downloadStatus?: boolean;
  /** Override how a row starts playback. Defaults to `actions.playFrom` over
   * the whole list; Favourites uses it to resolve a saved song that has no
   * source attached yet before handing it to the queue. */
  onPlay?: (tracks: Track[], index: number) => void;
}) {
  const navigate = useNavigate();
  const openMenu = (track: Track, ev?: MenuEvent) => openLibraryTrackMenu(track, navigate, props.menu, ev);
  return (
    <CollectionSurface
      class={styles.scroll}
      libraryScroll
      ready={() => !props.loading || props.tracks.length > 0}
      loading={Boolean(props.loading && props.tracks.length === 0)}
      focusableWhileLoading
      skeleton={<SkeletonRows count={12} />}
      isEmpty={props.tracks.length === 0}
      empty={props.empty ?? <EmptyState>{tr('trackList.defaultEmpty')}</EmptyState>}
    >
      {(scrollEl) => (
        /* The slot outlives the track it shows (see CollectionRows), so
           everything a row needs is read through the accessors. */
        <CollectionRows items={props.tracks} scrollElement={scrollEl}>
          {(track, index) => (
            <SongRow
              track={track()}
              favouritesKnown={props.context?.kind === 'favourites'}
              cover={trackCoverUrl(track(), 'thumb')}
              favouritable={!isPodcastTrack(track())}
              downloadStatus={props.downloadStatus}
              active={isPlayingTrack(track())}
              selection={props.selection?.active() ? {
                selected: props.selection.isSelected(track()),
                onToggle: props.selection.toggle,
              } : undefined}
              onLongPress={props.selection
                ? (chosen) => (props.selection!.active() ? props.selection!.toggle(chosen) : props.selection!.select(chosen))
                : undefined}
              onPlay={() =>
                props.onPlay
                  ? props.onPlay(props.tracks, index())
                  : player().actions.playFrom(props.tracks, index(), { context: props.context })
              }
              music={trackMusic(track(), 'library')}
              onMenu={openMenu}
            />
          )}
        </CollectionRows>
      )}
    </CollectionSurface>
  );
}
