import { expect, test } from '@playwright/test';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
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

test('an engine that serves contract v1 fills the library from the Sync document alone', async ({ page, baseURL }) => {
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
  // WebKit's interception API rejects 304. Send actual HTTP responses for
  // Sync and forward the page and its source modules to the Vite server.
  const etag = 'W/"c1"';
  const server = createServer(async (req, res) => {
    if (new URL(req.url!, 'http://localhost').pathname === '/api/v1/sync') {
      const { 'x-soundsible-contract': contract, 'if-none-match': cursor } = req.headers;
      syncs.push({ contract: String(contract ?? ''), cursor });
      const unchanged = cursor === etag;
      res.writeHead(unchanged ? 304 : 200, {
        ETag: etag, 'Cache-Control': 'private, no-cache', 'Content-Type': 'application/json',
      });
      res.end(unchanged ? undefined : JSON.stringify(document));
      return;
    }
    try {
      const upstream = await fetch(`${baseURL}${req.url}`);
      const body = Buffer.from(await upstream.arrayBuffer());
      res.writeHead(upstream.status, { 'Content-Type': upstream.headers.get('content-type') ?? 'text/plain' });
      res.end(body);
    } catch {
      res.writeHead(502);
      res.end();
    }
  });
  await page.route(url => url.pathname === '/api/v1/sync', route => route.continue());

  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    const player = `http://127.0.0.1:${(server.address() as AddressInfo).port}/player/`;
    await page.goto(`${player}#/songs`);
    await expect(page.getByText('Sync Song', { exact: true }).first()).toBeVisible();
    await page.goto(`${player}#/playlists/Road`);
    await expect(page.getByText('Sync Song', { exact: true }).first()).toBeVisible();
    await page.goto(`${player}#/bookmarks`);
    await expect(page.getByText('Björk', { exact: true }).first()).toBeVisible();

    await expect.poll(() => syncs.length).toBeGreaterThan(1);
    expect(v0Reads).toEqual([]);
    expect(syncs[0]).toEqual({ contract: '1', cursor: undefined });
    expect(syncs.slice(1).every(sync => sync.contract === '1' && sync.cursor === etag)).toBe(true);
  } finally {
    server.closeAllConnections();
    await new Promise<void>(resolve => server.close(() => resolve()));
  }
});
