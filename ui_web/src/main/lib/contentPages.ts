import { api } from '../../lib/api';
import { contractHeaders, sendStationCommand, servesContract } from '../../lib/contract';
import { ApiError, request } from '../../lib/http';
import type { Card, Page } from '../../lib/generated/pagesContract';
import type {
  AlbumProfile, AlbumSummary, ArtistProfile, ArtistSummary, CatalogItem, CatalogSearchResponse, CatalogSection,
} from '../../types/music';
import type { PodcastEpisode, PodcastShowInfo, PodcastSubscription } from '../../types/podcast';

type NamedPage = 'search' | 'catalog_artist' | 'catalog_album' | 'show';

function readPage(kind: NamedPage, parameters: Record<string, string>, signal?: AbortSignal): Promise<Page> {
  return request<Page>(`/api/v1/pages/${kind}?${new URLSearchParams(parameters)}`, {
    headers: contractHeaders, timeoutMs: kind === 'show' ? 20000 : 15000, signal,
  });
}

function members(page: Page, section: string): Card[] {
  return page.sections.find(value => value.id === section)?.cards ?? [];
}

function catalogItem(card: Card): CatalogItem {
  const facts = card.catalog;
  const type = facts?.kind ?? (card.ref.startsWith('catalog_artist:') ? 'artist'
    : card.ref.startsWith('catalog_album:') ? 'album'
    : card.ref.startsWith('item:') ? 'library_track'
    : 'track');
  const ids: NonNullable<CatalogItem['external_ids']> = Object.fromEntries(
    Object.entries(facts?.external_ids ?? {}).flatMap(([key, value]) => (
      typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean' || value === null
        ? [[key, value] as const] : []
    )),
  );
  if (facts?.provider_id && type === 'artist') ids.deezer_artist_id = facts.provider_id;
  if (facts?.provider_id && type === 'album') ids.deezer_album_id = facts.provider_id;
  return {
    id: facts?.id || card.ref,
    type,
    source: facts?.source || (type === 'library_track' ? 'library' : 'deezer'),
    title: card.title,
    subtitle: card.subtitle ?? undefined,
    artist: facts?.artist ?? card.subtitle ?? undefined,
    album: facts?.album,
    track_id: facts?.track_id,
    item_id: facts?.item_id ?? card.playable?.item_id,
    duration: card.playable?.duration ?? undefined,
    cover: card.artwork ?? undefined,
    attribution_url: facts?.attribution_url,
    recording_ambiguous: facts?.recording_ambiguous,
    external_ids: ids,
    popularity: facts?.popularity,
    raw: facts?.recording as CatalogItem['raw'],
    action_state: {
      in_library: card.badges?.includes('in_library'),
      playable: !!card.playable,
      downloadable: card.actions.includes('download'),
      needs_resolution: type === 'track' && !facts?.external_ids?.youtube_id,
    },
  };
}

/** The complete answer, or with `quick` the part of it the engine can give
 * without the network: library hits and provider rows it already has. */
export async function searchPage(query: string, signal?: AbortSignal, stage?: 'quick'): Promise<CatalogSearchResponse> {
  const v1 = servesContract();
  const available = typeof v1 === 'boolean' ? v1 : await v1;
  signal?.throwIfAborted();
  if (!available) return stage ? api.searchCatalog(query, signal, stage) : api.searchCatalog(query, signal);
  const page = await readPage('search', stage ? { q: query, stage } : { q: query }, signal);
  const items = new Map<string, CatalogItem>();
  const sections: CatalogSection[] = page.sections.map(section => {
    const layout = section.layout === 'rail' ? 'rows' : section.layout;
    return {
      id: section.id,
      layout,
      total: section.total ?? undefined,
      item_ids: section.cards.map(card => {
        const item = catalogItem(card);
        items.set(item.id, item);
        return item.id;
      }),
    };
  });
  return {
    query: page.title ?? query, interpreted_as: page.catalog?.interpreted_as,
    items: [...items.values()], sections,
  };
}

function year(date: string | null | undefined): number | undefined {
  return date ? Number(date.slice(0, 4)) : undefined;
}

function release(card: Card): AlbumSummary {
  return {
    deezer_id: card.catalog?.provider_id ?? '', title: card.title, cover: card.artwork ?? '',
    year: year(card.date), release_date: card.date ?? undefined, record_type: card.catalog?.record_type,
  };
}

function artist(card: Card): ArtistSummary {
  return {
    deezer_id: card.catalog?.provider_id ?? '', name: card.title,
    picture: card.artwork ?? '', nb_fans: card.catalog?.fans ?? 0,
  };
}

