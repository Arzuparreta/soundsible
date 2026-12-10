import { createCollectionSearch } from '../components/CollectionSearch';
import { openContextMenu } from '../../lib/contextMenu';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import { podcastEpisodeToTrack, withPodcastEnclosure } from '../../lib/track';
import { menuIcons } from '../../design/icons';
import { createEffect, createMemo, createResource, createSignal, on, onCleanup } from 'solid-js';
import { useParams, useNavigate, useSearchParams } from '@solidjs/router';
import { api } from '../../lib/api';
import { state, actions } from '../../stores';
import { episodeStatus } from '../lib/songStatus';
import { player } from '../../stores/player';
import { t } from '../../lib/i18n';
import type { PodcastEpisode,PodcastShowInfo,PodcastSubscription } from '../../types/podcast';
import type { MenuEvent } from '../../lib/menuEvent';
import { navigateBackOr } from '../../lib/scrollHistory';
import { followPodcast, shownPodcast } from '../lib/podcasts';
import { toast } from '../../lib/toast';
import { type PullFrame } from '../lib/pullToRefresh';

interface ShowFeed {
  subscription?: PodcastSubscription;
  /** What the feed says about a show that is not followed yet. */
  feed?: { title?: string; author?: string; image_url?: string };
  episodes?: PodcastEpisode[];
  /** Where the rest of a feed too long to read at once picks up. */
  next?: number | null;
}

