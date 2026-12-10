import { type CollectionSearchState } from '../components/CollectionSearch';
import { EntityHero, EntityMenuCover, entityLayout } from '../../shell/EntityHero';
import { openSavedEntityMenu } from '../components/savedEntityActions';
import { CollectionControl, EntityBookmarkButton } from '../components/CollectionControl';
import { ActionButton } from '../../design/ActionButton';
import { Chip } from '../../design/ChipGroup';
import { CollectionActions } from '../components/CollectionActions';
import { openActionMenu } from '../../design/ActionMenu';
import { PlayIcon, SimilarMusicIcon, menuIcons } from '../../design/icons';
import { CoverImage } from '../../shell/CoverImage';
import { MusicLink } from '../components/MusicLinks';
import { Show } from 'solid-js';
import { isPlayingItem, state } from '../../stores';
import { player } from '../../stores/player';
import { hasPlayerFeature, playerPlatform } from '../../lib/playerPlatform';
import { artistPath } from '../../lib/artistRoute';
import { t } from '../../lib/i18n';
import type { AlbumSummary,CatalogItem,Track } from '../../types/music';
import type { PlaybackContextDescriptor } from '../../lib/playbackQueue';
import { playCatalogItem } from '../../lib/catalogItem';
import styles from './Artist.module.css';
import { coverGradient } from '../../lib/cover';
import { SkeletonCards, SkeletonRegion, SkeletonRows } from '../../design/Skeleton';
import { railLayout } from '../../design/Rail';
import { sectionLayout, SkeletonSection } from '../../design/Section';
import { mediaCard } from '../../design/MediaCard';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { CatalogResultRow } from '../components/CatalogResultRow';
import { ArtistDiscoveryView, fansLabel } from '../components/ArtistDiscoveryView';
import { EntityTrackList } from '../components/EntityTrackList';
import { PageView, PrimaryScroll } from '../../shell/Page';
import { createArtistScreen } from './ArtistScreen';

export default function Artist() {
  const model = createArtistScreen();
  return <ArtistView model={model} />;
}

