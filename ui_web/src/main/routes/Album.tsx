import { NoCollectionMatches, type CollectionSearchState } from '../components/CollectionSearch';
import { trackSearchFields } from '../../lib/librarySearch';
import { EntityHero, EntityMenuCover, entityLayout } from '../../shell/EntityHero';
import { CollectionControl, EntityBookmarkButton } from '../components/CollectionControl';
import { CollectionActions } from '../components/CollectionActions';
import { PlayIcon, menuIcons } from '../../design/icons';
import { ActionButton } from '../../design/ActionButton';
import { Chip } from '../../design/ChipGroup';
import { sectionLayout } from '../../design/Section';
import { ArtistLinks, MusicLink } from '../components/MusicLinks';
import { Show } from 'solid-js';
import { isPlayingItem, state } from '../../stores';
import { player } from '../../stores/player';
import { formatRecordType } from '../lib/releaseFormat';
import { albumRowCredit } from '../lib/rowCredit';
import { t } from '../../lib/i18n';
import type { AlbumSummary,CatalogItem,Track } from '../../types/music';
import type { PlaybackContextDescriptor } from '../../lib/playbackQueue';
import { playCatalogItem, itemArtist } from '../../lib/catalogItem';
import styles from './Album.module.css';
import { SkeletonRegion, SkeletonRows } from '../../design/Skeleton';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { CatalogResultRow } from '../components/CatalogResultRow';
import { ReleaseShelf } from '../components/ArtistDiscoveryView';
import { openSavedEntityMenu } from '../components/savedEntityActions';
import { CollectionRows, WHOLE_LIST_ROWS } from '../../shell/CollectionView';
import { EntityTrackList } from '../components/EntityTrackList';
import { hasPlayerFeature, playerPlatform } from '../../lib/playerPlatform';
import { PageView, PrimaryScroll } from '../../shell/Page';
import { createAlbumScreen } from './AlbumScreen';

export default function Album() {
  const model = createAlbumScreen();
  return <AlbumView model={model} />;
}

function AlbumView(props: { model: ReturnType<typeof createAlbumScreen> }) {
  const {
    title,
    viewParams,
    profileError,
    profile,
    retryProfile,
    currentProfile,
    membership,
    retryMembership,
    membershipRead,
    membershipFailed,
    libraryTrackList,
    tracklist,
    showToggle,
    view,
    cover,
    displayArtist,
    displayArtists,
    displayTitle,
    metaParts,
    albumContext,
    playAll,
    startAlbumDj,
    shuffle,
    saveItem,
    switchView,
    back,
    search,
    canSearch,
    playable,
    entity,
    libraryCount,
  } = props.model;
  let openCollectionMenu = () => {};

  return (
    <PageView>
      <PrimaryScroll
        class={entityLayout.page}
        ready={() => view() === 'library' ? !membership.loading : !profile.loading}
      >
        <EntityHero name={displayTitle()} kind={formatRecordType(currentProfile()?.record_type) || t('nowPlaying.contextKind.album')}
          back={back} backLabel={t('album.ariaBack')} search={canSearch() ? search.reveal : undefined}
          openMenu={hasPlayerFeature('stationCatalog') ? () => openCollectionMenu() : undefined}
          art={<EntityMenuCover name={displayTitle()} cover={cover()} onOpen={hasPlayerFeature('stationCatalog') ? () => openCollectionMenu() : undefined} />}
          credit={<ArtistLinks music={{ artist: displayArtist(), artists: displayArtists(), view: view(), artistId: membershipRead()?.album.album_artist_id ?? undefined }} />}
          meta={metaParts()}
          actions={<>
            <Show when={player().autoMode.active} fallback={
              <ActionButton tone="primary" icon={<PlayIcon size={16} />} label={t('album.play')} disabled={!playable()} onClick={playAll} />
            }>
              <CollectionActions title={title()}
                tracks={view() === 'library' ? libraryTrackList() : undefined}
                items={view() === 'library' ? undefined : tracklist()} />
            </Show>
            <Show when={hasPlayerFeature('stationCatalog')} fallback={
              <ActionButton icon={menuIcons.shuffle()} label={t('album.shuffle')} disabled={!playable()} onClick={shuffle} />
            }>
              <EntityBookmarkButton entity={entity()} />
              <CollectionControl
                menuActions={() => [
                  ...(!player().autoMode.active ? [
                    { icon: menuIcons.shuffle(), label: t('album.shuffle'), disabled: !playable(), onSelect: shuffle },
                    ...(hasPlayerFeature('dj') ? [{ icon: menuIcons.changeSession(), label: t('autoMode.startDj'), disabled: !playable(), onSelect: startAlbumDj }] : []),
                  ] : []),
                  ...(playerPlatform()?.offlineActions(libraryTrackList()) ?? []),
                ]}
                onMenuReady={(open) => { openCollectionMenu = open; }}
                entity={entity()}
                tracklist={tracklist()}
                deezerId={viewParams().deezerId ?? currentProfile()?.deezer_id ?? undefined} />
            </Show>
            {/* Filters the page to the songs you own; off, it is the whole catalogue. */}
            <Show when={showToggle()}>
              <Chip pressed={view() === 'library'} count={libraryCount()}
                onClick={() => switchView(view() === 'library' ? 'discover' : 'library')}>{t('album.library')}</Chip>
            </Show>
          </>}
        />

        <div class={entityLayout.body}>
          <Show
            when={view() === 'discover' && profile.loading && !currentProfile()}
            fallback={
              <Show
                when={view() === 'library' || currentProfile()}
                fallback={<Show when={profileError()} fallback={<EmptyState>{t('album.noTracklist')}</EmptyState>}><LoadFailed onRetry={() => void retryProfile()} /></Show>}
              >
                <Show when={view() === 'discover'} fallback={
                  <Show when={!membershipFailed()} fallback={
                    <LoadFailed onRetry={() => void retryMembership()} />
                  }>
                    <Show when={!membership.loading && !state.loading} fallback={<SkeletonRegion><div class={sectionLayout.rows}><SkeletonRows count={8} indexed decorative /></div></SkeletonRegion>}>
                      <LibraryView search={search} tracks={libraryTrackList()} albumArtist={displayArtist()} context={albumContext('library')} />
                    </Show>
                  </Show>
                }>
                  <DiscoverView
                    search={search}
                    tracklist={tracklist()}
                    label={currentProfile()?.label || ''}
                    artistName={displayArtist()}
                    moreByArtist={currentProfile()?.more_by_artist ?? []}
                    onPlayItem={(item, queue) => void playCatalogItem(item, queue, albumContext('discover'))}
                    onSaveItem={saveItem}
                  />
                </Show>
              </Show>
            }
          >
            <SkeletonRegion>
              <div class={sectionLayout.rows}><SkeletonRows count={8} indexed decorative /></div>
            </SkeletonRegion>
          </Show>
        </div>
      </PrimaryScroll>
    </PageView>
  );
}

