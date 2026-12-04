import { expect, test } from '@playwright/test';
import { mockMusicEngine, openMusicPlayer, TRACKS } from './music-browser-fixture';

for (const layout of ['rows', 'grid'] as const) {
  test(`artwork in a ${layout} collection below a header starts at the viewport edge`, async ({ page }) => {
    await mockMusicEngine(page);
    await page.route('**/api/static/cover/probe-*', route => route.fulfill({
      contentType: 'image/svg+xml',
      body: '<svg xmlns="http://www.w3.org/2000/svg" width="160" height="160"><rect width="100%" height="100%" fill="blue"/></svg>',
    }));
    await page.goto('/player/');
    await page.evaluate(async layout => {
      const path = '/player/tests/browser/fixtures/artwork-probe.tsx';
      (await import(path)).mountCollection(layout);
    }, layout);
    const scrollport = page.locator('[data-artwork-collection]');
    const images = scrollport.locator('img');
    await expect(images.first()).toBeAttached();
    await scrollport.evaluate(async element => {
      element.scrollTop = 300;
      await new Promise(requestAnimationFrame);
      await new Promise(requestAnimationFrame);
    });
    await expect(scrollport.locator('img[src]')).toHaveCount(0);
    await scrollport.evaluate(element => { element.scrollTop = 301; });
    await expect.poll(() => images.first().evaluate((element: HTMLImageElement) =>
      element.complete && element.naturalWidth > 0 && getComputedStyle(element).opacity === '1')).toBe(true);
    await expect(images.nth(layout === 'rows' ? 1 : 2)).not.toHaveAttribute('src', /probe-/);
  });
}

test('a fast jump requests the new viewport before scrolling settles', async ({ page }) => {
  await mockMusicEngine(page);
  await page.route('**/api/static/cover/**', route => {
    const size = Number(new URL(route.request().url()).searchParams.get('size'));
    return route.fulfill({ contentType: 'image/svg+xml', body:
      `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}"><rect width="100%" height="100%" fill="blue"/></svg>` });
  });
  await page.goto('/player/#/songs');
  const rows = page.locator('[data-collection-rows]');
  await expect(rows.locator('img[src]').first()).toBeVisible();
  const viewport = await rows.evaluate(async canvas => {
    const scrollport = canvas.closest<HTMLElement>('[data-primary-scroll]')!;
    const height = canvas.querySelector('[data-index]')!.getBoundingClientRect().height;
    scrollport.scrollTop = height * 180;
    for (let frame = 0; frame < 10; frame++) {
      await new Promise(requestAnimationFrame);
      if (![...canvas.classList].some(name => name.includes('scrollingFast'))) continue;
      const bounds = scrollport.getBoundingClientRect();
      const visible = [...canvas.querySelectorAll('[data-index]')].filter(row => {
        const box = row.getBoundingClientRect();
        return box.bottom > bounds.top && box.top < bounds.bottom;
      });
      if (visible.length < 2) continue;
      const sources = visible.map(row => {
        const img = row.querySelector('img')!;
        return { index: Number(row.getAttribute('data-index')), src: img.getAttribute('src'), srcset: img.srcset };
      });
      if (sources.some(row => row.src)) return sources;
    }
    return [];
  });
  expect(viewport.length).toBeGreaterThan(2);
  expect(viewport.every(row => row.index > 100)).toBe(true);
  for (const row of viewport.filter(row => row.src)) {
    expect(row.src).toMatch(/size=160.*fit=square/);
    expect(row.srcset).toMatch(/160w, .*size=320.*fit=square.*320w/);
  }
  for (const row of viewport) {
    await expect(rows.locator(`[data-index="${row.index}"] img`)).toHaveAttribute('src', /size=160/);
  }
});

