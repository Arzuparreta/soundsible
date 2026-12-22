import { searchPage } from '../lib/contentPages';
import { syncSavedEntities } from '../../lib/savedEntities';
import { focusRequestedSearch } from '../../lib/searchFocus';
import { batch, createEffect, createMemo, createSignal, onCleanup, onMount, untrack, type JSX } from 'solid-js';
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
import type { CatalogItem, CatalogSearchResponse, SearchResult } from '../../types/music';
import { coverStyle } from '../../lib/cover';
import { sharedCapsuleFromHash, type TrackShareCapsuleV1 } from '../../lib/trackShare';
import { readSearchCache, readSearchEntry, searchKey, writeSearchCache } from '../lib/searchCache';
import { completeDelay, noteSearchRequest, QUICK_DELAY_MS, quickStageAllowed } from '../lib/searchPace';
import { createPressHold } from '../lib/searchPress';
import {
  bodySections, resolveSections, topResultItem, withRowsOnScreen, CATALOG_CACHE_NS, NO_ANSWER,
  type CachedCatalog, type CatalogAnswer, type ResolvedSection,
} from '../lib/searchSections';
import { closestPrimaryScroll } from '../../shell/Page';

import {
  matchesMusicSearchCategory, musicSearchCategories, musicSearchCategory,
  musicSearchSongsPreview, type SearchTab,
} from '../lib/musicSearchPolicy.generated';

type SearchDomain = 'music' | 'youtube';
export type { SearchTab };

export const tabs = musicSearchCategories.map(({ id, label }) => ({ id, label: () => tr(label) }));
export const TAB_SECTION_ID = Object.fromEntries(
  musicSearchCategories.map(({ id, section }) => [id, section]),
) as Record<SearchTab, string>;

/** Section headings, by the server's stable ids — never its English strings. */
const SECTION_TITLE: Record<string, () => string> = {
  top: () => tr('search.topResultSection'),
  songs: () => tr('search.tabSongs'),
  artists: () => tr('search.tabArtists'),
  albums: () => tr('search.tabAlbums'),
  playlists: () => tr('search.labelPlaylist'),
};

// Power-user escape hatch: prefixing a query with `yt:` forces the plain-YouTube
// engine (e.g. `yt: some rare bootleg`). Invisible to everyone else.
const YT_PREFIX = /^yt:\s*/i;
function parseSearchInput(raw: string): { query: string; forceYt: boolean } {
  const forceYt = YT_PREFIX.test(raw);
  return { query: forceYt ? raw.replace(YT_PREFIX, '') : raw, forceYt };
}

/** A pasted link is a whole query already; the wait only skips half-typed ones. */
const LINK_DELAY_MS = 220;

function isAbort(e: unknown): boolean {
  return e instanceof Error && e.name === 'AbortError';
}

