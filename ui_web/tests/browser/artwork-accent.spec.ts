import { expect, test, type Locator } from '@playwright/test';
import { mockMusicEngine, restoreQueueSession, TRACKS } from './music-browser-fixture';

const artwork = (fill: string) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="240" height="240"><rect width="240" height="240" fill="${fill}"/></svg>`;

test('shares the stage thumbnail, caches an album sample and rejects stale artwork', async ({ page }) => {
  await mockMusicEngine(page);
  const [blue, album, delayed, pink, placeholder] = TRACKS.slice(-5).reverse();
  await restoreQueueSession(page, { current: blue, requests: [], context: [album, delayed, pink, placeholder] });
  const revisions = new Map([[blue.id, `${'a'.repeat(64)}-1`], [album.id, `${'a'.repeat(64)}-8`]]);
  await page.route(url => url.pathname === '/api/library', route => route.fulfill({
    json: { tracks: TRACKS.map(track => ({ ...track, artwork_scope: 'test', artwork_revision: revisions.get(track.id) })),
      playlists: {}, settings: {}, podcast_subscriptions: [] },
  }));
  await page.addInitScript(() => {
    const read = CanvasRenderingContext2D.prototype.getImageData;
    CanvasRenderingContext2D.prototype.getImageData = function (...args) {
      if (this.canvas.width === 24) document.documentElement.dataset.sampleReads = String(+(document.documentElement.dataset.sampleReads ?? 0) + 1);
      return Reflect.apply(read, this, args);
    };
  });

  const requests = new Map<string, number>();
  let release!: () => void;
  const slow = new Promise<void>(resolve => { release = resolve; });
  await page.route('**/api/static/cover/**', async route => {
    const { pathname, searchParams } = new URL(route.request().url());
    const id = pathname.split('/').pop()!;
    if (searchParams.get('size') === 'thumb') requests.set(id, (requests.get(id) ?? 0) + 1);
    if (id === delayed.id && searchParams.get('size') === 'thumb') await slow;
    if (id === placeholder.id) {
      await route.fulfill({ path: 'assets/icons/icon-192.png', contentType: 'image/png' });
      return;
    }
    const color = revisions.has(id) ? '#1d71f0' : id === delayed.id ? '#0da840' : '#db1462';
    await route.fulfill({ contentType: 'image/svg+xml', headers: { 'cache-control': 'no-store' }, body: artwork(color) });
  });

  await page.goto('/player/#/settings/appearance');
  const root = page.locator('html');
  const source = page.getByRole('switch', { name: 'Acento de la portada' });
  const next = page.locator('[data-omni-player]').getByRole('button', { name: 'Siguiente' });
  const color = () => root.evaluate(el => getComputedStyle(el).getPropertyValue('--accent').trim());
  await expect(root).toHaveAttribute('data-artwork-accent', '');
  const blueAccent = await color();
  await expect(root).toHaveAttribute('data-sample-reads', '1');
  expect(requests.get(blue.id)).toBe(1);

  const staticState = await page.evaluate(() => ({
    stored: window.soundsibleAppearance!.get(),
    meta: document.querySelector('meta[name=theme-color]')!.getAttribute('content'),
  }));
  await source.click();
  await expect(root).not.toHaveAttribute('data-artwork-accent');
  await source.click();
  await expect(root).toHaveAttribute('data-artwork-accent', '');
  try {
    await next.click();
    await expect(page.locator('[data-omni-meta]')).toContainText(album.title);
    await expect.poll(color).toBe(blueAccent);
    await next.click();
    await expect.poll(() => requests.get(delayed.id)).toBe(1);
    await expect(root).not.toHaveAttribute('data-artwork-accent');
    await next.click();
    await expect(page.locator('[data-omni-meta]')).toContainText(pink.title);
    await expect(root).toHaveAttribute('data-artwork-accent', '');
    expect(await color()).not.toBe(blueAccent);
    await expect(root).toHaveAttribute('data-sample-reads', '2');

    const lateCover = page.waitForResponse(response => response.url().includes(`/cover/${delayed.id}?`) && response.url().includes('size=thumb'));
    release();
    await lateCover;
    await next.click();
    await expect(page.locator('[data-omni-meta]')).toContainText(placeholder.title);
    await expect(root).toHaveAttribute('data-sample-reads', '3');
    await expect(root).not.toHaveAttribute('data-artwork-accent');
  } finally {
    release();
  }
  expect(await page.evaluate(() => ({
    stored: window.soundsibleAppearance!.get(),
    meta: document.querySelector('meta[name=theme-color]')!.getAttribute('content'),
  }))).toEqual(staticState);
});

test('real queue advance and pause recolor the shell, player and list hearts together', async ({ page, isMobile }) => {
  await mockMusicEngine(page);
  const favourite = TRACKS[317];
  await page.route(url => url.pathname === '/api/library/saved', route => route.fulfill({
    json: { saved: [{ ...favourite, keys: [`lib:${favourite.id}`], favourite: true }] },
  }));
  await page.route('**/api/static/cover/**', route => {
    const blue = new URL(route.request().url()).pathname.endsWith('-320');
    return route.fulfill({ contentType: 'image/svg+xml', body: artwork(blue ? '#1d71f0' : '#db1462') });
  });
  await page.goto('/player/#/songs');
  if (isMobile) {
    await page.evaluate(() => localStorage.setItem('navigation:bottom', JSON.stringify(['/', '/songs', '/search', '/settings'])));
    await page.reload();
  }
  const root = page.locator('html');
  const pill = page.locator('[data-omni-player]');
  const toggle = pill.getByRole('button', { name: /^(Pausar|Reproducir)$/ });
  const heart = isMobile ? page.locator('[data-row-favourite]') : page.getByRole('button', { name: 'Quitar de favoritos' });
  const roleColor = (role: string) => root.evaluate((el, name) => {
    const swatch = document.createElement('span');
    el.querySelector('body')!.append(swatch);
    swatch.style.color = `var(${name})`;
    const color = getComputedStyle(swatch).color;
    swatch.remove();
    return color;
  }, role);
  const neutral = await roleColor('--accent-ink');

  await page.getByRole('button', { name: /Reproducir Canción de biblioteca 320/ }).click();
  await expect(toggle).toHaveAttribute('aria-label', 'Pausar');
  await expect.poll(() => roleColor('--accent-ink')).not.toBe(neutral);
  const blue = await roleColor('--accent-ink');
  await expect(heart).toHaveCSS('color', blue);
  await expect(toggle).toHaveCSS('color', blue);
  const navigation = isMobile
    ? page.locator('[data-stage-surface]').filter({ has: page.locator('[data-tab-link]') })
    : page.locator('aside[data-stage-surface]');
  const selected = (surface: Locator) => surface.locator('[aria-current="page"] svg');
  const wash = (surface: Locator) => surface.locator('[class*="wash"]');
  const washImage = (surface: Locator) => wash(surface).evaluate(element => getComputedStyle(element).backgroundImage);
  const wallpaper = (surface: Locator) => surface.locator('canvas[data-source-filter]:visible');
  await expect(navigation).toHaveCSS(isMobile ? 'border-top-width' : 'border-right-width', '0px');
  await expect(selected(navigation)).toHaveCSS('color', blue);
  await expect(wash(navigation)).toHaveCSS('background-image', /color\(srgb/);
  const blueWash = await washImage(navigation);
  if (isMobile) {
    await expect(pill).toHaveCSS('border-top-width', '1px');
    await expect(wash(pill)).toHaveCSS('background-image', blueWash);
    await expect(wallpaper(pill)).toHaveCount(1);
    await expect(wallpaper(navigation)).toHaveCount(1);
  }

  await pill.getByRole('button', { name: 'Siguiente' }).click();
  await expect(pill.locator('[data-omni-meta]')).toContainText('Canción de biblioteca 319');
  await expect(toggle).toHaveAttribute('aria-label', 'Pausar');
  await expect.poll(() => roleColor('--accent-ink')).not.toBe(blue);
  await expect(root).toHaveAttribute('data-artwork-accent', '');
  const pink = await roleColor('--accent-ink');
  expect(pink).not.toBe(neutral);
  await expect(heart).toHaveCSS('color', pink);
  await expect(selected(navigation)).toHaveCSS('color', pink);
  await expect.poll(() => washImage(navigation)).not.toBe(blueWash);
  const pinkWash = await washImage(navigation);
  if (isMobile) {
    await expect(wash(pill)).toHaveCSS('background-image', pinkWash);
    await page.getByRole('button', { name: 'Menú', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'Menú' });
    await expect(dialog).toHaveCSS('border-right-width', '0px');
    const drawer = dialog.locator('[data-stage-surface]');
    await expect(wash(drawer)).toHaveCSS('background-image', pinkWash);
    await expect(wallpaper(drawer)).toHaveCount(1);
    await expect(selected(drawer)).toHaveCSS('color', pink);
    await dialog.getByRole('button', { name: 'Cerrar' }).click();
    await expect(dialog).toHaveCount(0);
  }

  await pill.getByRole('button', { name: /^NORMAL:/ }).click();
  if (isMobile) await expect(page.locator('[data-player-veil]')).toHaveCSS('background-image', pinkWash);
  const play = page.locator('[data-player-stage-mode="now-playing"]').getByRole('button', { name: /^(Pausar|Reproducir)$/ });
  const fill = await roleColor('--accent');
  await expect(play).toHaveCSS('background-color', fill);
  await play.press('Space');
  await expect(play).toHaveAttribute('aria-label', 'Reproducir');
  await expect(play).toHaveCSS('background-color', fill);
  await play.press('Space');
  await expect(play).toHaveAttribute('aria-label', 'Pausar');
  await expect(play).toHaveCSS('background-color', fill);
});