function ArtistView(props: { model: ReturnType<typeof createArtistScreen> }) {
  const {
    navigate,
    name,
    viewParams,
    profileError,
    profile,
    retryProfile,
    currentProfile,
    membership,
    retryMembership,
    membershipFailed,
    libraryTrackList,
    topTracks,
    albums,
    singlesEps,
    latestRelease,
    related,
    candidates,
    radioBusy,
    djBusy,
    showToggle,
    view,
    cover,
    artistContext,
    playAll,
    shuffle,
    startArtistRadio,
    podcastPlaying,
    startArtistDj,
    saveItem,
    switchView,
    back,
    search,
    canSearch,
    playable,
    radioLabel,
    entity,
    libraryCount,
  } = props.model;
  let openCollectionMenu = () => {};

  /** Other artists the catalogue matched for this name, in the shared sheet:
   * it owns focus, Escape and the way back, and is never clipped by the page. */
  const chooseCandidate = () => {
    const current = viewParams().deezerId ?? currentProfile()?.deezer_id;
    openActionMenu({
      title: t('artist.notThisArtist'),
      subtitle: name(),
      actions: candidates().map((c) => ({
        icon: <span class={styles.candidateAvatar} style={{ background: coverGradient(c.name) }}><CoverImage src={c.picture} /></span>,
        label: `${c.name} · ${fansLabel(c.nb_fans)}`,
        selected: !!current && c.deezer_id === current,
        onSelect: () => navigate(artistPath(name(), { deezerId: c.deezer_id, view: 'discover' })),
      })),
    });
  };

  return (
    <PageView>
      <PrimaryScroll
        class={entityLayout.page}
        ready={() => view() === 'library' ? !membership.loading : !profile.loading}
      >
        <EntityHero name={name()} kind={t('nowPlaying.contextKind.artist')} back={back} backLabel={t('artist.ariaBack')}
          search={canSearch() ? search.reveal : undefined}
          openMenu={hasPlayerFeature('stationCatalog') ? () => openCollectionMenu() : undefined}
          art={<EntityMenuCover name={name()} cover={cover()} round onOpen={hasPlayerFeature('stationCatalog') ? () => openCollectionMenu() : undefined} />}
          meta={[currentProfile()?.metadata?.nb_fans ? fansLabel(currentProfile()!.metadata!.nb_fans) : '']}
          actions={<>
            <Show when={player().autoMode.active} fallback={
              <ActionButton tone="primary" icon={<PlayIcon size={16} />} label={t('artist.play')} disabled={!playable()} onClick={playAll} />
            }>
              <CollectionActions title={name()}
                tracks={view() === 'library' ? libraryTrackList() : undefined}
                items={view() === 'library' ? undefined : topTracks()} />
            </Show>
            <Show when={hasPlayerFeature('radio')}><ActionButton icon={<SimilarMusicIcon size={16} />} label={radioLabel()} busy={radioBusy()}
              disabled={!playable() || radioBusy()} onClick={() => void startArtistRadio()} /></Show>
            <Show when={hasPlayerFeature('stationCatalog')} fallback={
              <ActionButton icon={menuIcons.shuffle()} label={t('artist.shuffle')} disabled={!playable()} onClick={shuffle} />
            }>
              <EntityBookmarkButton entity={entity()} />
              <CollectionControl
                menuActions={() => [
                  ...(!player().autoMode.active ? [
                    { icon: menuIcons.shuffle(), label: t('artist.shuffle'), disabled: !playable(), onSelect: shuffle },
                    ...(hasPlayerFeature('dj') ? [{ icon: menuIcons.changeSession(), label: t('autoMode.startDj'), disabled: !playable() || djBusy() || podcastPlaying(), onSelect: () => void startArtistDj() }] : []),
                  ] : []),
                  ...(candidates().length ? [{ icon: menuIcons.artist(), label: t('artist.notThisArtist'), onSelect: chooseCandidate }] : []),
                  ...(playerPlatform()?.offlineActions(libraryTrackList()) ?? []),
                ]}
                onMenuReady={(open) => { openCollectionMenu = open; }}
                entity={entity()}
                deezerId={viewParams().deezerId ?? (currentProfile()?.deezer_id || undefined)} />
            </Show>
            {/* Filters the page to the songs you own; off, it is the whole catalogue. */}
            <Show when={showToggle()}>
              <Chip pressed={view() === 'library'} count={libraryCount()}
                onClick={() => switchView(view() === 'library' ? 'discover' : 'library')}>{t('artist.library')}</Chip>
            </Show>
          </>}
        />

        <div class={entityLayout.body}>
          <Show
            when={view() === 'discover' && profile.loading && !currentProfile()}
            fallback={
              <Show
                when={view() === 'library' || currentProfile()}
                fallback={<Show when={profileError()} fallback={<EmptyState>{t('artist.noCatalogData')}</EmptyState>}><LoadFailed onRetry={() => void retryProfile()} /></Show>}
              >
                <Show when={view() === 'discover'} fallback={
                  <LibraryView search={search} tracks={libraryTrackList()} loading={state.loading || membership.loading}
                    failed={membershipFailed()} onRetry={() => void retryMembership()} context={artistContext('library')} />
                }>
                  <DiscoverView
                    search={search}
                    topTracks={topTracks()}
                    albums={albums()}
                    singlesEps={singlesEps()}
                    latestRelease={latestRelease()}
                    related={related()}
                    loading={profile.loading}
                    onPlayItem={(item, queue) => void playCatalogItem(item, queue, artistContext('discover'))}
                    onSaveItem={saveItem}
                    artistName={name()}
                  />
                </Show>
              </Show>
            }
          >
            <SkeletonRegion class={sectionLayout.stack}>
              <SkeletonSection>
                <div class={sectionLayout.rows}><SkeletonRows count={5} indexed decorative /></div>
              </SkeletonSection>
              <SkeletonSection>
                <SkeletonCards class={railLayout.rail} cardClass={mediaCard.card} layout="rail" lines={2} decorative />
              </SkeletonSection>
            </SkeletonRegion>
          </Show>
        </div>
      </PrimaryScroll>
    </PageView>
  );
}

function LibraryView(props: { search: CollectionSearchState; tracks: Track[]; loading: boolean; failed: boolean; onRetry: () => void; context: PlaybackContextDescriptor }) {
  return (
    <Show when={!props.failed} fallback={
      <LoadFailed onRetry={() => props.onRetry()} />
    }>
      <Show when={props.tracks.length > 0} fallback={<Show when={props.loading} fallback={<EmptyState>{t('artist.empty')}</EmptyState>}><SkeletonRegion><div class={sectionLayout.rows}><SkeletonRows count={8} indexed decorative /></div></SkeletonRegion></Show>}>
        <EntityTrackList search={props.search} tracks={props.tracks} context={props.context} />
      </Show>
    </Show>
  );
}

function DiscoverView(props: {
  search: CollectionSearchState;
  topTracks: CatalogItem[];
  albums: AlbumSummary[];
  singlesEps: AlbumSummary[];
  latestRelease: AlbumSummary | null;
  related: Array<{ deezer_id: string; name: string; picture: string; nb_fans: number }>;
  loading: boolean;
  onPlayItem: (item: CatalogItem, queue?: CatalogItem[]) => void;
  onSaveItem: (item: CatalogItem) => void;
  artistName: string;
}) {
  return <ArtistDiscoveryView search={props.search} topTracks={props.topTracks} albums={props.albums} singlesEps={props.singlesEps}
    latestRelease={props.latestRelease} related={props.related} loading={props.loading} artistName={props.artistName}
    renderSong={(item, _index, queue, rank) => <CatalogResultRow item={item} index={rank} credit="album" active={isPlayingItem(item)}
      onPlay={() => props.onPlayItem(item, queue())} onDownload={() => props.onSaveItem(item)} />}
    renderLink={link => <MusicLink class={link.class} path={link.entity.destination} onMenu={event => void openSavedEntityMenu(link.entity, event)}>{link.children}</MusicLink>} />;
}