function LibraryView(props: { search: CollectionSearchState; tracks: Track[]; albumArtist: string; context: PlaybackContextDescriptor }) {
  return (
    <Show when={props.tracks.length > 0} fallback={<EmptyState>{t('album.empty')}</EmptyState>}>
      <EntityTrackList search={props.search} tracks={props.tracks} albumArtist={props.albumArtist} context={props.context} />
    </Show>
  );
}

function DiscoverView(props: {
  search: CollectionSearchState;
  tracklist: CatalogItem[];
  label: string;
  artistName: string;
  moreByArtist: AlbumSummary[];
  onPlayItem: (item: CatalogItem, queue?: CatalogItem[]) => void;
  onSaveItem: (item: CatalogItem) => void;
}) {
  const search = props.search;
  const tracks = search.filter(() => props.tracklist, trackSearchFields);
  const position = search.positions(() => props.tracklist);
  return (
    <div class={sectionLayout.stack}>
      <Show when={props.tracklist.length > 0} fallback={<EmptyState>{t('album.noTracklist')}</EmptyState>}>
        <div>
          <Show when={tracks().length} fallback={<NoCollectionMatches />}>
            <div class={sectionLayout.rows}>
              <CollectionRows items={tracks()} threshold={WHOLE_LIST_ROWS}>
                {(item) => (
                  <CatalogResultRow
                    item={item()}
                    index={position(item())}
                    artwork={false}
                    credit={albumRowCredit(itemArtist(item()), props.artistName)}
                    active={isPlayingItem(item())}
                    onPlay={() => props.onPlayItem(item(), tracks())}
                    onDownload={() => props.onSaveItem(item())}
                  />
                )}
              </CollectionRows>
            </div>
          </Show>
          <Show when={props.label}>
            <p class={styles.labelCredit}>℗ {props.label}</p>
          </Show>
        </div>
      </Show>
      <Show when={props.moreByArtist.length > 0 && props.artistName}>
        <ReleaseShelf
          title={t('album.moreBy', { artist: props.artistName })}
          artistName={props.artistName}
          releases={props.moreByArtist}
          renderLink={link => (
            <MusicLink class={link.class} path={link.entity.destination} onMenu={event => void openSavedEntityMenu(link.entity, event)}>
              {link.children}
            </MusicLink>
          )}
        />
      </Show>
    </div>
  );
}
