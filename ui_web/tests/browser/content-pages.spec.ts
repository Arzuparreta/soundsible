import { expect, test } from '@playwright/test';
import { mockMusicEngine } from './music-browser-fixture';

test('a v1 station supplies the four content screens through Pages', async ({ page }) => {
  await mockMusicEngine(page);
  const reads: string[] = [];
  const legacy: string[] = [];
  const card = (title: string, id: string) => ({
    ref: `item:${id}`, title, subtitle: 'Station Artist', actions: ['play'],
    playable: { ref: `item:${id}`, duration: 180, media: `/api/v1/media/item:${id}` },
  });
  const section = (id: string, cards: unknown[]) => ({ id, layout: 'rows', cards });
  const documents: Record<string, object> = {
    search: { kind: 'search', title: 'station', sections: [section('songs', [card('Station Search Track', 'search')])] },
    catalog_artist: {
      kind: 'catalog_artist', title: 'Station Artist', header: { title: 'Station Artist', actions: [] },
      sections: [section('top_tracks', [card('Station Top Track', 'artist')])],
      catalog: { provider_id: '13', resolved: true },
    },
    catalog_album: {
      kind: 'catalog_album', title: 'Station Album', header: { title: 'Station Album', actions: [] },
      sections: [section('tracks', [card('Station Album Track', 'album')])], catalog: { resolved: true },
    },
    show: {
      kind: 'show', title: 'Station Show', header: { title: 'Station Show', actions: [] },
      sections: [section('episodes', [{
        ...card('Station Episode', 'episode'),
        episode: { guid: 'station:episode', enclosure: 'https://example.test/episode.mp3' },
      }])],
      show: { feed: 'https://example.test/station.xml' },
    },
  };
  await page.route(url => /^\/api\/(catalog\/(search|artist|album)|podcasts\/episodes-by-url)$/.test(url.pathname), route => {
    legacy.push(new URL(route.request().url()).pathname);
    return route.fallback();
  });
  await page.route(url => url.pathname === '/api/session', route => route.fulfill({ json: {
    engine_version: 'test', contract: { current: 1, served: [0, 1], client: 1, verdict: 'ok' },
    requires_login: false, account: null, products: [], capabilities: ['search', 'podcasts'],
  } }));
  await page.route(url => url.pathname === '/api/v1/sync', route => route.fulfill({ json: {
    v: 1, cursor: 'sample', revision: 1, library_revision: 1, files: [], items: [], saved: [],
    playlists: [], shows: [], saved_entities: [], settings: {},
  } }));
  await page.route(url => url.pathname.startsWith('/api/v1/pages/'), route => {
    const kind = new URL(route.request().url()).pathname.split('/').at(-1)!;
    reads.push(kind);
    return route.fulfill({ json: { ...documents[kind], generated_at: 1, partial: false } });
  });
  for (const [location, title] of [
    ['/search?q=station', 'Station Search Track'],
    ['/artist/Station%20Artist?view=discover', 'Station Top Track'],
    ['/album/Station%20Album?view=discover', 'Station Album Track'],
    ['/podcasts/feed?url=https%3A%2F%2Fexample.test%2Fstation.xml', 'Station Episode'],
  ]) {
    await page.goto(`/player/#${location}`);
    await expect(page.getByText(title, { exact: true }).first()).toBeVisible();
  }
  // A search reads its page twice: the quick stage and the complete one.
  expect(reads).toEqual(['search', 'search', 'catalog_artist', 'catalog_album', 'show']);
  expect(legacy).toEqual([]);
});