test('NORMAL and DJ choose artwork for the rendered slot and device density', async ({ page }) => {
  await mockMusicEngine(page);
  await page.route('**/api/library?*', route => route.fulfill({ json: {
    tracks: TRACKS.map(track => ({ ...track, artwork_revision: 'fixture-1', artwork_width: 1280, artwork_height: 720 })),
    playlists: {}, settings: {}, podcast_subscriptions: [],
  } }));
  const images: string[] = [];
  await page.route('**/api/static/cover/**', route => {
    const url = new URL(route.request().url());
    images.push(url.toString());
    const size = Math.min(Number(url.searchParams.get('size')) || 1280, 720);
    return route.fulfill({ contentType: 'image/svg+xml', body:
      `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 720 720"><defs><linearGradient id="g"><stop stop-color="#235789"/><stop offset="1" stop-color="#ef709d"/></linearGradient></defs><rect width="720" height="720" fill="url(#g)"/><circle cx="360" cy="360" r="200" fill="#102030"/><circle cx="360" cy="360" r="60" fill="#ef709d"/></svg>` });
  });
  await openMusicPlayer(page);
  const verify = async (mode: string) => {
    const image = page.locator(`[data-player-stage-mode="${mode}"] [data-player-cover-slot] img`);
    await expect(image).toBeVisible();
    await expect.poll(() => image.evaluate((element: HTMLImageElement) => element.complete && element.naturalWidth > 0)).toBe(true);
    const info = await image.evaluate((element: HTMLImageElement) => ({
      src: element.currentSrc, width: element.getBoundingClientRect().width, density: devicePixelRatio,
    }));
    const url = new URL(info.src);
    const selected = Math.min(Number(url.searchParams.get('size')), 720);
    expect(selected).toBeGreaterThanOrEqual(Math.min(Math.ceil(info.width * info.density), 720));
    expect(url.searchParams.get('fit')).toBe('square');
    expect(url.searchParams.get('rev')).toBe('fixture-1');
    expect(await image.getAttribute('loading')).toBe('eager');
  };
  await verify('now-playing');
  await page.getByRole('tab', { name: /DJ/ }).click();
  await verify('auto');
  // The image element's fallback original must not cause an extra original download.
  expect(images.filter(src => !new URL(src).searchParams.has('size'))).toEqual([]);
  await page.screenshot({ path: `/tmp/soundsible-artwork-${test.info().project.name}.png` });
});

for (const catalog of [false, true]) {
  test(`preview artwork keeps ${catalog ? 'catalog provenance' : 'its working image after a failed upgrade'}`, async ({ page }) => {
    await mockMusicEngine(page);
    const requested: string[] = [];
    await page.route('https://i.ytimg.com/**', async route => {
      requested.push(route.request().url());
      if (route.request().url().includes('maxresdefault')) return route.fulfill({ status: 404, body: '' });
      return route.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="320" height="180"><rect width="320" height="180" fill="blue"/></svg>' });
    });
    await page.route('https://cdn-images.dzcdn.net/**', route => route.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1000"><rect width="1000" height="1000" fill="green"/></svg>' }));
    const initial = catalog ? 'https://cdn-images.dzcdn.net/images/cover/fixture/1000.jpg'
      : 'https://i.ytimg.com/vi/abcdefghijk/mqdefault.jpg';
    await page.goto('/player/');
    await page.evaluate(async cover => {
      const path = '/player/tests/browser/fixtures/artwork-probe.tsx';
      (await import(path)).mount(cover);
    }, initial);
    const img = page.locator('[data-cover-probe] img');
    await expect.poll(() => img.evaluate((el: HTMLImageElement) => el.complete && el.naturalWidth > 0)).toBe(true);
    await page.evaluate(async () => {
      const path = '/player/tests/browser/fixtures/artwork-probe.tsx';
      (await import(path)).upgrade();
    });
    if (!catalog) await expect.poll(() => requested.filter(url => url.includes('maxresdefault')).length).toBe(1);
    await expect.poll(() => img.evaluate((el: HTMLImageElement) => el.complete && el.naturalWidth > 0 && el.currentSrc)).toBe(initial);
    if (catalog) expect(requested).toEqual([]);
  });
}

test('row artwork retains its thumbnail when a larger candidate is registered', async ({ page }) => {
  await mockMusicEngine(page);
  const requests: string[] = [];
  await page.route('https://i.ytimg.com/**', route => {
    requests.push(route.request().url());
    return route.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="320" height="180"><rect width="320" height="180" fill="blue"/></svg>' });
  });
  await page.goto('/player/');
  await page.evaluate(async () => {
    const path = '/player/tests/browser/fixtures/artwork-probe.tsx';
    (await import(path)).mount('https://i.ytimg.com/vi/abcdefghijk/mqdefault.jpg', true);
  });
  const cover = page.locator('[data-cover-probe] [data-row-cover] img');
  await expect(cover).toHaveAttribute('src', /mqdefault/);
  await expect.poll(() => cover.evaluate((el: HTMLImageElement) => el.complete && el.naturalWidth > 0)).toBe(true);
  await page.evaluate(async () => {
    const path = '/player/tests/browser/fixtures/artwork-probe.tsx';
    (await import(path)).upgrade();
  });
  await expect(cover).toHaveAttribute('src', /mqdefault/);
  expect(requests.some(url => url.includes('maxresdefault'))).toBe(false);
});