export async function artistPage(name: string, id?: string, signal?: AbortSignal): Promise<ArtistProfile> {
  const v1 = servesContract();
  const available = typeof v1 === 'boolean' ? v1 : await v1;
  signal?.throwIfAborted();
  if (!available) return api.getArtistProfile(name, id, signal);
  const page = await readPage('catalog_artist', { name, provider_id: id ?? '' }, signal);
  const facts = page.catalog;
  const loadedName = page.header?.title || page.title || name;
  return {
    name: loadedName, deezer_id: facts?.provider_id, resolved: facts?.resolved ?? false,
    metadata: { name: loadedName, picture: page.header?.artwork ?? '', nb_fans: facts?.fans ?? 0 },
    candidates: (facts?.candidates ?? []).map(artist),
    top_tracks: members(page, 'top_tracks').map(catalogItem),
    albums: members(page, 'albums').map(release),
    singles_eps: members(page, 'singles_eps').map(release),
    latest_release: members(page, 'latest').map(release)[0],
    related_artists: members(page, 'related').map(artist),
    in_library: facts?.in_library ?? false, cached: facts?.cached ?? false,
  };
}

export async function albumPage(name: string, artist: string, id?: string, signal?: AbortSignal): Promise<AlbumProfile> {
  const v1 = servesContract();
  const available = typeof v1 === 'boolean' ? v1 : await v1;
  signal?.throwIfAborted();
  if (!available) return api.getAlbumProfile(name, artist, id, signal);
  const location = { name, artist, provider_id: id ?? '' };
  let page = await readPage('catalog_album', location, signal);
  if (page.catalog?.reconciliation_needed && page.catalog.provider_id) {
    try {
      await api.reconcileAlbum(page.catalog.provider_id, signal);
      page = await readPage('catalog_album', location, signal);
    } catch (error) {
      if (!(error instanceof ApiError && error.status === 403)) throw error;
    }
  }
  const facts = page.catalog;
  return {
    title: page.header?.title || page.title || name, artist: page.header?.subtitle || artist,
    artists: facts?.artists, cover: page.header?.artwork ?? '', label: page.header?.description ?? undefined,
    year: year(page.header?.date), release_date: page.header?.date ?? undefined,
    record_type: facts?.record_type, genre: facts?.genre, duration: facts?.duration,
    deezer_id: facts?.provider_id, artist_deezer_id: facts?.artist_provider_id,
    tracklist: members(page, 'tracks').map(catalogItem), more_by_artist: members(page, 'more_by_artist').map(release),
    resolved: facts?.resolved ?? false, in_library: facts?.in_library ?? false, cached: facts?.cached ?? false,
  };
}

export async function leavePodcast(id: string, page: ShowFeed | null | undefined): Promise<void> {
  if (page?.subscription?.id !== id || !page.showRef) {
    await api.unsubscribePodcast(id);
    return;
  }
  await sendStationCommand('unsubscribe', { ref: page.showRef });
}

export interface ShowFeed {
  showRef?: string;
  subscription?: PodcastSubscription;
  feed?: Partial<Pick<PodcastShowInfo, 'title' | 'author' | 'image_url'>>;
  episodes?: PodcastEpisode[];
  next?: number | null;
  changed?: boolean;
}

type ShowSource = { id: string } | { url: string };

export async function podcastPage(source: ShowSource, mode?: 'cached' | 'refresh', after?: number): Promise<ShowFeed> {
  if (!await servesContract()) {
    if ('id' in source) return api.getPodcastEpisodes(source.id, mode);
    const result = await api.browsePodcastFeed(source.url, after);
    return { episodes: result.episodes, feed: result.show, next: result.next };
  }
  const target: Record<string, string> = 'id' in source ? { subscription: source.id } : { feed: source.url };
  if (mode) target[mode] = '1';
  if (after != null) target.cursor = String(after);
  const page = await readPage('show', target);
  const feed = { title: page.header?.title || page.title || '', author: page.header?.subtitle ?? undefined,
    image_url: page.header?.artwork };
  const details = page.show;
  return {
    feed,
    showRef: page.ref ?? undefined,
    subscription: details?.subscription_id && details.feed ? {
      ...feed, id: details.subscription_id, rss_url: details.feed, itunes_collection_id: details.directory_id,
    } : undefined,
    episodes: members(page, 'episodes').flatMap(card => card.episode?.guid && card.episode.enclosure ? [{
      guid: card.episode.guid, title: card.title, enclosure_url: card.episode.enclosure,
      media_path: card.playable?.media,
      download_ref: card.actions?.includes('download') ? card.ref : undefined,
      duration_sec: card.playable?.duration ?? undefined, image: card.artwork ?? undefined,
      published: card.episode.published ?? undefined,
    }] : []),
    next: page.cursor ? Number(page.cursor) : null,
    changed: details?.changed,
  };
}
