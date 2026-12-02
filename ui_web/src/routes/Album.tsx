import { NoCollectionMatches, createCollectionSearch, type CollectionSearchState } from '../components/CollectionSearch';
import { trackSearchFields } from '../lib/librarySearch';
import { EntityHero, EntityMenuCover, entityLayout } from '../components/EntityHero';
import { CollectionControl, EntityBookmarkButton } from '../components/CollectionControl';
import Button from '../components/Button';
import { CollectionActions } from '../components/CollectionActions';
import { PlayIcon, menuIcons } from '../components/icons';
import { ActionButton } from '../design/ActionButton';
import { Chip } from '../design/ChipGroup';
import { sectionLayout } from '../design/Section';
import { ArtistLinks, MusicLink } from '../components/MusicLinks';
import { createEffect, createMemo, createResource, createSignal, on, Show, onCleanup } from 'solid-js';
import { useParams, useNavigate, useSearchParams } from '@solidjs/router';
import { musicLibrary, isPlayingItem, state } from '../stores';
import { player } from '../stores/player';
import { api } from '../lib/api';
import { coverUrl, hasCoverArt, trackCoverUrl } from '../lib/media';
import { createCatalogDownload } from '../lib/catalogDownload';
import { trackCount } from '../lib/format';
import { formatRecordType, formatReleaseDate, formatTotalDuration } from '../lib/releaseFormat';
import { albumRowCredit } from '../lib/rowCredit';
import { shuffled } from '../lib/shuffle';
import { albumPath, artistKey, artistPath, decodeArtistName, parseViewParams } from '../lib/artistRoute';
import { t } from '../lib/i18n';
import type { AlbumProfile, AlbumSummary, CatalogAlbum, CatalogItem, Track } from '../types/music';
import type { PlaybackContextDescriptor } from '../lib/playbackQueue';
import { useCatalogCollection, playCatalogItem, cancelCatalogResolve, itemArtist } from '../lib/catalogItem';
import { startDjFromCatalog, startDjFromTracks } from '../lib/djStart';
import { tracksByIds } from '../lib/catalogTracks';
import styles from './Album.module.css';
import { SkeletonRegion, SkeletonRows } from '../design/Skeleton';
import { EmptyState } from '../components/EmptyState';
import { CatalogResultRow } from '../components/CatalogResultRow';
import { ReleaseShelf } from '../components/ArtistDiscoveryView';
import { openSavedEntityMenu } from '../components/savedEntityActions';
import { navigateBackOr, registerPrimaryScroll } from '../lib/scrollHistory';
import { CollectionRows, WHOLE_LIST_ROWS } from '../components/CollectionView';
import { EntityTrackList } from '../components/EntityTrackList';
import { tabRoot } from '../lib/tabMemory';
import { hasPlayerFeature, playerPlatform } from '../lib/playerPlatform';

type ViewMode = 'discover' | 'library';

/** What the engine answered about this record in the library. A failed read is
 * kept apart from an empty one: only the second means "not owned". */
type Membership = { ok: true; album: CatalogAlbum; trackIds: string[] } | { ok: false };

/** Album detail page with discover/library toggle.
 * Reached by tapping an album card from the artist page or search. */
