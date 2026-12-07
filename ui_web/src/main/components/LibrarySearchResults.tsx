import type { MenuEvent } from '../../lib/menuEvent';
import SavedEntities from './SavedEntities';
import { entitiesLoading, savedEntities } from '../../lib/savedEntities';
import { matchesSavedEntity, normalizeLibraryQuery } from '../../lib/librarySearch';
import { trackMusic } from '../../lib/musicNavigation';
import { mobileListLayout } from '../../lib/listLayout';
import { ListRow } from '../../design/ListRow';
import { MusicListRow } from './MusicListRow';
import { openArtistMenu } from './artistActions';
import { createMemo, Show } from 'solid-js';
import { useNavigate } from '@solidjs/router';
import { isPlayingTrack } from '../../stores';
import { player } from '../../stores/player';
import { openTrackMenu } from './trackActions';
import { openPlaylistPicker } from './PlaylistPicker';
import { openMetadataEditor } from './MetadataEditor';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import SongRow from './SongRow';
import { CollectionRows, CollectionSurface } from '../../shell/CollectionView';
import { EmptyState } from '../../shell/EmptyState';
import { artistPath } from '../../lib/artistRoute';
import { coverUrl, trackCoverUrl } from '../../lib/media';
import { t } from '../../lib/i18n';
import type { LibrarySearchResult } from '../../lib/librarySearch';
import styles from './LibrarySearchResults.module.css';

function ArtistResult(props: { result: Extract<LibrarySearchResult, { kind: 'artist' }>; onOpen: () => void }) {
  const openMenu = (event?: MenuEvent) =>
    openArtistMenu(props.result.artist.name, { artistId: props.result.artist.id }, event);

  return (
    <Show when={!mobileListLayout()} fallback={<MusicListRow title={props.result.artist.name}
      subtitle={t('library.artistTrackCount', { count: props.result.artist.count })} seed={props.result.artist.name}
      cover={coverUrl(props.result.artist.coverId, 'thumb')} round onActivate={props.onOpen}
      onMenu={openMenu} />}>
      <ListRow
        trigger="row"
        data-library-artist-row
        class={styles.artistRow}
        metaClass={styles.artistMeta}
        titleClass={styles.artistName}
        title={props.result.artist.name}
        actionLabel={t('library.openArtist', { artist: props.result.artist.name })}
        seed={props.result.artist.name}
        cover={coverUrl(props.result.artist.coverId, 'thumb')}
        round
        coverClass={styles.avatar}
        subtitle={
          <span class={styles.artistCount}>{t('library.artistTrackCount', { count: props.result.artist.count })}</span>
        }
        badge={<span class={styles.badge}>{t('library.resultArtist')}</span>}
        trailing={
          <svg class={styles.chevron} viewBox="0 0 24 24" aria-hidden="true">
            <path d="m9 18 6-6-6-6" />
          </svg>
        }
        onActivate={props.onOpen}
        onMenu={openMenu}
      />
    </Show>
  );
}

export default function LibrarySearchResults(props: { results: LibrarySearchResult[]; query?: string }) {
  const navigate = useNavigate();
  const openMenu = (track: Extract<LibrarySearchResult, { kind: 'track' }>['track'], event?: MenuEvent) =>
    openTrackMenu(
      track,
      {
        navigate,
        onAddToPlaylist: openPlaylistPicker,
        onEditMetadata: openMetadataEditor,
        onPlayOnDevice: openPlayOnDevice,
      },
      event,
    );

  const normalizedQuery = createMemo(() => normalizeLibraryQuery(props.query ?? ''));
  const hasBookmarkMatch = createMemo(() => {
    const query = normalizedQuery();
    return !!query && savedEntities().some(entry => matchesSavedEntity(entry, query));
  });

  return (
    <CollectionSurface
      class={styles.scroll}
      libraryScroll
      before={<Show when={props.query}><SavedEntities match={entry => matchesSavedEntity(entry, normalizedQuery())} /></Show>}
      isEmpty={props.results.length === 0}
      empty={
        <Show when={!props.query || (!hasBookmarkMatch() && !(entitiesLoading() && !savedEntities().length))}>
          <EmptyState>{t('library.noSearchResults')}</EmptyState>
        </Show>
      }
    >
      {(scrollEl) => (
        <CollectionRows items={props.results} scrollElement={scrollEl}>
          {(result) => {
            const track = () => (result() as Extract<LibrarySearchResult, { kind: 'track' }>).track;
            return (
              <>
                <Show when={result().kind === 'track'}>
                  <SongRow
                    track={track()}
                    music={trackMusic(track(), 'library')}
                    // A saved song with no file has no engine-side cover to
                    // ask for; its thumbnail is the only artwork it has.
                    cover={trackCoverUrl(track(), 'thumb')}
                    badge={t('library.resultTrack')}
                    active={isPlayingTrack(track())}
                    // A search result is a song picked on its own, not a
                    // place in the results: the rest of them do not follow.
                    onPlay={(played) => player().actions.playTrack(played)}
                    onMenu={openMenu}
                  />
                </Show>
                <Show when={result().kind === 'artist'}>
                  <ArtistResult
                    result={result() as Extract<LibrarySearchResult, { kind: 'artist' }>}
                    onOpen={() => navigate(artistPath((result() as Extract<LibrarySearchResult, { kind: 'artist' }>).artist.name, { view: 'library' }))}
                  />
                </Show>
              </>
            );
          }}
        </CollectionRows>
      )}
    </CollectionSurface>
  );
}
