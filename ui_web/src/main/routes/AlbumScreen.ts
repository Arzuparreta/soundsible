import { albumPage } from '../lib/contentPages';
import { createCollectionSearch } from '../components/CollectionSearch';
import { createEffect, createMemo, createResource, createSignal, on, onCleanup } from 'solid-js';
import { useParams, useNavigate, useSearchParams } from '@solidjs/router';
import { musicLibrary, state } from '../../stores';
import { player } from '../../stores/player';
import { api } from '../../lib/api';
import { coverUrl, hasCoverArt, trackCoverUrl } from '../../lib/media';
import { createCatalogDownload } from '../components/catalogDownload';
import { trackCount } from '../../lib/format';
import { formatReleaseDate, formatTotalDuration } from '../lib/releaseFormat';
import { shuffled } from '../../lib/shuffle';
import { albumPath, artistKey, artistPath, decodeArtistName, parseViewParams } from '../../lib/artistRoute';
import type { AlbumProfile,CatalogAlbum,CatalogItem,Track } from '../../types/music';
import type { PlaybackContextDescriptor } from '../../lib/playbackQueue';
import { useCatalogCollection, playCatalogItem, cancelCatalogResolve } from '../../lib/catalogItem';
import { startDjFromCatalog, startDjFromTracks } from '../lib/djStart';
import { tracksByIds } from '../lib/catalogTracks';
import { navigateBackOr } from '../../lib/scrollHistory';
import { tabRoot } from '../../lib/tabMemory';
import { hasPlayerFeature, playerPlatform } from '../../lib/playerPlatform';

type ViewMode = 'discover' | 'library';

/** What the engine answered about this record in the library. A failed read is
 * kept apart from an empty one: only the second means "not owned". */
type Membership = { ok: true; album: CatalogAlbum; trackIds: string[] } | { ok: false };

export function createAlbumScreen() {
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
      return await albumPage(albumTitle, albumArtist, deezerId, aborter.signal);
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

  const saveItem = createCatalogDownload(albumEvidence);

  const switchView = (mode: ViewMode) => {
    setSearchParams({ view: mode }, { replace: true });
  };

  const back = () => navigateBackOr(
    navigate,
    view() === 'library'
      ? '/'
      : (tabRoot('/search') ?? (artistName() ? artistPath(artistName(), { view: 'discover' }) : '/search')),
  );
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

  return {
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
  };
}