export default function Album() {
  const params = useParams();
  const [searchParams, setSearchParams] = useSearchParams();
  const navigate = useNavigate();
  const title = createMemo(() => decodeArtistName(params.name));
  const viewParams = createMemo(() => parseViewParams(searchParams as Record<string, string | undefined>));
  const artistName = createMemo(() => (searchParams as Record<string, string | undefined>).artist || '');
  const offline = () => playerPlatform()?.clientAlbums() !== undefined;

  let aborter: AbortController | undefined;

  const fetchAlbum = async (albumTitle: string, albumArtist: string, deezerId?: string): Promise<AlbumProfile | null> => {
    aborter?.abort();
    aborter = new AbortController();
    try {
      return await api.getAlbumProfile(albumTitle, albumArtist, deezerId, aborter.signal);
    } catch (e) {
      if (e instanceof Error && e.name === 'AbortError') return null;
      throw e;
    }
  };

  const [profileError, setProfileError] = createSignal(false);
  // Compared by value: switching Discover / My library rewrites the query
  // string, and a fresh object each time fetched the record again and blanked
  // the page under the user's tap.
  const profileKey = createMemo(() => ({ t: title(), a: artistName(), id: viewParams().deezerId }), undefined,
    { equals: (a, b) => a.t === b.t && a.a === b.a && a.id === b.id });
  const [profile, { refetch: retryProfile }] = createResource(
    () => !offline() && profileKey(),
    async (args) => {
      setProfileError(false);
      try { return await fetchAlbum(args.t, args.a, args.id); }
      catch { setProfileError(true); return null; }
    },
  );

  const currentProfile = () => offline() || profile.loading ? null : profile();

  onCleanup(() => {
    aborter?.abort();
    cancelCatalogResolve();
  });

  // Which songs are on a record is the engine's answer, and a catalog id in the
  // link is what lets us ask for it. Matching on the title is how two different
  // records called "Greatest Hits" used to play as one, and how a compilation
  // lost the tracks whose credits did not repeat the album artist.
  //
  // The fallback stays for links that carry no id — a Deezer result, an album
  // named in search — where a name is genuinely all there is. A link with an id
  // never falls back to it, not even when the read fails: the page says so and
  // retries the same id instead.
  const [membership, { refetch: retryMembership }] = createResource(
    () => !offline() && viewParams().albumId,
    (albumId): Promise<Membership> => api.getLibraryAlbum(albumId).then(
      (res) => ({ ok: true, album: res.album, trackIds: res.track_ids ?? [] }),
      () => ({ ok: false }),
    ),
  );
  const membershipRead = () => {
    if (offline()) {
      const id = viewParams().albumId;
      const album = playerPlatform()?.clientAlbums()?.find(row => row.id === id);
      if (!album) return undefined;
      const trackIds = musicLibrary().filter(track =>
        (track.album_id || `offline:${track.album_artist || track.artist}:${track.album}`) === id,
      ).map(track => track.id);
      return { ok: true as const, album, trackIds };
    }
    // A disabled resource retains its last result. A name-only link must not
    // inherit another record's artwork, credits or year from that result.
    if (!viewParams().albumId) return undefined;
    const read = membership.loading ? undefined : membership();
    return read?.ok ? read : undefined;
  };
  const membershipFailed = () => !offline() && !!viewParams().albumId && !membership.loading && membership()?.ok === false;

  const libraryTrackList = createMemo<Track[]>(() => {
    if (viewParams().albumId) return tracksByIds(membershipRead()?.trackIds ?? []);
    // artistKey folds the same Unicode/casing differences on both sides; the
    // album title is matched with it too so the two comparisons stay consistent.
    const tKey = artistKey(title());
    const aKey = artistKey(artistName());
    if (!tKey) return [];
    return musicLibrary().filter((t) => {
      const matchAlbum = artistKey(t.album) === tKey;
      const matchArtist = artistKey(t.artist) === aKey || artistKey(t.album_artist) === aKey;
      return matchAlbum && (aKey ? matchArtist : true);
    });
  });

  const tracklist = createMemo<CatalogItem[]>(() => currentProfile()?.tracklist ?? []);
  // A library link (it carries the record's catalog id) keeps its library tab
  // while the read is pending or after it failed; only an answered empty read
  // says the record is no longer owned.
  const inLibrary = createMemo(() => {
    if (viewParams().albumId) {
      if (membership.loading || membershipFailed()) return true;
      return (membershipRead()?.trackIds.length ?? 0) > 0;
    }
    return currentProfile()?.in_library ?? libraryTrackList().length > 0;
  });
  const showToggle = createMemo(() => hasPlayerFeature('stationCatalog') && (inLibrary() || viewParams().view === 'library'));

  const view = () => !hasPlayerFeature('stationCatalog') ? 'library' : viewParams().view;

  /** The sleeve the user owns: the catalog's cover track, else the first owned
   * song with artwork. */
  const localCover = createMemo(() => {
    const coverTrack = membershipRead()?.album.cover_track_id;
    if (coverTrack) return coverUrl(coverTrack);
    const track = libraryTrackList().find((tr) => hasCoverArt(tr));
    return track ? trackCoverUrl(track) : undefined;
  });
  /** The library copy shows its own sleeve; the catalogue listing shows the
   * catalogue's, and either falls back to the other when it has none. */
  const cover = () => view() === 'library'
    ? localCover() || currentProfile()?.cover || undefined
    : currentProfile()?.cover || localCover();
  /** What the shown tab holds: the owned songs, or the catalogue listing. */
  const shownCount = () => view() === 'library'
    ? (membership.loading || membershipFailed() ? undefined : libraryTrackList().length)
    : tracklist().length || undefined;
  const year = () => currentProfile()?.year ?? membershipRead()?.album.year ?? undefined;
  const displayArtist = () => currentProfile()?.artist || artistName();
  // Only the profile's structured list: a name such as "Earth, Wind & Fire"
  // must never be split on its comma.
  const displayArtists = () => currentProfile()?.artists?.length ? currentProfile()!.artists : undefined;
  const displayTitle = () => currentProfile()?.title || title();
  const totalDuration = () => {
    if (view() === 'library') {
      if (membership.loading || membershipFailed()) return 0;
      return membershipRead()?.album.duration || libraryTrackList().reduce((sum, tr) => sum + (tr.duration ?? 0), 0);
    }
    return currentProfile()?.duration || tracklist().reduce((sum, item) => sum + (item.duration ?? 0), 0);
  };
  const metaParts = createMemo(() => {
    const parts: string[] = [];
    const date = formatReleaseDate(currentProfile()?.release_date, year());
    if (date) parts.push(date);
    const n = shownCount();
    if (n) parts.push(trackCount(n));
    const runtime = formatTotalDuration(totalDuration());
    if (runtime) parts.push(runtime);
    return parts;
  });

  /**
   * This record as a context, for the tab it is played from. The queue's card
   * leads back here, to the same tab — the library copy and the catalog
   * listing are not the same list of songs.
   */
  const albumContext = (mode: ViewMode = view()): PlaybackContextDescriptor => ({
    id: `album:${title()}`,
    kind: 'album',
    label: title(),
    cover: cover(),
    destination: albumPath(title(), artistName(), {
      view: mode,
      albumId: mode === 'library' ? viewParams().albumId : undefined,
      deezerId: viewParams().deezerId,
    }),
  });

  const playAll = () => {
    const context = albumContext();
    if (player().autoMode.active) {
      // An album is one source for the DJ, never a list of requests.
      if (view() === 'library') void player().actions.startDjSelection(libraryTrackList(), title());
      else void useCatalogCollection(tracklist(), title(), 'start');
      return;
    }
    if (view() === 'library') {
      const tracks = libraryTrackList();
      if (tracks.length > 0) player().actions.playFrom(tracks, 0, { context });
    } else {
      const items = tracklist();
      if (items.length === 0) return;
      void playCatalogItem(items[0], items, context);
    }
  };

  /** From NORMAL, the same start the DJ's own Play button makes. */
  const startAlbumDj = () => {
    if (view() === 'library') startDjFromTracks(libraryTrackList(), title());
    else void startDjFromCatalog(tracklist(), title());
  };

  const shuffle = () => {
    const context = albumContext();
    if (player().autoMode.active) {
      if (view() === 'library') void player().actions.startDjSelection(libraryTrackList(), title());
      else void useCatalogCollection(tracklist(), title(), 'start');
      return;
    }
    if (view() === 'library') {
      player().actions.playShuffled(libraryTrackList(), context);
    } else {
      const items = tracklist();
      if (items.length === 0) return;
      const order = shuffled(items);
      void playCatalogItem(order[0], order, context);
    }
  };

  /** This record, as the place a downloaded song is filed: without it the
   * song lands under whatever release YouTube tags it with, as its track 1. */
  const albumEvidence = (item: CatalogItem) => {
    const profile = currentProfile();
    if (!profile?.resolved) return {};
    const position = (value: unknown) => (typeof value === 'number' && value > 0 ? value : undefined);
    return {
      album: profile.title || title(),
      album_artist: profile.artist || artistName() || undefined,
      track_number: position(item.raw?.track_number),
      disc_number: position(item.raw?.disc_number),
      year: profile.year ?? undefined,
    };
  };

  const { saving, saveItem } = createCatalogDownload(albumEvidence);

  const switchView = (mode: ViewMode) => {
    setSearchParams({ view: mode }, { replace: true });
  };

  const back = () => navigateBackOr(
    navigate,
    view() === 'library'
      ? '/'
      : (tabRoot('/search') ?? (artistName() ? artistPath(artistName(), { view: 'discover' }) : '/search')),
  );
  let openCollectionMenu = () => {};
  const search = createCollectionSearch();
  createEffect(on([profileKey, view, () => viewParams().albumId], search.reset, { defer: true }));
  const canSearch = () => view() === 'library'
    ? !membership.loading && !state.loading && !membershipFailed() && libraryTrackList().length > 0
    : tracklist().length > 0;
  const playable = () => view() === 'library' ? libraryTrackList().length > 0 : tracklist().length > 0;

  const entity = () => ({
    kind: 'album' as const,
    name: title(),
    artist: artistName(),
    cover: cover(),
    destination: albumPath(title(), artistName(), { view: view(), albumId: viewParams().albumId, deezerId: viewParams().deezerId }),
  });

  const libraryCount = () => membership.loading || membershipFailed() ? undefined : libraryTrackList().length;

  return (
    <div class="view">
      <div
        ref={(element) => registerPrimaryScroll(element, () => view() === 'library' ? !membership.loading : !profile.loading)}
        class={entityLayout.page}
        data-primary-scroll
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
                fallback={<EmptyState tone={profileError() ? 'danger' : undefined}>{profileError() ? t('common.loadFailed') : t('album.noTracklist')} <Show when={profileError()}><Button class={entityLayout.retry} variant="secondary" size="sm" onClick={() => void retryProfile()}>{t('common.retry')}</Button></Show></EmptyState>}
              >
                <Show when={view() === 'discover'} fallback={
                  <Show when={!membershipFailed()} fallback={
                    <EmptyState tone="danger">{t('common.loadFailed')} <Button class={entityLayout.retry} variant="secondary" size="sm" onClick={() => void retryMembership()}>{t('common.retry')}</Button></EmptyState>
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
                    saving={saving()}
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
      </div>
    </div>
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
  saving: Set<string>;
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
                    saving={props.saving.has(item().id)}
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
