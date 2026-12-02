import { createMemo, createRoot, createSignal } from 'solid-js';
import { api, type DiscoveryBrowseSection, type DiscoveryMusicFeed } from './api';
import { prioritizeDiscoveries } from './catalogCollection';
import { itemArtist } from './catalogItem';
import { onDiscoveryFeedReady } from './discoveryEvents';
import { resolveDiscoveryTrackShelves, type DiscoveryTrackShelf } from './searchDiscovery';
import { userKey } from './session';
import type { CatalogItem } from '../types/music';

/**
 * The Discover feed a listener is looking at never changes under them.
 *
 * The engine answers `/api/discovery/music/feed` from its cache at once and
 * rebuilds that feed in the background, announcing each finished build with a
 * `discovery_feed_ready` push. Every feed this store receives goes to one of
 * two places: the screen, or a buffer for the next visit. It reaches the
 * screen only when
 *   - nothing is shown yet,
 *   - the shown feed is the engine's quick first build (it answered
 *     `revalidating` without a cached feed) and this is its full build, or
 *   - the listener pressed Refresh.
 * Anything else waits in the buffer, and a new visit shows it: Discover opened
 * after `VISIT_GAP_MS` away from it, or after a cold or partly failed feed.
 * Coming back from an artist or an album sooner returns to the same feed.
 */
const VISIT_GAP_MS = 10 * 60_000;
/** A missed push must not leave a refresh spinning: poll a few times instead. */
const FALLBACK_POLL_MS = 15_000;
const MAX_FALLBACK_POLLS = 4;

const [feed, setFeed] = createSignal<DiscoveryMusicFeed>({});
const [loading, setLoading] = createSignal(true);
/** The next final feed replaces the shown one: a Refresh or a quick first build. */
const [awaiting, setAwaiting] = createSignal(false);
const [error, setError] = createSignal(false);
const [dismissed, setDismissed] = createSignal<Set<string>>(new Set());
const [dismissedArtists, setDismissedArtists] = createSignal<Set<string>>(new Set());

function foldDiscoveryArtistKey(artist: string | undefined): string {
  return (artist ?? '').trim().normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
}

let activeKey = '';
let buffered: DiscoveryMusicFeed | undefined;
let controller: AbortController | undefined;
let timer: ReturnType<typeof setTimeout> | undefined;
let polls = 0;
let epoch = 0;
let inflight: Promise<void> | undefined;
let inflightRefresh = false;
let listeningPush = false;
let consumers = new Set<symbol>();
let leftAt = 0;

function hasContent(value: DiscoveryMusicFeed): boolean {
  return !!value.items?.length || !!value.browse_sections?.some(section => section.items.length > 0);
}

function show(next: DiscoveryMusicFeed): void {
  buffered = undefined;
  setFeed(next);
  setError(!!next.browse_error || !!next.error);
}

/** Route a feed the engine sent to the screen or to the next visit. */
function receive(next: DiscoveryMusicFeed): void {
  if (!hasContent(feed()) || error()) {
    show(next);
    setAwaiting(!!next.revalidating && (!next.cached || !hasContent(next)));
  } else if (!awaiting()) {
    if (next.generated_at !== feed().generated_at) buffered = next;
  } else if (!next.revalidating) {
    // A rebuilt feed already leaves out what was dismissed before it.
    setDismissed(new Set<string>());
    setDismissedArtists(new Set<string>());
    show(next);
    setAwaiting(false);
  }
  // Still awaiting and still revalidating: the final build has not landed yet.
  clearTimeout(timer);
  timer = undefined;
  if (!awaiting()) {
    polls = 0;
  } else if (polls++ < MAX_FALLBACK_POLLS) {
    timer = setTimeout(() => void load(false, true), FALLBACK_POLL_MS);
  } else {
    // The engine is still rebuilding after every poll: show its newest feed.
    show(next);
    setAwaiting(false);
    if (!hasContent(next)) setError(true);
  }
}

function attachPushListener(): void {
  if (listeningPush) return;
  listeningPush = true;
  onDiscoveryFeedReady((data) => {
    if (data.reason === 'new_releases' || !activeKey) return;
    // A request already on its way may predate this build: ask again after it.
    void (inflight ?? Promise.resolve()).then(() => load(false, true));
  });
}

function clearState(): void {
  controller?.abort();
  controller = undefined;
  clearTimeout(timer);
  timer = undefined;
  inflight = undefined;
  inflightRefresh = false;
  buffered = undefined;
  polls = 0;
  epoch += 1;
  setDismissed(new Set<string>());
  setDismissedArtists(new Set<string>());
  setError(false);
  setAwaiting(false);
  setFeed({});
  setLoading(true);
}

/** A different account starts from nothing: its feed is fetched, not inherited. */
function adoptUser(): void {
  const key = userKey('home');
  if (key === activeKey) return;
  activeKey = key;
  clearState();
}

async function load(refresh = false, force = false): Promise<void> {
  attachPushListener();
  adoptUser();
  const key = activeKey;
  if (!force && inflight && (!refresh || inflightRefresh)) return inflight;

  controller?.abort();
  const request = new AbortController();
  controller = request;
  const requestEpoch = ++epoch;
  const current = () => !request.signal.aborted && requestEpoch === epoch && userKey('home') === key;

  let task!: Promise<void>;
  task = (async () => {
    try {
      const next = await api.getDiscoveryMusicFeed(request.signal, refresh);
      if (current()) receive(next);
    } catch {
      // A failed fetch for the next visit says nothing about the shown feed.
      if (current() && (awaiting() || !hasContent(feed()))) {
        setError(true);
        setAwaiting(false);
      }
    } finally {
      if (inflight === task) {
        inflight = undefined;
        inflightRefresh = false;
      }
      if (current()) setLoading(false);
    }
  })();

  inflight = task;
  inflightRefresh = refresh;
  return task;
}

