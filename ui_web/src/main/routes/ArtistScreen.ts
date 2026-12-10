import { artistPage } from '../lib/contentPages';
import { createCollectionSearch } from '../components/CollectionSearch';
import { blockedByPodcast, firstPlayable, startDjFromCatalog, startDjFromTracks } from '../lib/djStart';
import { createEffect, createMemo, createResource, createSignal, on, onCleanup } from 'solid-js';
import { useParams, useNavigate, useSearchParams } from '@solidjs/router';
import { musicLibrary } from '../../stores';
import { player } from '../../stores/player';
import { api } from '../../lib/api';
import { hasPlayerFeature, playerPlatform } from '../../lib/playerPlatform';
import { hasCoverArt, trackCoverUrl } from '../../lib/media';
import { createCatalogDownload } from '../components/catalogDownload';
import { shuffled } from '../../lib/shuffle';
import { toast } from '../../lib/toast';
import { isPodcastTrack } from '../../lib/track';
import { artistKey, artistPath, decodeArtistName, parseViewParams } from '../../lib/artistRoute';
import { t } from '../../lib/i18n';
import type { ArtistProfile,CatalogItem,Track } from '../../types/music';
import type { PlaybackContextDescriptor } from '../../lib/playbackQueue';
import { useCatalogCollection, playCatalogItem, cancelCatalogResolve, catalogReleaseEvidence } from '../../lib/catalogItem';
import { tracksByIds } from '../lib/catalogTracks';
import { navigateBackOr } from '../../lib/scrollHistory';
import { tabRoot } from '../../lib/tabMemory';

type ViewMode = 'discover' | 'library';

/** What the engine answered about the artist's songs in the library. A failed
 * read is kept apart from an empty one: only the second means "not owned". */
type Membership = { ok: true; trackIds: string[] } | { ok: false };