function catalogAnswer(query: string, res: CatalogSearchResponse, complete: boolean): CatalogAnswer {
  return { query, complete, items: res.items ?? [], sections: res.sections ?? [], interpretedAs: res.interpreted_as ?? '' };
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
  // What the results region draws. It outlives its query: while the next one is
  // being typed and asked for, this is still the last thing worth looking at.
  const [answer, setAnswer] = createSignal<CatalogAnswer>(NO_ANSWER);
  const items = () => answer().items;
  const interpretedAs = () => answer().interpretedAs;
  // True from the keystroke until the complete answer for that query, or its
  // failure, is on screen.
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
  let quickTimer: number | undefined;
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
  let resultsElement: HTMLElement | undefined;
  /** The catalog query being asked or answered, and the one whose complete
   * request is on its way: neither is asked again by a space or by Enter. */
  let catalogQuery = '';
  let completing = '';
  const pressHold = createPressHold();

  // One response, laid out by the server. The tabs slice it rather than each
  // asking for their own — a `type=artist` request re-ran the whole provider
  // fan-out just to filter what `type=all` already had.
  const resolved = createMemo(() => resolveSections(items(), answer().sections));
  const topResult = createMemo(() => topResultItem(resolved()));
  const songs = createMemo(() => items().filter(item => matchesMusicSearchCategory('track,library_track', item.type)));
  const songsSection = createMemo(() => resolved().find((section) => section.id === 'songs'));
  const songsPreview = createMemo(() => (songsSection()?.items ?? []).slice(0, musicSearchSongsPreview));
  const songsTotal = createMemo(() => songsSection()?.total ?? songs().length);

  /** The sections rendered below the hero + songs block, for the active tab. */
  const visibleSections = createMemo<ResolvedSection[]>(() => {
    const active = tab();
    if (active === 'all') {
      // Songs already appear in the pinned block above.
      return bodySections(resolved()).filter((section) => section.id !== 'songs');
    }
    const members = items().filter(item => matchesMusicSearchCategory(active, item.type));
    if (!members.length) return [];
    const { section: id, layout } = musicSearchCategory(active);
    return [{ id, layout, items: members, total: members.length }];
  });

  /** Whether the active filter draws anything of an answer. */
  const draws = (candidate: CatalogAnswer) => {
    const active = tab();
    return active === 'all'
      ? resolveSections(candidate.items, candidate.sections).length > 0
      : candidate.items.some(item => matchesMusicSearchCategory(active, item.type));
  };
  const hasVisibleResults = createMemo(() => draws(answer()));
  // One character answers nothing; saying "no results" for it would be wrong.
  const queryTooShort = () => parseSearchInput(q()).query.trim().length < 2;
  /** The results on screen answer an earlier query than the one in the field. */
  const stale = createMemo(() =>
    answer().query !== '' && answer().query !== searchKey(parseSearchInput(q()).query));

  /** Put an answer on screen without taking the listener's place in it. */
  const showAnswer = (next: CatalogAnswer) => {
    const previous = answer().query;
    const scroller = closestPrimaryScroll(resultsElement);
    const focused = resultsElement?.contains(document.activeElement)
      ? document.activeElement as HTMLElement : null;
    setAnswer(next);
    // Another query's results start at their top. The same query's, more
    // complete, stay where the listener scrolled them.
    if (scroller && previous && previous !== next.query) scroller.scrollTop = 0;
    // A row that moves in the list keeps its elements, but the browser drops
    // the focus of an element while it moves.
    if (focused?.isConnected && document.activeElement !== focused) focused.focus({ preventScroll: true });
  };
  const clearAnswer = () => {
    catalogQuery = '';
    setAnswer(NO_ANSWER);
  };

  const sectionTitle = (id: string) => SECTION_TITLE[id]?.() ?? id;
  const openSharedTrack = (capsule: TrackShareCapsuleV1) => {
    const current = ++requestId;
    aborter?.abort();
    aborter = new AbortController();
    setSharedCapsule(capsule);
    setQ(`${capsule.title} — ${capsule.artist}`);
    setDomain('music');
    clearAnswer();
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

  /** What to do once the query stops changing: put it in the address, and ask
   * for its complete answer. */
  const settleQuery = (query: string, nextDomain: SearchDomain, nextTab: SearchTab) => {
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
  };

  /**
   * Answer a catalog query in up to three steps, each replacing the one before:
   * the answer kept from last time, the engine's quick answer, the complete one.
   * Until the first of them has something to draw, the previous query's results
   * stay; the quick one keeps those that answer the new query as well. `onSettled` runs with the complete request: now, or when a query that
   * is being typed has stopped changing.
   */
  const startCatalog = (rawQuery: string, onSettled?: () => void, typed = false) => {
    const query = rawQuery.trim();
    const key = searchKey(query);
    const current = ++requestId;
    aborter?.abort();
    aborter = undefined;
    completing = '';
    setSearchError(false);
    setYoutubeError(false);
    setYoutubeDirect(null);
    setYoutubeResults([]);
    setYoutubeLoading(false);
    const settleNow = (ask?: () => void) => {
      const settle = () => { onSettled?.(); ask?.(); };
      if (typed) debounce = window.setTimeout(settle, completeDelay());
      else settle();
    };
    if (query.length < 2) {
      clearAnswer();
      setLoading(false);
      settleNow();
      return;
    }
    catalogQuery = key;
    const kept = readSearchEntry<CachedCatalog>(CATALOG_CACHE_NS, query);
    // "No results" is not worth repeating from memory once it is a minute old.
    const reuse = kept && (kept.fresh || kept.value.items.length > 0) ? kept : null;
    setLoading(!reuse);
    if (reuse) showAnswer({ ...reuse.value, query: key, complete: true });
    if (reuse?.fresh) {
      settleNow();
      return;
    }

    const { signal } = aborter = new AbortController();
    let completed = false;
    const askQuick = () => {
      noteSearchRequest();
      searchPage(query, signal, 'quick').then((res) => pressHold.whenReleased(() => {
        if (current !== requestId || completed) return;
        const next = catalogAnswer(key, res, false);
        // An answer the active filter draws nothing of never takes the place of
        // one it does, and never says "no results": the providers may have some.
        if (draws(next)) showAnswer(withRowsOnScreen(next, answer()));
        else if (!hasVisibleResults()) showAnswer(next);
      }), () => { /* The complete request reports the failure. */ });
    };
    const askComplete = () => {
      noteSearchRequest();
      completing = key;
      searchPage(query, signal).then((res) => {
        const next = catalogAnswer(key, res, true);
        const { items, sections, interpretedAs } = next;
        writeSearchCache<CachedCatalog>(CATALOG_CACHE_NS, query, { items, sections, interpretedAs });
        pressHold.whenReleased(() => {
          if (current !== requestId) return;
          completed = true;
          completing = '';
          showAnswer(next);
          setLoading(false);
        });
      }, () => pressHold.whenReleased(() => {
        // Moving on is the only thing that aborts, and it changes `requestId`;
        // an AbortError that gets past this is the request's own timeout.
        if (current !== requestId) return;
        completing = '';
        // What is on screen is a whole answer that could not be renewed.
        if (reuse) return;
        if (stale()) setAnswer(NO_ANSWER);
        setSearchError(true);
        setLoading(false);
      }));
    };

    if (!reuse && quickStageAllowed()) {
      if (typed) quickTimer = window.setTimeout(askQuick, QUICK_DELAY_MS);
      else askQuick();
    }
    settleNow(askComplete);
  };

  const retryCatalog = () => startCatalog(parseSearchInput(q()).query);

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
    setLoading(false);
    clearAnswer();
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
    const settle = () => settleQuery(query, nextDomain, nextTab);
    if (nextDomain === 'music') {
      startCatalog(query, settle);
      return;
    }
    settle();
    runYouTube(query);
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
  // Only the complete answer of a query that stopped changing is worth it: the
  // words passed through on the way there are nobody's choice.
  const settledSongs = createMemo(() => {
    const { query, complete } = answer();
    return complete && !stale() && query === searchKey(lastRun()) ? songs() : [];
  });
  const prefetchedCatalog = new Set<string>();
  createEffect(() => {
    if (state.autoMode.active) return;
    const directResult = youtubeDirect();
    const playableIds = [
      ...(directResult ? [directResult.id] : []),
      ...youtubeResults().map((r) => r.id),
      ...settledSongs().map(catalogPreviewId).filter((id): id is string => !!id),
    ].slice(0, 8);
    const unresolvedSongs = settledSongs()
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
    completing = '';
    clearTimeout(debounce);
    clearTimeout(quickTimer);
    clearTimeout(suggestDebounce);
    // A list nobody can still be pressing, if its release was never reported.
    pressHold.release();
    setSuggestions([]);
    setYoutubeLoading(false);
    setYoutubeDirect(null);
    setYoutubeResults([]);
  };

  const commit = (value: string) => {
    setSearchFocused(false);
    const { query: parsed } = parseSearchInput(value.trim());
    const query = parsed.trim();
    const nextDomain = inputDomain(value);
    // Enter on a query whose complete answer is on its way only confirms it.
    const underWay = nextDomain === 'music' && completing !== '' && completing === searchKey(query);
    if (!underWay) invalidatePending();
    if (nextDomain !== domain()) setDomain(nextDomain);
    setQ(value.trim());
    setShowSuggest(false);
    setSuggestions([]);
    if (!underWay) runSearch(query, nextDomain);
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
    const { query: parsed } = parseSearchInput(value);
    const nextDomain = inputDomain(value);
    // A space or a capital, often the keyboard's own, asks nothing new.
    if (catalogQuery && nextDomain === 'music' && searchKey(parsed) === catalogQuery) {
      setQ(value);
      return;
    }
    invalidatePending();
    if (sharedCapsule() || sharedInvalid()) {
      setSharedCapsule(null);
      setSharedItem(null);
      setSharedError(false);
      setSharedInvalid(false);
      setSharedLoading(false);
      setSearchParams({ shared: undefined }, { replace: true });
    }
    if (nextDomain !== domain()) {
      clearAnswer();
      setDomain(nextDomain);
      setRecents(loadRecentSearches(nextDomain));
    }
    if (nextDomain === 'music') {
      // Finite local catalog: the live results are the prediction. One change
      // for the view, so the old answer never reads as the new query's.
      batch(() => {
        setQ(value);
        setShowSuggest(false);
        startCatalog(parsed, () => settleQuery(parsed, 'music', tab()), true);
      });
      return;
    }
    setQ(value);
    setLoading(false);
    // One model per domain, never both at once — a suggestion dropdown floating
    // over live results is offering to ask a question that is already answered.
    if (!parseYouTubeInput(parsed)) {
      // Unbounded external corpus: guess the query, search only on commit.
      setShowSuggest(true);
      suggestDebounce = window.setTimeout(() => runSuggest(parsed), 120);
    } else {
      // A pasted URL is unambiguous.
      setShowSuggest(false);
      setYoutubeLoading(true);
      debounce = window.setTimeout(() => runSearch(parsed, nextDomain), LINK_DELAY_MS);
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
    clearTimeout(quickTimer);
    clearTimeout(suggestDebounce);
    pressHold.dispose();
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
    retryCatalog,
    stale,
    attachResults: (element: HTMLElement) => {
      resultsElement = element;
      element.addEventListener('pointerdown', pressHold.press, true);
    },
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
