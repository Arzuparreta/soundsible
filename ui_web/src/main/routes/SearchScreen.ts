import { searchPage } from '../lib/contentPages';
import { syncSavedEntities } from '../../lib/savedEntities';
import { focusRequestedSearch } from '../../lib/searchFocus';
import { createEffect, createMemo, createSignal, onCleanup, onMount, untrack, type JSX } from 'solid-js';
import { useNavigate, useSearchParams } from '@solidjs/router';
import { api } from '../../lib/api';
import { state } from '../../stores';
import { player } from '../../stores/player';
import { coverUrl } from '../../lib/media';
import { createCatalogDownload } from '../components/catalogDownload';
import { artistPath, albumPath } from '../../lib/artistRoute';
import { parseYouTubeInput } from '../lib/youtube';
import { resultCredit } from '../../lib/queueDiscovery';
import { prefetchPreviews } from '../../lib/prefetch';
import { t as tr } from '../../lib/i18n';
import { forgetSearch, loadRecentSearches, rememberSearch } from '../../lib/searchHistory';
import { catalogRecordingQuery, catalogPreviewId, itemArtist, playCatalogItem, cancelCatalogResolve, catalogReleaseEvidence,  } from '../../lib/catalogItem';
import type { CatalogItem,CatalogSection,SearchResult } from '../../types/music';
import { coverStyle } from '../../lib/cover';
import { sharedCapsuleFromHash, type TrackShareCapsuleV1 } from '../../lib/trackShare';
import { readSearchCache, writeSearchCache } from '../lib/searchCache';
import { bodySections, itemsForTypes, resolveSections, topResultItem, CATALOG_CACHE_NS, type CachedCatalog, type ResolvedSection,  } from '../lib/searchSections';

type SearchDomain = 'music' | 'youtube';
export type SearchTab = 'all' | 'track,library_track' | 'artist' | 'album';

export const tabs: Array<{ id: SearchTab; label: () => string }> = [
  { id: 'all', label: () => tr('search.tabAll') },
  { id: 'track,library_track', label: () => tr('search.tabSongs') },
  { id: 'artist', label: () => tr('search.tabArtists') },
  { id: 'album', label: () => tr('search.tabAlbums') },
];

export const TAB_SECTION_ID: Record<SearchTab, string> = {
  all: 'songs',
  'track,library_track': 'songs',
  artist: 'artists',
  album: 'albums',
};

/** Section headings, by the server's stable ids — never its English strings. */
const SECTION_TITLE: Record<string, () => string> = {
  top: () => tr('search.topResultSection'),
  songs: () => tr('search.tabSongs'),
  artists: () => tr('search.tabArtists'),
  albums: () => tr('search.tabAlbums'),
  playlists: () => tr('search.labelPlaylist'),
};

/**
 * How many songs the All tab shows before handing off to the Songs tab.
 *
 * It used to show every one of them, which is what buried the artist and album
 * rails under a wall of tracks.
 */
const SONGS_PREVIEW = 5;

// Power-user escape hatch: prefixing a query with `yt:` forces the plain-YouTube
// engine (e.g. `yt: some rare bootleg`). Invisible to everyone else.
const YT_PREFIX = /^yt:\s*/i;
function parseSearchInput(raw: string): { query: string; forceYt: boolean } {
  const forceYt = YT_PREFIX.test(raw);
  return { query: forceYt ? raw.replace(YT_PREFIX, '') : raw, forceYt };
}

function isAbort(e: unknown): boolean {
  return e instanceof Error && e.name === 'AbortError';
}

