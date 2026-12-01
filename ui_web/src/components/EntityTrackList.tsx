import { NoCollectionMatches, type CollectionSearchState } from './CollectionSearch';
import { trackSearchFields } from '../lib/librarySearch';
import { For, Show } from 'solid-js';
import { useNavigate } from '@solidjs/router';
import { player } from '../stores/player';
import { trackMusic } from '../lib/musicNavigation';
import { trackCoverUrl } from '../lib/media';
import { albumRowCredit } from '../lib/rowCredit';
import type { PlaybackContextDescriptor } from '../lib/playbackQueue';
import type { Track } from '../types/music';
import { sectionLayout } from '../design/Section';
import SongRow from './SongRow';
import { CollectionRows } from './CollectionView';
import { openLibraryTrackMenu } from './TrackList';

/** Up to this many rows the list is built whole. Measured on the rendering
 * bench: a list this short costs less to build once than to keep bounded, and
 * it then scrolls without running any script. Most albums are under it. */
const WHOLE_LIST_ROWS = 60;

/**
 * The numbered songs of an album or an artist, under the page's header and in
 * the page's own scrollport. A long one is bounded like every other song
 * list: an artist with a thousand songs renders the rows on screen, not a
 * thousand.
 *
 * An album's rows leave out what the header already says — the sleeve on
 * every row, and the album's own artist; an artist's rows name the album.
 */
export function EntityTrackList(props: {
  tracks: Track[];
  context: PlaybackContextDescriptor;
  search: CollectionSearchState;
  /** Set on an album's page: the album's artist, whom the rows then leave
   * out, together with the sleeve. Without it the rows name their album. */
  albumArtist?: string;
}) {
  const search = props.search;
  const tracks = search.filter(() => props.tracks, trackSearchFields);
  const position = search.positions(() => props.tracks);
  const album = () => props.albumArtist !== undefined;
  const navigate = useNavigate();
  const row = (track: () => Track, index: () => number) => (
    <SongRow
      track={track()} music={trackMusic(track(), 'library')}
      onMenu={(song, event) => openLibraryTrackMenu(song, navigate, undefined, event)}
      index={position(track())}
      artwork={!album()}
      credit={album() ? albumRowCredit(track().artist, props.albumArtist) : 'album'}
      cover={trackCoverUrl(track(), 'thumb')}
      onPlay={() => player().actions.playFrom(tracks(), index(), { context: props.context })}
    />
  );
  return <Show when={tracks().length} fallback={<NoCollectionMatches />}>
    <div class={sectionLayout.rows}>
      <Show when={tracks().length > WHOLE_LIST_ROWS} fallback={<For each={tracks()}>{(track, index) => row(() => track, index)}</For>}>
        <CollectionRows items={tracks()}>{row}</CollectionRows>
      </Show>
    </div>
  </Show>;
}
