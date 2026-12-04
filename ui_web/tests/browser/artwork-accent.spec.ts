import { expect, test, type Page } from '@playwright/test';
import type { PlaybackPhase } from '../../src/stores/core';
import { mockMusicEngine } from './music-browser-fixture';

async function transport(page: Page, id: string, phase: PlaybackPhase, revision?: string) {
  await page.evaluate(async ({ id, phase, revision }) => {
    const core = '/player/src/stores/core.ts', media = '/player/src/lib/media.ts';
    const { setState } = await import(/* @vite-ignore */ core) as typeof import('../../src/stores/core');
    const { patchArtworkMetadata } = await import(/* @vite-ignore */ media) as typeof import('../../src/lib/media');
    if (revision) patchArtworkMetadata([{ id, artwork_scope: 'test', artwork_revision: revision }], []);
    setState('playback', { currentTrack: { id, title: id, artist: 'Accent', duration: 180 }, phase,
      isPlaying: phase === 'playing', muted: true, volume: 0 });
  }, { id, phase, revision });
}

const artwork = (fill: string) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="240" height="240"><rect width="240" height="240" fill="${fill}"/></svg>`;

test('shares the backdrop thumb, follows transport and rejects stale artwork', async ({ page }) => {
  await mockMusicEngine(page);
  await page.addInitScript(() => {
    const read = CanvasRenderingContext2D.prototype.getImageData;
    CanvasRenderingContext2D.prototype.getImageData = function (...args) {
      if (this.canvas.width === 24) document.documentElement.dataset.sampleReads = String(+(document.documentElement.dataset.sampleReads ?? 0) + 1);
      return Reflect.apply(read, this, args);
    };
  });
  const blueHash = '1'.repeat(64);
  const purpleHash = '2'.repeat(64);
  const requests = new Map<string, number>();
  let release!: () => void;
  const slow = new Promise<void>(resolve => { release = resolve; });
  await page.route('**/api/static/cover/accent-*', async route => {
    const { pathname, searchParams } = new URL(route.request().url());
    const id = pathname.split('/').pop()!;
    if (searchParams.get('size') === 'thumb') requests.set(id, (requests.get(id) ?? 0) + 1);
    if (id === 'accent-slow') await slow;
    if (id === 'accent-placeholder') {
      await route.fulfill({ path: 'assets/icons/icon-192.png', contentType: 'image/png' });
      return;
    }
    const color = searchParams.get('rev')?.startsWith(`${blueHash}-`) ? '#1d71f0' : '#db1462';
    await route.fulfill({ contentType: 'image/svg+xml', headers: { 'cache-control': 'no-store' }, body: artwork(color) });
  });
  await page.goto('/player/#/settings/appearance');
  const root = page.locator('html');
  const fixed = page.getByRole('radio', { name: 'Fijo', exact: true });
  const cover = page.getByRole('radio', { name: 'Portada', exact: true });
  await fixed.check();
  const color = () => root.evaluate(el => el.style.getPropertyValue('--artwork-fill'));
  await transport(page, 'accent-blue', 'playing', `${blueHash}-1`);
  await expect.poll(() => requests.get('accent-blue')).toBe(1);
  await expect(root).not.toHaveAttribute('data-artwork-accent');
  const staticState = await page.evaluate(() => ({
    stored: JSON.stringify(window.soundsibleAppearance!.get()),
    meta: document.querySelector('meta[name=theme-color]')!.getAttribute('content'),
  }));
  await cover.check();
  await expect(root).toHaveAttribute('data-artwork-accent', '');
  const blue = await color();
  await expect(root).toHaveAttribute('data-sample-reads', '1');
  expect(requests.get('accent-blue')).toBe(1);
  await transport(page, 'accent-same-album', 'playing', `${blueHash}-7`);
  await expect.poll(color).toBe(blue);
  await expect(root).toHaveAttribute('data-sample-reads', '1');

  await transport(page, 'accent-slow', 'playing', 'red-1');
  await expect.poll(() => requests.get('accent-slow')).toBe(1);
  await expect(root).not.toHaveAttribute('data-artwork-accent');
  await transport(page, 'accent-blue', 'playing', `${purpleHash}-2`);
  await expect(root).toHaveAttribute('data-artwork-accent', '');
  const next = await color();
  expect(next).not.toBe(blue);
  release();
  await transport(page, 'accent-blue', 'buffering');
  await expect.poll(color).toBe(next);
  await transport(page, 'accent-blue', 'recovering');
  await expect.poll(color).toBe(next);
  await transport(page, 'accent-blue', 'paused');
  await expect(root).not.toHaveAttribute('data-artwork-accent');
  await transport(page, 'accent-placeholder', 'playing');
  await expect(root).toHaveAttribute('data-sample-reads', '3');
  await expect(root).not.toHaveAttribute('data-artwork-accent');

  await transport(page, 'accent-blue', 'playing');
  await expect(root).toHaveAttribute('data-artwork-accent', '');
  await page.getByRole('radio', { name: 'Personalizado', exact: true }).check();
  await expect(page.getByRole('img', { name: 'Vista previa de colores' })).toBeVisible();
  await expect(root).not.toHaveAttribute('data-artwork-accent');
  await page.goto('/player/#/songs');
  await expect(root).toHaveAttribute('data-artwork-accent', '');

  // Switch back to the original static appearance before comparing it.
  expect(await page.evaluate(async () => {
    window.soundsibleAppearance!.set({ theme: 'system' });
    return { stored: JSON.stringify(window.soundsibleAppearance!.get()),
      meta: document.querySelector('meta[name=theme-color]')!.getAttribute('content') };
  })).toEqual(staticState);
});