export function createSearchScreen() {
  onMount(() => void syncSavedEntities());
  const navigate = useNavigate();
  const [searchParams, setSearchParams] = useSearchParams();
  const initialDomain: SearchDomain = searchParams.domain === 'youtube' ? 'youtube' : 'music';
  const initialTab: SearchTab = tabs.some((candidate) => candidate.id === searchParams.tab)
    ? searchParams.tab as SearchTab
    : 'all';
  const initialQuery = typeof searchParams.q === 'string' ? searchParams.q : '';
  const [domain, setDomain] = createSignal<SearchDomain>(initialDomain);
  const [q, setQ] = createSignal(initialQuery);
  const [tab, setTab] = createSignal<SearchTab>(initialTab);
  const [items, setItems] = createSignal<CatalogItem[]>([]);
  const [sections, setSections] = createSignal<CatalogSection[]>([]);
  const [interpretedAs, setInterpretedAs] = createSignal('');
  const [loading, setLoading] = createSignal(false);
  const [searchError, setSearchError] = createSignal(false);
  const [youtubeResults, setYoutubeResults] = createSignal<SearchResult[]>([]);
  const [youtubeDirect, setYoutubeDirect] = createSignal<SearchResult | null>(null);
  const [youtubeLoading, setYoutubeLoading] = createSignal(false);
  const [youtubeError, setYoutubeError] = createSignal(false);
  const [suggestions, setSuggestions] = createSignal<string[]>([]);
  const [showSuggest, setShowSuggest] = createSignal(false);
  const [searchFocused, setSearchFocused] = createSignal(false);
  const [discoveryReady, setDiscoveryReady] = createSignal(false);
  const [lastRun, setLastRun] = createSignal('');
  const [recents, setRecents] = createSignal<string[]>(loadRecentSearches(initialDomain));
  const [discoverControl, setDiscoverControl] = createSignal<{ canRefresh: boolean; refreshing: boolean; refresh: () => void } | null>(null);
  const showDiscoverRefresh = () => !q().trim() && !sharedCapsule() && !sharedInvalid() && !searchParams.browse && Boolean(discoverControl()?.canRefresh);
  const [sharedCapsule, setSharedCapsule] = createSignal<TrackShareCapsuleV1 | null>(null);
  const [sharedItem, setSharedItem] = createSignal<CatalogItem | null>(null);
  const [sharedLoading, setSharedLoading] = createSignal(false);
  const [sharedError, setSharedError] = createSignal(false);
  const [sharedInvalid, setSharedInvalid] = createSignal(false);

  let aborter: AbortController | undefined;
  let suggestAborter: AbortController | undefined;
  let debounce: number | undefined;
  let suggestDebounce: number | undefined;
  let requestId = 0;
  let suggestionId = 0;
  // The domain the listener chose, as opposed to one a pasted link or the
  // `yt:` prefix implies for a single query. Only a chosen YouTube mode needs
  // a visible way back.
  const [explicitDomain, setExplicitDomain] = createSignal<SearchDomain>(initialDomain);
  const inputDomain = (value: string): SearchDomain => {
    const { query, forceYt } = parseSearchInput(value);
    return forceYt || parseYouTubeInput(query) ? 'youtube' : explicitDomain();
  };
  let searchInput: HTMLInputElement | undefined;

  // One response, laid out by the server. The tabs slice it rather than each
  // asking for their own — a `type=artist` request re-ran the whole provider
  // fan-out just to filter what `type=all` already had.
  const resolved = createMemo(() => resolveSections(items(), sections()));
  const topResult = createMemo(() => topResultItem(resolved()));
  const songs = createMemo(() => itemsForTypes(items(), ['track', 'library_track']));
  const songsSection = createMemo(() => resolved().find((section) => section.id === 'songs'));
  const songsPreview = createMemo(() => (songsSection()?.items ?? []).slice(0, SONGS_PREVIEW));
  const songsTotal = createMemo(() => songsSection()?.total ?? songs().length);

  /** The sections rendered below the hero + songs block, for the active tab. */
  const visibleSections = createMemo<ResolvedSection[]>(() => {
    const active = tab();
    if (active === 'all') {
      // Songs already appear in the pinned block above.
      return bodySections(resolved()).filter((section) => section.id !== 'songs');
    }
    const members = itemsForTypes(items(), active.split(','));
    if (!members.length) return [];
    const layout: ResolvedSection['layout'] =
      active === 'artist' ? 'grid_round' : active === 'album' ? 'grid' : 'rows';
    return [{ id: TAB_SECTION_ID[active], layout, items: members, total: members.length }];
  });

  /** Whether the active filter draws anything, judged on its own content. */
  const hasVisibleResults = createMemo(() => {
    if (tab() === 'all' && (topResult() || songsPreview().length > 0)) return true;
    return visibleSections().some((section) => section.items.length > 0);
  });
  // One character answers nothing; saying "no results" for it would be wrong.
  const queryTooShort = () => parseSearchInput(q()).query.trim().length < 2;

  const sectionTitle = (id: string) => SECTION_TITLE[id]?.() ?? id;
  const openSharedTrack = (capsule: TrackShareCapsuleV1) => {
    const current = ++requestId;
    aborter?.abort();
    aborter = new AbortController();
    setSharedCapsule(capsule);
    setQ(`${capsule.title} — ${capsule.artist}`);
    setDomain('music');
    setItems([]);
    setSections([]);
    setSharedItem(null);
    setSharedError(false);
    setSharedInvalid(false);
    setSharedLoading(true);
    setShowSuggest(false);
    const local = state.library.find((track) => track.youtube_id === capsule.yt);
    if (local) {
      setSharedItem({
        id: `library:${local.id}`,
        type: 'library_track',
        source: 'library',
        title: local.title || capsule.title,
        artist: local.artist || capsule.artist,
        subtitle: local.artist || capsule.artist,
        album: local.album || capsule.album,
        duration: local.duration ?? capsule.duration,
        cover: local.cover,
        track_id: local.id,
        external_ids: { youtube_id: capsule.yt },
        action_state: { in_library: true, playable: true },
      });
      setSharedLoading(false);
      return;
    }
    api
      .peekYouTube(`https://www.youtube.com/watch?v=${capsule.yt}`, aborter.signal)
      .then((result) => {
        if (current !== requestId) return;
        if (!result || result.id !== capsule.yt) throw new Error('shared-track-unavailable');
        const title = result.title || capsule.title;
        const credit = resultCredit(result);
        const artist = credit.artist || capsule.artist;
        setSharedItem({
          id: `youtube:${capsule.yt}`,
          type: 'track',
          source: 'youtube',
          title,
          artist,
          subtitle: artist,
          album: capsule.album,
          duration: result.duration ?? capsule.duration,
          cover: result.thumbnail,
          external_ids: { youtube_id: capsule.yt },
          raw: {
            id: capsule.yt,
            title,
            artist,
            artist_is_channel: credit.artist_is_channel,
            album: capsule.album,
            duration: result.duration ?? capsule.duration,
            youtube_id: capsule.yt,
            source: 'preview',
          },
          action_state: { playable: true, downloadable: true },
        });
      })
      .catch((error) => {
        if (current !== requestId || isAbort(error)) return;
        setSharedError(true);
      })
      .finally(() => {
        if (current === requestId) setSharedLoading(false);
      });
  };

  onMount(() => {
    const shared = sharedCapsuleFromHash(window.location.hash);
    if (shared) openSharedTrack(shared.capsule);
    else if (/[?&]shared=/.test(window.location.hash)) {
      setQ(tr('search.sharedLink'));
      setSharedInvalid(true);
    }
    else if (initialQuery.trim().length >= 2) {
      setDomain(inputDomain(initialQuery));
      runSearch(parseSearchInput(initialQuery).query, inputDomain(initialQuery), initialTab);
    }
    // Arriving on Discover shows the feed; only an explicit request to search
    // (`/`) brings the cursor with it. See lib/searchFocus.
    focusRequestedSearch(searchInput);
  });

  const runCatalog = (query: string) => {
    query = query.trim();
    const current = ++requestId;
    aborter?.abort();
    aborter = undefined;
    setSearchError(false);
    setInterpretedAs('');
    setYoutubeError(false);
    setYoutubeDirect(null);
    setYoutubeResults([]);
    setYoutubeLoading(false);
    if (query.length < 2) {
      setItems([]);
      setSections([]);
      setLoading(false);
      return;
    }
    // Catalog results had no cache at all, so returning to Search re-ran the
    // query the user had just made. One namespace, not one per tab, so the
    // Now Playing panel shares the entry too.
    const cachedCatalog = readSearchCache<CachedCatalog>(CATALOG_CACHE_NS, query);
    if (cachedCatalog) {
      setItems(cachedCatalog.items);
      setSections(cachedCatalog.sections);
      setInterpretedAs(cachedCatalog.interpretedAs);
      setLoading(false);
      return;
    }
    aborter = new AbortController();
    setLoading(true);
    searchPage(query, aborter.signal)
      .then((res) => {
        if (current !== requestId) return;
        const items = res.items ?? [];
        const sections = res.sections ?? [];
        const interpretedAs = res.interpreted_as ?? '';
        writeSearchCache(CATALOG_CACHE_NS, query, { items, sections, interpretedAs });
        setItems(items);
        setSections(sections);
        setInterpretedAs(interpretedAs);
      })
      .catch((e) => {
        if (current !== requestId || isAbort(e)) return;
        setItems([]);
        setSections([]);
        setInterpretedAs('');
        setSearchError(true);
      })
      .finally(() => {
        if (current === requestId) setLoading(false);
      });
  };

  const fallbackDirectResult = (videoId: string): SearchResult => ({
    id: videoId,
    title: tr('search.ytVideoTitle'),
    channel: tr('search.ytVideoChannel'),
    thumbnail: `https://img.youtube.com/vi/${videoId}/mqdefault.jpg`,
  });

  const runYouTube = (query: string) => {
    query = query.trim();
    const current = ++requestId;
    aborter?.abort();
    aborter = undefined;
    setYoutubeError(false);
    setInterpretedAs('');
    setLoading(false);
    setItems([]);
    setSections([]);
    const direct = parseYouTubeInput(query, { allowVideoId: true });
    setYoutubeDirect(null);
    if (direct) {
      aborter = new AbortController();
      setYoutubeLoading(true);
      setYoutubeResults([]);
      api
        .peekYouTube(direct.url, aborter.signal)
        .then((res) => {
          if (current !== requestId) return;
          setYoutubeDirect(res ?? fallbackDirectResult(direct.videoId));
        })
        .catch((e) => {
          if (current !== requestId || isAbort(e)) return;
          setYoutubeDirect(fallbackDirectResult(direct.videoId));
        })
        .finally(() => {
          if (current === requestId) setYoutubeLoading(false);
        });
      return;
    }

    setYoutubeDirect(null);
    if (query.length < 2) {
      setYoutubeResults([]);
      setYoutubeLoading(false);
      return;
    }
    const cached = readSearchCache<SearchResult[]>('youtube', query);
    if (cached) {
      setYoutubeResults(cached);
      setYoutubeLoading(false);
      return;
    }
    aborter = new AbortController();
    setYoutubeLoading(true);
    api
      .searchYouTube(query, aborter.signal)
      .then((res) => {
        if (current !== requestId) return;
        writeSearchCache('youtube', query, res);
        setYoutubeResults(res);
      })
      .catch((e) => {
        if (current !== requestId || isAbort(e)) return;
        setYoutubeResults([]);
        setYoutubeError(true);
      })
      .finally(() => {
        if (current === requestId) setYoutubeLoading(false);
      });
  };

  const runSearch = (query: string, nextDomain = domain(), nextTab = tab()) => {
    setLastRun(query.trim());
    setSearchParams(
      {
        q: q().trim() || query.trim() || undefined,
        browse: undefined,
        domain: explicitDomain() === 'youtube' ? 'youtube' : undefined,
        tab: nextDomain === 'music' && nextTab !== 'all' ? nextTab : undefined,
      },
      { replace: true },
    );
    if (nextDomain === 'youtube') runYouTube(query);
    else runCatalog(query);
  };

  // True while the YouTube box holds a query nobody has confirmed yet. The
  // results below are the previous search, so "no results" would be a lie.
  const ytPending = createMemo(() => {
    if (domain() !== 'youtube') return false;
    return parseSearchInput(q()).query.trim() !== lastRun();
  });

  // ── Speculative warm-up: resolve the top of the results in the background
  // while the user is still deciding, so the eventual play click starts
  // near-instantly. YouTube rows already carry playable ids; top catalog
  // (Deezer) songs are resolved to a video id first (server-cached forever).
  const prefetchedCatalog = new Set<string>();
  createEffect(() => {
    if (state.autoMode.active) return;
    const directResult = youtubeDirect();
    const playableIds = [
      ...(directResult ? [directResult.id] : []),
      ...youtubeResults().map((r) => r.id),
      ...songs().map(catalogPreviewId).filter((id): id is string => !!id),
    ].slice(0, 8);
    const unresolvedSongs = songs()
      .filter((item) => item.type === 'track' && !item.track_id && !catalogPreviewId(item))
      .slice(0, 2);
    untrack(() => {
      prefetchPreviews(playableIds);
      for (const item of unresolvedSongs) {
        const artist = itemArtist(item);
        if (!artist || !item.title || prefetchedCatalog.has(item.id)) continue;
        prefetchedCatalog.add(item.id);
        void api
          .resolveCatalogItem(catalogRecordingQuery(item, artist))
          .then((res) => {
            if (res.video_id) prefetchPreviews([res.video_id]);
          })
          .catch(() => {});
      }
    });
  });

  const runSuggest = (query: string) => {
    query = query.trim();
    const current = ++suggestionId;
    suggestAborter?.abort();
    if (query.length < 2 || parseYouTubeInput(query)) {
      setSuggestions([]);
      return;
    }
    suggestAborter = new AbortController();
    api.suggest(query, suggestAborter.signal).then((s) => {
      if (current === suggestionId) setSuggestions(s);
    }).catch(() => {});
  };

  const invalidatePending = () => {
    ++requestId;
    ++suggestionId;
    aborter?.abort();
    suggestAborter?.abort();
    clearTimeout(debounce);
    clearTimeout(suggestDebounce);
    setSuggestions([]);
    setLoading(false);
    setYoutubeLoading(false);
    setYoutubeDirect(null);
    setYoutubeResults([]);
  };

  const commit = (value: string) => {
    setSearchFocused(false);
    invalidatePending();
    const { query: parsed } = parseSearchInput(value.trim());
    const query = parsed.trim();
    const nextDomain = inputDomain(value);
    if (nextDomain !== domain()) setDomain(nextDomain);
    setQ(value.trim());
    setShowSuggest(false);
    setSuggestions([]);
    clearTimeout(debounce);
    clearTimeout(suggestDebounce);
    runSearch(query, nextDomain);
    if (query.length >= 2) {
      setRecents(rememberSearch(nextDomain, query));
    }
  };

  const forgetRecent = (value: string) => {
    setRecents(forgetSearch(domain(), value));
    // The button just pressed is gone; keep the field, and so the list, focused.
    searchInput?.focus();
  };

  const onInput = (value: string) => {
    invalidatePending();
    setItems([]);
    setSections([]);
    setSearchError(false);
    setInterpretedAs('');
    if (sharedCapsule() || sharedInvalid()) {
      setSharedCapsule(null);
      setSharedItem(null);
      setSharedError(false);
      setSharedInvalid(false);
      setSharedLoading(false);
      setSearchParams({ shared: undefined }, { replace: true });
    }
    const { query: parsed } = parseSearchInput(value);
    const nextDomain = inputDomain(value);
    if (nextDomain !== domain()) {
      setDomain(nextDomain);
      setRecents(loadRecentSearches(nextDomain));
    }
    setQ(value);
    clearTimeout(debounce);
    clearTimeout(suggestDebounce);
    // One model per domain, never both at once — a suggestion dropdown floating
    // over live results is offering to ask a question that is already answered.
    if (nextDomain === 'youtube' && !parseYouTubeInput(parsed)) {
      // Unbounded external corpus: guess the query, search only on commit.
      setShowSuggest(true);
      suggestDebounce = window.setTimeout(() => runSuggest(parsed), 120);
    } else {
      // Finite local catalog (and pasted URLs, which are unambiguous): the live
      // results are the prediction.
      setShowSuggest(false);
      setSuggestions([]);
      if (parsed.trim().length >= 2) {
        if (nextDomain === 'music') setLoading(true);
        else setYoutubeLoading(true);
      }
      debounce = window.setTimeout(() => runSearch(parsed, nextDomain), 220);
    }
  };

  // Filtering, not fetching. Every tab is a view of the one `type=all` response
  // the server already ranked, so switching is instant and the orders agree.
  const setActiveTab = (next: SearchTab) => {
    if (next === tab()) return;
    setTab(next);
    setSearchParams(
      { q: q().trim() || undefined, domain: undefined, tab: next === 'all' ? undefined : next },
      { replace: true },
    );
  };

  const setActiveDomain = (next: SearchDomain) => {
    invalidatePending();
    setExplicitDomain(next);
    setDomain(next);
    setRecents(loadRecentSearches(next));
    setShowSuggest(false);
    setSuggestions([]);
    runSearch(parseSearchInput(q()).query, next);
  };

  const itemCoverStyle = (item: CatalogItem, round = false): JSX.CSSProperties => ({
    ...coverStyle(item.id, item.cover || (item.track_id ? coverUrl(item.track_id, 'thumb') : null)),
    'border-radius': round ? 'var(--radius-full)' : undefined,
  });

  const playItem = (item: CatalogItem) => {
    if (item.type === 'track' || item.type === 'library_track') {
      if (q().trim().length >= 2) {
        const artist = itemArtist(item);
        if (artist && item.title) {
          const youtubeId = item.external_ids?.youtube_id
            ? String(item.external_ids.youtube_id)
            : catalogPreviewId(item) || undefined;
          void api.emitDiscoveryEvent('music_search_played', {
            media_type: 'music_track',
            track_id: item.track_id || undefined,
            title: item.title,
            artist,
            album: item.album,
            youtube_id: youtubeId,
            source: 'search',
          }).catch(() => {});
        }
      }
      void playCatalogItem(item);
    } else if (item.type === 'artist') {
      const artist = itemArtist(item) || item.title;
      const deezerId = item.external_ids?.deezer_artist_id
        ? String(item.external_ids.deezer_artist_id)
        : undefined;
      navigate(artistPath(artist, { view: 'discover', deezerId }));
    } else if (item.type === 'album') {
      const deezerId = item.external_ids?.deezer_album_id
        ? String(item.external_ids.deezer_album_id)
        : undefined;
      navigate(albumPath(item.title, itemArtist(item), { view: 'discover', deezerId }));
    }
  };

  const downloadCatalogItem = createCatalogDownload(catalogReleaseEvidence);
  const saveItem = (item: CatalogItem) => {
    const videoId = item.external_ids?.youtube_id;
    return downloadCatalogItem(item, videoId ? String(videoId) : undefined);
  };

  const previewYouTube = (result: SearchResult) => {
    const credit = resultCredit(result);
    if (q().trim().length >= 2 && credit.artist && result.title) {
      void api.emitDiscoveryEvent('music_search_played', {
        media_type: 'music_track',
        title: result.title,
        artist: credit.artist,
        youtube_id: result.id,
        source: 'search',
      }).catch(() => {});
    }
    player().actions.playTrack({
      id: result.id,
      title: result.title,
      ...credit,
      duration: result.duration,
      source: 'preview',
      cover: result.thumbnail,
    });
  };

  onCleanup(() => {
    requestId += 1;
    aborter?.abort();
    cancelCatalogResolve();
    suggestAborter?.abort();
    clearTimeout(debounce);
    clearTimeout(suggestDebounce);
  });

  const showFilters = () => !sharedCapsule() && !sharedInvalid() && domain() === 'music' && !queryTooShort();

  return {
    searchParams,
    domain,
    q,
    tab,
    items,
    interpretedAs,
    loading,
    searchError,
    youtubeResults,
    youtubeDirect,
    youtubeLoading,
    youtubeError,
    suggestions,
    showSuggest,
    setShowSuggest,
    searchFocused,
    setSearchFocused,
    discoveryReady,
    setDiscoveryReady,
    recents,
    discoverControl,
    setDiscoverControl,
    showDiscoverRefresh,
    sharedCapsule,
    sharedItem,
    sharedLoading,
    sharedError,
    sharedInvalid,
    explicitDomain,
    searchInput: () => searchInput,
    attachSearchInput: (element: HTMLInputElement) => { searchInput = element; },
    topResult,
    songsPreview,
    songsTotal,
    visibleSections,
    hasVisibleResults,
    queryTooShort,
    sectionTitle,
    openSharedTrack,
    runCatalog,
    runYouTube,
    ytPending,
    commit,
    forgetRecent,
    onInput,
    setActiveTab,
    setActiveDomain,
    itemCoverStyle,
    playItem,
    saveItem,
    previewYouTube,
    showFilters,
  };
}
