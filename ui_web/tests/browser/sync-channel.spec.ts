import { expect, test } from '@playwright/test';
import { mockMusicEngine } from './music-browser-fixture';

// The collection reads an engine before contract v1 answers; an engine that
// serves v1 is read through `/api/v1/sync` alone.
const V0_READS = ['/api/library', '/api/library/collection', '/api/library/saved', '/api/library/saved-entities',
  '/api/library/favourites', '/api/library/favourites/entries'];

const song = { ref: 'item:item-1', id: 'file-1', item_id: 'item-1', title: 'Sync Song', artist: 'Sync Artist', duration: 200 };
const document = {
  v: 1, cursor: 'c1', revision: 1, library_revision: 1,
  files: [song], items: [song], saved: [],
  playlists: [{ ref: 'playlist:p1', name: 'Road', items: ['item:item-1'] }],
  shows: [],
  saved_entities: [{ ref: 'catalog_artist:WzEsIjQyIiwiQmrDtnJrIl0', id: 'b1', kind: 'artist', name: 'Björk', artist: '',
    cover: '', destination: '/artist/Bj%C3%B6rk?view=discover&deezer_id=42', keys: ['artist:deezer:42'],
    added_at: '2026-12-09T00:00:00+00:00' }],
  settings: { playlist_ids: { Road: 'p1' } },
};

test('an engine that serves contract v1 fills the library from the Sync document alone', async ({ page }) => {
  await mockMusicEngine(page);
  const v0Reads: string[] = [];
  const syncs: Array<{ contract?: string; cursor?: string }> = [];
  await page.route(url => V0_READS.includes(url.pathname), route => {
    v0Reads.push(new URL(route.request().url()).pathname);
    return route.fallback();
  });
  await page.route(url => url.pathname === '/api/session', route => route.fulfill({ json: {
    engine_version: 'test', contract: { current: 1, served: [0, 1], client: 1, verdict: 'ok' },
    requires_login: true, account: null, products: [], capabilities: [],
  } }));
  await page.route(url => url.pathname === '/api/v1/sync', route => {
    const headers = route.request().headers();
    syncs.push({ contract: headers['x-soundsible-contract'], cursor: headers['if-none-match'] });
    if (headers['if-none-match'] === 'W/"c1"') return route.fulfill({ status: 304 });
    return route.fulfill({ json: document, headers: { ETag: 'W/"c1"' } });
  });

  await page.goto('/player/#/songs');
  await expect(page.getByText('Sync Song', { exact: true }).first()).toBeVisible();
  await page.goto('/player/#/playlists/Road');
  await expect(page.getByText('Sync Song', { exact: true }).first()).toBeVisible();
  await page.goto('/player/#/bookmarks');
  await expect(page.getByText('Björk', { exact: true }).first()).toBeVisible();

  expect(v0Reads).toEqual([]);
  expect(syncs[0]).toEqual({ contract: '1', cursor: undefined });
  expect(syncs.slice(1).every(sync => sync.cursor === 'W/"c1"')).toBe(true);
});
