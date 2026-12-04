import { expect, test } from '@playwright/test';
import { mockMusicEngine, openMusicPlayer, TRACKS } from './music-browser-fixture';

for (const scenario of ['recovery', 'cancel', 'failure'] as const) {
  test(`durable downloads: ${scenario}`, async ({ page }) => {
    let queue = [{ id: 'job', status: 'pending', display_title: 'Recovered song' }];
    let requested = false;
    let release!: () => void;
    const held = new Promise<void>(resolve => { release = resolve; });
    await page.route('**/player/download-recovery-test', route => route.fulfill({
      contentType: 'text/html', body: '<!doctype html><title>Download recovery</title>',
    }));
    await page.route('**/api/**', async route => {
      const path = new URL(route.request().url()).pathname;
      if (path === '/api/downloader/queue/status') {
        return route.fulfill({ json: { queue, is_processing: false, logs: [] } });
      }
      if (path === '/api/downloader/queue/job') {
        requested = true;
        await held;
        if (scenario === 'failure') return route.fulfill({ status: 503, json: { error: 'Storage unavailable' } });
        queue = [];
        return route.fulfill({ json: { status: 'removed' } });
      }
      await route.fulfill({ json: {} });
    });
    await page.goto('/player/download-recovery-test');
    await page.evaluate(async () => {
      const path = '/player/src/stores/index.ts';
      const { actions } = await import(/* @vite-ignore */ path);
      await actions.loadDownloads();
    });
    const ids = () => page.evaluate(async () => {
      const path = '/player/src/stores/index.ts';
      const { state } = await import(/* @vite-ignore */ path);
      return state.downloads.queue.map((item: { id: string }) => item.id);
    });
    expect(await ids()).toEqual(['job']);
    if (scenario === 'recovery') {
      await page.reload();
      await page.evaluate(async () => {
        const path = '/player/src/stores/index.ts';
        const { actions } = await import(/* @vite-ignore */ path);
        await actions.loadDownloads();
      });
      expect(await ids()).toEqual(['job']);
      return;
    }
    const action = page.evaluate(async () => {
      const path = '/player/src/stores/index.ts';
      const { actions } = await import(/* @vite-ignore */ path);
      await actions.removeDownload('job');
    });
    await expect.poll(() => requested).toBe(true);
    expect(await ids()).toEqual(['job']);
    release();
    await action;
    await expect.poll(ids).toEqual(scenario === 'failure' ? ['job'] : []);
  });
}

test('Downloads exposes the known percentage as text outside the decorative artwork', async ({ page }) => {
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await mockMusicEngine(page);
  await page.route('**/api/downloader/queue/status', route => route.fulfill({ json: {
    queue: [
      { id: 'measured', status: 'downloading', phase: 'downloading', display_title: 'Digital Love', display_artist: 'Daft Punk', progress_percent: 42, speed: '1 MB/s' },
      { id: 'unmeasured', status: 'downloading', phase: 'downloading', display_title: 'Aerodynamic' },
    ], is_processing: true, logs: [],
  } }));
  await page.goto('/player/#/downloads');
  await expect(page.getByText('Descargando 42%', { exact: true })).toBeVisible();
  await expect(page.getByText('Descargando', { exact: true })).toBeVisible();
  const measured = page.locator('[data-tone="download"]:not([data-indeterminate])');
  const waiting = page.locator('[data-tone="download"][data-indeterminate]');
  const transform = () => waiting.evaluate(element => getComputedStyle(element).transform);
  const start = await transform();
  await expect.poll(transform).not.toBe(start);
  await expect(measured).toHaveCSS('transform', 'none');
});

test('the download tap stays acknowledged until a fast download appears in the library', async ({ page }) => {
  await mockMusicEngine(page);
  const enqueue = Promise.withResolvers<void>();
  const library = Promise.withResolvers<void>();
  const track = { id: 'clipTrack01', title: 'Digital Love', artist: 'Daft Punk', source: 'preview' };
  let requests = 0;
  let refreshRequested = false;
  await page.route('**/api/downloader/queue', async route => {
    requests += 1;
    await enqueue.promise;
    await route.fulfill({ json: { status: 'queued', ids: ['fast-job'] } });
  });
  await page.route(/\/api\/library(?:\?.*)?$/, async route => {
    const downloaded = requests > 0;
    if (downloaded) {
      refreshRequested = true;
      await library.promise;
    }
    const file = { id: 'digital-love-file', youtube_id: track.id, title: track.title, artist: track.artist, duration: 180 };
    await route.fulfill({ json: { tracks: downloaded ? [...TRACKS, file] : TRACKS, playlists: {}, settings: {} } });
  });
  await openMusicPlayer(page);
  await page.evaluate(async track => {
    const path = '/player/src/stores/index.ts';
    const { actions, setState } = await import(/* @vite-ignore */ path);
    await actions.toggleSaved({ keys: [`yt:${track.id}`], title: track.title, artist: track.artist });
    setState('playback', { currentTrack: track });
  }, track);
  const stage = page.locator('[data-player-stage-mode="now-playing"]');
  const download = stage.getByRole('button', { name: 'Descargar', exact: true });
  const ring = stage.getByRole('progressbar', { name: 'Descargando…' });
  try {
    await download.click();
    await expect(ring).toBeVisible();
    await expect(download).toHaveCount(0);
    enqueue.resolve();
    await expect.poll(() => refreshRequested).toBe(true);
    await expect(ring).toBeVisible();
    await expect(download).toHaveCount(0);
    library.resolve();
    await expect(ring).toHaveCount(0);
    await expect(download).toHaveCount(0);
    await expect(stage.getByRole('button', { name: 'Guardar en tu biblioteca', exact: true })).toHaveCount(0);
    await expect(stage.getByRole('button', { name: /favoritos/i })).toBeVisible();
    expect(requests).toBe(1);
  } finally {
    enqueue.resolve();
    library.resolve();
  }
});