export function createPodcastShowScreen() {
  const params = useParams();
  const [searchParams] = useSearchParams();
  const navigate = useNavigate();
  const feedUrl = () => (!params.id && typeof searchParams.url === 'string' ? searchParams.url : '');
  const sub = createMemo(() => state.podcastSubscriptions.find((s) =>
    params.id ? s.id === params.id : !!feedUrl() && s.rss_url === feedUrl()) ?? null);
  createEffect(() => {
    const followed = sub();
    if (followed && !params.id) navigate(`/podcasts/${encodeURIComponent(followed.id)}`, { replace: true });
  });
  const [failed, setFailed] = createSignal(false);
  type Source = { id: string } | { url: string };
  const source = (): Source | false => {
    const id = params.id;
    return id ? { id } : feedUrl() ? { url: feedUrl() } : false;
  };
  const sameSource = (a: Source) => {
    const b = source();
    return !!b && ('id' in a ? 'id' in b && b.id === a.id : 'url' in b && b.url === a.url);
  };
  /** A show nobody follows is read from its feed every time it is opened. */
  const readFeed = async (url: string): Promise<ShowFeed> => {
    const feed = await api.browsePodcastFeed(url);
    return { episodes: feed.episodes, feed: feed.show, next: feed.next };
  };
  const [data, { refetch, mutate }] = createResource(source, async (from): Promise<ShowFeed | null> => {
    setFailed(false);
    try {
      if (!('id' in from)) return await readFeed(from.url);
      // A followed show opens on what the engine kept of it, and then asks
      // the feed for anything published since: a new episode joins the list a
      // moment later instead of the whole page waiting on the feed.
      const kept = await api.getPodcastEpisodes(from.id, 'cached');
      void lookForNew(from.id);
      return kept;
    } catch { setFailed(true); return null; }
  });
  const lookForNew = async (id: string) => {
    try {
      const fresh = await api.getPodcastEpisodes(id);
      if (fresh.changed && sameSource({ id }) && !refreshing()) mutate(fresh);
    } catch { /* What was kept is already on screen. */ }
  };

  /** Read the feed again by hand, from the button or by pulling the list
   * down: whatever the feed's host serves now, however recently it was read. */
  const [refreshing, setRefreshing] = createSignal(false);
  const refresh = async () => {
    const from = source();
    if (!from || refreshing()) return;
    setRefreshing(true);
    try {
      const fresh = 'id' in from ? await api.getPodcastEpisodes(from.id, 'refresh') : await readFeed(from.url);
      if (!sameSource(from)) return;
      setFailed(false);
      mutate(fresh);
    } catch {
      if (sameSource(from)) toast.error(t('podcastShow.refreshFailed'));
    } finally {
      setRefreshing(false);
    }
  };
  const [pull, setPull] = createSignal<PullFrame>({ captured: false, distance: 0, armed: false });

  /** A show nobody follows yet, as the directory row that opened it described
   * it until the feed itself answers. */
  const preview = createMemo<PodcastShowInfo | null>(() => {
    const url = feedUrl();
    if (!url) return null;
    const row = shownPodcast(url);
    const feed = data()?.feed;
    return {
      rss_url: url,
      title: row?.title || feed?.title || '',
      author: row?.author || feed?.author,
      // The feed's own artwork once it answers: it is what the episodes inherit
      // and what following the show keeps; a chart row may only have a thumbnail.
      image_url: feed?.image_url || row?.image_url || null,
      itunes_collection_id: row?.itunes_collection_id,
    };
  });

  /** The subscription as the library knows it, or as the feed response reports
   * it while the library list is still syncing. */
  const show = (): PodcastShowInfo | null =>
    sub() ?? data()?.subscription ?? preview();
  const title = () => show()?.title || t('podcastShow.fallbackTitle');
  const image = () => show()?.image_url ?? null;

  const [onlyDownloaded, setOnlyDownloaded] = createSignal(false);
  const [scroller, setScroller] = createSignal<HTMLDivElement | null>(null);
  const localByGuid = createMemo(
    () =>
      new Map(
        state.library
          .filter((t) => t.media_kind === 'podcast_episode' && t.podcast_episode_guid)
          .map((t) => [t.podcast_episode_guid as string, t] as const),
      ),
  );
  const isDownloaded = (ep: PodcastEpisode) => localByGuid().has(ep.guid);

  /** The rest of a feed too long to read at once, a page per request, only
   * when asked for (#250). Starts over with every answer the page loads. */
  const [more, setMore] = createSignal<PodcastEpisode[]>([]);
  const [next, setNext] = createSignal<number | null>(null);
  const [loadingMore, setLoadingMore] = createSignal(false);
  createEffect(() => {
    const feed = data();
    setMore([]);
    setNext(feed?.next ?? null);
  });
  const loadMore = async () => {
    const after = next();
    const url = show()?.rss_url;
    if (after == null || !url || loadingMore()) return;
    const base = data();
    setLoadingMore(true);
    try {
      const page = await api.browsePodcastFeed(url, after);
      if (data() !== base) return;
      // A followed show's cached list can end before the entry the next page
      // starts from, so the two may overlap.
      const seen = new Set([...(base?.episodes ?? []), ...more()].map((e) => e.guid));
      setMore((eps) => [...eps, ...(page.episodes ?? []).filter((e) => !seen.has(e.guid))]);
      setNext(page.next ?? null);
    } catch {
      if (data() === base) toast.error(t('common.loadFailed'));
    } finally {
      setLoadingMore(false);
    }
  };

  const episodes = createMemo<PodcastEpisode[]>(() => {
    const eps = [...(data()?.episodes ?? []), ...more()];
    return onlyDownloaded() ? eps.filter((e) => localByGuid().has(e.guid)) : eps;
  });

  const localTrackFor = (ep: PodcastEpisode) => {
    const local = localByGuid().get(ep.guid);
    return local ? withPodcastEnclosure(local, ep.enclosure_url) : undefined;
  };

  /** Play the downloaded local copy when present, else stream via token. */
  const playEp = (ep: PodcastEpisode) => {
    const local = localTrackFor(ep);
    if (local) player().actions.playTrack(local);
    else void player().actions.playEpisode(ep, show()?.title, show()?.id, image());
  };
  const openEpisodeMenu = (ep: PodcastEpisode, event?: MenuEvent) => {
    const { holding } = episodeStatus(() => ({ enclosureUrl: ep.enclosure_url, downloaded: isDownloaded(ep) }));
    const downloaded = holding === 'owned';
    const downloading = holding === 'downloading';
    openContextMenu({ title: ep.title, subtitle: title(), actions: [
      { icon: menuIcons.play(), label: t('podcastShow.ariaPlay'), onSelect: () => playEp(ep) },
      { icon: menuIcons.device(), label: t('trackActions.playOnDevice'), onSelect: () => openPlayOnDevice(localTrackFor(ep) ?? podcastEpisodeToTrack(ep, show()?.title, show()?.id, image())) },
      { icon: downloaded ? menuIcons.check() : menuIcons.download(), label: t(downloaded ? 'podcastShow.ariaDownloaded' : downloading ? 'collection.downloading' : 'podcastShow.ariaDownload'), disabled: downloaded || downloading,
        onSelect: () => void actions.downloadEpisode(ep, show()) },
    ] }, event);
  };

  const [following, setFollowing] = createSignal(false);
  const follow = async () => {
    const info = preview();
    if (!info || following()) return;
    setFollowing(true);
    try {
      const followed = await followPodcast({
        title: info.title, author: info.author, feed_url: info.rss_url,
        image_url: info.image_url ?? undefined, itunes_collection_id: info.itunes_collection_id ?? undefined,
      });
      // Normally the library sync has already moved the page; this covers a
      // sync that has not caught up with the new show yet.
      if (followed?.id && !sub()) navigate(`/podcasts/${encodeURIComponent(followed.id)}`, { replace: true });
    } catch {
      toast.error(t('podcasts.subscribeFailed'));
    } finally {
      setFollowing(false);
    }
  };

  /** Leaving a show is the one irreversible thing on this page: the page only
   * goes away once the engine has confirmed it, and stays — still followed —
   * when it could not. */
  let disposed = false;
  onCleanup(() => { disposed = true; });
  const [leaving, setLeaving] = createSignal(false);
  const unsubscribe = async () => {
    const id = sub()?.id ?? params.id;
    if (!id || leaving()) return;
    setLeaving(true);
    try {
      await api.unsubscribePodcast(id);
    } catch {
      toast.error(t('podcastShow.unsubscribeFailed'));
      setLeaving(false);
      return;
    }
    try { await actions.syncLibrary(); } catch { /* The next sync drops it. */ }
    if (!disposed) navigateBackOr(navigate, '/podcasts');
  };

  const back = () => navigateBackOr(navigate, '/podcasts');
  const search = createCollectionSearch(() => t('library.filterLoadedEpisodes'));
  const matchingEpisodes = search.filter(episodes, episode => [episode.title]);
  createEffect(on(() => params.id, search.reset, { defer: true }));

  return {
    params,
    feedUrl,
    sub,
    failed,
    source,
    data,
    refetch,
    refreshing,
    refresh,
    pull,
    setPull,
    show,
    title,
    image,
    onlyDownloaded,
    setOnlyDownloaded,
    scroller,
    setScroller,
    isDownloaded,
    next,
    loadingMore,
    loadMore,
    episodes,
    playEp,
    openEpisodeMenu,
    following,
    follow,
    leaving,
    unsubscribe,
    back,
    search,
    matchingEpisodes,
  };
}