function itemArtistNames(item: CatalogItem, fallback?: string): string[] {
  const structured = item.raw?.artists?.map((name) => name.trim()).filter(Boolean);
  if (structured?.length) return structured;
  const single = (fallback ?? itemArtist(item)).trim();
  return single ? [single] : [];
}

function filterDiscoveryTrackShelves(
  shelves: DiscoveryTrackShelf[],
  hidden: ReadonlySet<string>,
  hiddenArtists?: ReadonlySet<string>,
): DiscoveryTrackShelf[] {
  if (!hidden.size && !hiddenArtists?.size) return shelves;
  return shelves
    .map((shelf) => ({
      ...shelf,
      items: shelf.items.filter((item) => {
        if (hidden.has(item.id)) return false;
        if (hiddenArtists?.size) {
          for (const name of itemArtistNames(item)) {
            const artistKey = foldDiscoveryArtistKey(name);
            if (artistKey && hiddenArtists.has(artistKey)) return false;
          }
        }
        return true;
      }),
    }))
    .filter((shelf) => shelf.items.length > 0);
}

function filterDiscoveryBrowseSections(
  sections: DiscoveryBrowseSection[],
  hiddenArtists: ReadonlySet<string>,
): DiscoveryBrowseSection[] {
  if (!hiddenArtists.size) return sections;
  return sections
    .map((section) => ({
      ...section,
      items: section.items.filter((item) => {
        const fallback = item.type === 'artist' ? (item.artist || item.title) : (item.artist || item.subtitle);
        for (const name of itemArtistNames(item, fallback)) {
          const artistKey = foldDiscoveryArtistKey(name);
          if (artistKey && hiddenArtists.has(artistKey)) return false;
        }
        return true;
      }),
    }))
    .filter((section) => section.items.length > 0);
}

export const discoveryFeed = feed;
export const discoveryLoading = loading;
export const discoveryRefreshing = awaiting;
export const discoveryError = error;

const { browseSections, trackShelves } = createRoot(() => {
  const browseSections = createMemo<DiscoveryBrowseSection[]>(() =>
    filterDiscoveryBrowseSections(
      (feed().browse_sections ?? []).map((section) => ({
        ...section,
        items: prioritizeDiscoveries(section.items),
      })),
      dismissedArtists(),
    ),
  );

  const rawTrackShelves = createMemo<DiscoveryTrackShelf[]>(() =>
    resolveDiscoveryTrackShelves(feed(), prioritizeDiscoveries),
  );

  const trackShelves = createMemo<DiscoveryTrackShelf[]>(() =>
    filterDiscoveryTrackShelves(rawTrackShelves(), dismissed(), dismissedArtists()),
  );

  return { browseSections, trackShelves };
});

export const discoveryBrowseSections = browseSections;
export const discoveryTrackShelves = trackShelves;

/**
 * Hold the feed while a Discover screen is mounted. The first holder after
 * every screen let go starts a visit: it shows the buffered feed when the
 * previous visit is over, and asks the engine for its current one, which the
 * engine also takes as the cue to rebuild a stale feed for the visit after.
 */
export function retainDiscoveryFeed(): () => void {
  attachPushListener();
  adoptUser();
  const token = Symbol('discovery-feed-consumer');
  if (!consumers.size) {
    if (buffered && (feed().needs_seed || Date.now() - leftAt >= VISIT_GAP_MS)) show(buffered);
    void load(false);
  }
  consumers.add(token);
  return () => {
    if (!consumers.delete(token) || consumers.size) return;
    // The next mount asks the engine again, so nothing has to run meanwhile.
    leftAt = Date.now();
    controller?.abort();
    controller = undefined;
    clearTimeout(timer);
    timer = undefined;
    inflight = undefined;
    inflightRefresh = false;
  };
}

/** Refresh: the listener asked, so the engine's next final build replaces the shown feed. */
export function refreshDiscoveryFeed(options?: { resetLoading?: boolean }): void {
  attachPushListener();
  adoptUser();
  polls = 0;
  buffered = undefined;
  setError(false);
  if (options?.resetLoading) setLoading(true);
  setAwaiting(true);
  void load(true, true);
}

export function dismissDiscoveryItem(id: string): void {
  setDismissed((prev) => {
    const next = new Set(prev);
    next.add(id);
    return next;
  });
}

export function restoreDiscoveryItem(id: string): void {
  setDismissed((prev) => {
    if (!prev.has(id)) return prev;
    const next = new Set(prev);
    next.delete(id);
    return next;
  });
}

export function dismissDiscoveryArtist(artist: string): void {
  const key = foldDiscoveryArtistKey(artist);
  if (!key) return;
  setDismissedArtists((prev) => {
    const next = new Set(prev);
    next.add(key);
    return next;
  });
}

export function restoreDiscoveryArtist(artist: string): void {
  const key = foldDiscoveryArtistKey(artist);
  if (!key) return;
  setDismissedArtists((prev) => {
    if (!prev.has(key)) return prev;
    const next = new Set(prev);
    next.delete(key);
    return next;
  });
}

export function resetDiscoveryFeed(): void {
  activeKey = '';
  clearState();
  consumers = new Set<symbol>();
  leftAt = 0;
}