export function createArtistScreen() {
  const params = useParams();
  const [searchParams, setSearchParams] = useSearchParams();
  const navigate = useNavigate();
  const name = createMemo(() => decodeArtistName(params.name));
  const viewParams = createMemo(() => parseViewParams(searchParams as Record<string, string | undefined>));
  const offline = () => playerPlatform()?.clientAlbums() !== undefined;

  let aborter: AbortController | undefined;

  const fetchProfile = async (artistName: string, deezerId?: string): Promise<ArtistProfile | null> => {
    aborter?.abort();
    aborter = new AbortController();
    try {
      return await artistPage(artistName, deezerId, aborter.signal);
    } catch (e) {
      if (e instanceof Error && e.name === 'AbortError') return null;
      throw e;
    }
  };

  const [profileError, setProfileError] = createSignal(false);
  // Compared by value: switching Discover / My library rewrites the query
  // string, and a fresh object each time fetched the profile again and blanked
  // the page under the user's tap.
  const profileKey = createMemo(() => ({ n: name(), id: viewParams().deezerId }), undefined,
    { equals: (a, b) => a.n === b.n && a.id === b.id });
  const [profile, { refetch: retryProfile }] = createResource(
    () => !offline() && profileKey(),
    async (args) => {
      setProfileError(false);
      try { return await fetchProfile(args.n, args.id); }
      catch { setProfileError(true); return null; }
    },
  );

  const currentProfile = () => offline() || profile.loading ? null : profile();

  let disposed = false;
  let actionEpoch = 0;
  // Each busy flag belongs to the action that set it, so a later action that
  // makes an earlier one stale does not leave the earlier button disabled.
  let radioOwner = 0;
  let djOwner = 0;

  onCleanup(() => {
    disposed = true;
    actionEpoch++;
    aborter?.abort();
    cancelCatalogResolve();
  });

  // Who performs on what is the engine's answer (`track_artists`), and when the
  // link carried a catalog id we take it: matching the display string here made
  // "Björk & Rosalía" a third artist and hid the duet from both of them.
  //
  // The fallback is not debt. An artist name is also reachable from a song row
  // and from a Deezer result, neither of which has an id to carry, so the old
  // comparison stays as the answer for names that arrived without one. A link
  // with an id never falls back to it, not even when the read fails: the page
  // says so and retries the same id instead.
  const [membership, { refetch: retryMembership }] = createResource(
    () => !offline() && viewParams().artistId,
    (artistId): Promise<Membership> => api.getLibraryArtist(artistId).then(
      (res) => ({ ok: true, trackIds: res.track_ids ?? [] }),
      () => ({ ok: false }),
    ),
  );
  // Solid retains the previous result when a name-only link disables this
  // resource; that previous artist's error must not hide the current tracks.
  const membershipFailed = () => !offline() && !!viewParams().artistId && !membership.loading && membership()?.ok === false;

  const libraryTrackList = createMemo<Track[]>(() => {
    if (viewParams().artistId) {
      if (offline()) return musicLibrary().filter(track => (track.artist_id || `offline:${track.artist}`) === viewParams().artistId);
      const read = membership.loading ? undefined : membership();
      return read?.ok ? tracksByIds(read.trackIds) : [];
    }
    const n = artistKey(name());
    if (!n) return [];
    return musicLibrary().filter(
      (t) => artistKey(t.artist) === n || artistKey(t.album_artist) === n
        || t.artists?.some((artist) => artistKey(artist) === n),
    );
  });

  const topTracks = createMemo<CatalogItem[]>(() => currentProfile()?.top_tracks ?? []);
  const albums = createMemo(() => currentProfile()?.albums ?? []);
  const singlesEps = createMemo(() => currentProfile()?.singles_eps ?? []);
  const latestRelease = createMemo(() => currentProfile()?.latest_release ?? null);
  const related = createMemo(() => currentProfile()?.related_artists ?? []);
  const candidates = createMemo(() => currentProfile()?.candidates ?? []);
  const [radioBusy, setRadioBusy] = createSignal(false);
  const [djBusy, setDjBusy] = createSignal(false);
  // A library link (it carries the artist's catalog id) keeps its library tab
  // while the read is pending or after it failed; only an answered empty read
  // says the artist is no longer owned.
  const inLibrary = createMemo(() => {
    if (offline()) return libraryTrackList().length > 0;
    if (viewParams().artistId) {
      if (membership.loading || membershipFailed()) return true;
      const read = membership();
      return !!read?.ok && read.trackIds.length > 0;
    }
    return currentProfile()?.in_library ?? libraryTrackList().length > 0;
  });

  const showToggle = createMemo(() => hasPlayerFeature('stationCatalog') && (inLibrary() || viewParams().view === 'library'));

  createEffect(
    on(
      () => JSON.stringify([name(), viewParams().deezerId ?? '']),
      () => {
        actionEpoch++;
        radioOwner = 0;
        djOwner = 0;
        setRadioBusy(false);
        setDjBusy(false);
      },
      { defer: true },
    ),
  );
  const view = () => !hasPlayerFeature('stationCatalog') ? 'library' : viewParams().view;

  /** The catalogue picture, or the artwork of a song the user owns when the
   * catalogue has none or could not be reached. */
  const localCover = createMemo(() => {
    const track = libraryTrackList().find((tr) => hasCoverArt(tr));
    return track ? trackCoverUrl(track) : undefined;
  });
  const cover = () => currentProfile()?.metadata?.picture || localCover();

  /** This artist as a context, leading back to the tab it was played from. */
  const artistContext = (mode: ViewMode = view()): PlaybackContextDescriptor => ({
    id: `artist:${name()}`,
    kind: 'artist',
    label: name(),
    cover: cover(),
    destination: artistPath(name(), {
      view: mode,
      // The artist the page settled on, when the link itself named none.
      deezerId: viewParams().deezerId ?? (currentProfile()?.deezer_id || undefined),
      artistId: mode === 'library' ? viewParams().artistId : undefined,
    }),
  });

  const playAll = () => {
    const context = artistContext();
    if (player().autoMode.active) {
      // An artist is one source for the DJ, never a list of requests.
      if (view() === 'library') void player().actions.startDjSelection(libraryTrackList(), name());
      else void useCatalogCollection(topTracks(), name(), 'start');
      return;
    }
    if (view() === 'library') {
      const tracks = libraryTrackList();
      if (tracks.length > 0) player().actions.playFrom(tracks, 0, { context });
    } else {
      const items = topTracks();
      if (items.length === 0) return;
      void playCatalogItem(items[0], items, context);
    }
  };

  const shuffle = () => {
    const context = artistContext();
    if (player().autoMode.active) {
      if (view() === 'library') void player().actions.startDjSelection(libraryTrackList(), name());
      else void useCatalogCollection(topTracks(), name(), 'start');
      return;
    }
    if (view() === 'library') {
      player().actions.playShuffled(libraryTrackList(), context);
    } else {
      const items = topTracks();
      if (items.length === 0) return;
      const order = shuffled(items);
      void playCatalogItem(order[0], order, context);
    }
  };

  const startArtistRadio = async () => {
    if (radioBusy()) return;
    const token = ++actionEpoch;
    const isCurrent = () => !disposed && token === actionEpoch;
    radioOwner = token;
    setRadioBusy(true);
    try {
      if (view() === 'library') {
        const seed = libraryTrackList()[0];
        if (!seed) return;
        await player().actions.startRadio(seed);
        return;
      }
      const candidates = topTracks().slice(0, 10);
      if (candidates.length === 0) return;
      const found = await firstPlayable(candidates, isCurrent);
      if (!isCurrent()) return;
      if (!found) {
        toast.error(t('search.noPreview'));
        return;
      }
      await player().actions.startRadio(found.track);
    } catch {
      if (isCurrent()) toast.error(t('search.noPreview'));
    } finally {
      if (!disposed && radioOwner === token) setRadioBusy(false);
    }
  };

  const podcastPlaying = () => Boolean(player().playback.currentTrack && isPodcastTrack(player().playback.currentTrack!));

  const startArtistDj = async () => {
    if (djBusy() || blockedByPodcast()) return;
    if (view() === 'library') {
      startDjFromTracks(libraryTrackList(), name());
      return;
    }
    const token = ++actionEpoch;
    const isCurrent = () => !disposed && token === actionEpoch;
    djOwner = token;
    setDjBusy(true);
    try {
      await startDjFromCatalog(topTracks(), name(), isCurrent);
    } finally {
      if (!disposed && djOwner === token) setDjBusy(false);
    }
  };

  const saveItem = createCatalogDownload(catalogReleaseEvidence);

  const switchView = (mode: ViewMode) => {
    setSearchParams({ view: mode }, { replace: true });
  };

  const back = () => navigateBackOr(
    navigate,
    view() === 'library' ? '/' : (tabRoot('/search') ?? '/search'),
  );
  // On the catalogue view the field filters the top tracks only, and says so.
  const search = createCollectionSearch(() => view() === 'discover' ? t('artist.filterTopTracks') : undefined);
  createEffect(on([profileKey, view, () => viewParams().artistId], search.reset, { defer: true }));
  const canSearch = () => view() === 'library'
    ? !membershipFailed() && libraryTrackList().length > 0
    : topTracks().length > 0;
  const playable = () => view() === 'library' ? libraryTrackList().length > 0 : topTracks().length > 0;
  const radioLabel = () => t(player().autoMode.active ? 'modeChange.startRadio' : 'trackActions.startRadio');

  const entity = () => ({
    kind: 'artist' as const,
    name: name(),
    cover: cover(),
    destination: artistPath(name(), { view: view(), artistId: viewParams().artistId, deezerId: viewParams().deezerId }),
  });

  const libraryCount = () => membership.loading || membershipFailed() ? undefined : libraryTrackList().length;

  return {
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
  };
}
