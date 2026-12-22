import { expect, test, type Page } from '@playwright/test';
import { mockMusicEngine } from './music-browser-fixture';
import { settledBox } from './settle';

test('intelligent search keeps artist filters available while pending and after completion', async ({ page }) => {
  await mockMusicEngine(page);
  let release!: () => void;
  const pending = new Promise<void>((resolve) => { release = resolve; });
  const queries: string[] = [];
  const peeks: string[] = [];
  page.on('request', (request) => {
    if (request.url().includes('/youtube/peek')) peeks.push(request.url());
  });
  await page.route('**/api/catalog/search?**', async (route) => {
    const { searchParams } = new URL(route.request().url());
    queries.push(`${searchParams.get('q')} ${searchParams.get('stage') ?? 'complete'}`);
    await pending;
    await route.fulfill({ json: {
      items: [{ id: 'artist:extremoduro', type: 'artist', source: 'deezer', title: 'Extremoduro', artist: 'Extremoduro' }],
      sections: [{ id: 'top', item_ids: ['artist:extremoduro'] }, { id: 'artists', item_ids: ['artist:extremoduro'] }],
    } });
  });
  await page.goto('/player/#/search');
  const input = page.getByRole('searchbox', { name: 'Qué quieres escuchar?' });
  await input.fill('Extremoduro');
  const artists = page.getByRole('button', { name: 'Artistas', exact: true });
  await expect(artists).toBeVisible();
  await artists.click();
  await expect.poll(() => queries.length).toBe(2);
  await expect(artists).toHaveAttribute('aria-pressed', 'true');
  release();
  await expect(page.getByText('Extremoduro', { exact: true }).first()).toBeVisible();
  await expect(artists).toBeVisible();
  await expect(artists).toHaveAttribute('aria-pressed', 'true');
  expect(queries).toEqual(['Extremoduro quick', 'Extremoduro complete']);
  expect(peeks).toEqual([]);
  const tabs = page.getByRole('group', { name: 'Filtrar resultados' });
  const box = await tabs.boundingBox();
  expect(box).not.toBeNull();
  expect(box!.x).toBeGreaterThanOrEqual(0);
  expect(box!.x + box!.width).toBeLessThanOrEqual(page.viewportSize()!.width);
});

/** An engine that answers both stages of a search with songs named after the
 * query. The quick answer holds three of them; the complete one puts a provider
 * hit first and adds the rest. `complete` answers when its turn comes. */
async function mockStages(page: Page, complete: (query: string) => Promise<unknown>) {
  await mockMusicEngine(page);
  await page.route('**/api/catalog/search?**', async (route) => {
    const { searchParams } = new URL(route.request().url());
    const query = searchParams.get('q')!;
    const quick = searchParams.get('stage') === 'quick';
    const song = (name: string) => {
      const id = `${query}-${name}`.replace(/\W/g, '-').padEnd(11, '_').slice(0, 11);
      return {
        id: `song:${query}:${name}`, type: 'track', source: 'youtube', artist: 'Banda', duration: 180,
        title: `${query} ${name}`, raw: { id, title: `${query} ${name}`, artist: 'Banda' },
      };
    };
    const known = ['uno', 'dos', 'tres'].map(song);
    const items = quick ? known : [song('nuevo'), ...known, ...Array.from({ length: 30 }, (_, i) => song(`extra ${i}`))];
    await (quick ? new Promise((resolve) => setTimeout(resolve, 30)) : complete(query));
    // The page may have moved on and aborted this one.
    await route.fulfill({ json: {
      items, sections: [{ id: 'songs', layout: 'rows', item_ids: items.map((item) => item.id), total: items.length }],
    } }).catch(() => {});
  });
}

const field = (page: Page) => page.getByRole('searchbox', { name: 'Qué quieres escuchar?' });
const results = (page: Page) => page.locator('[data-search-results]');
/** A song by its activation control, which a phone names with the artist too. */
const row = (page: Page, title: string) =>
  results(page).getByRole('button', { name: new RegExp(`^${title}( — Banda)?$`) });

test('results stay on screen from the first letter that has any to the last', async ({ page }) => {
  await mockStages(page, () => new Promise((resolve) => setTimeout(resolve, 600)));
  await page.goto('/player/#/search');
  await field(page).focus();
  // Every painted frame, from the first results on.
  await page.evaluate(() => {
    const frames: string[] = [];
    Object.assign(window, { searchFrames: frames });
    const sample = () => {
      const region = document.querySelector<HTMLElement>('[data-search-results]');
      const shown = region?.innerText.trim() ? 'results' : 'nothing';
      if (shown === 'results' || frames.length) frames.push(shown);
      requestAnimationFrame(sample);
    };
    requestAnimationFrame(sample);
  });
  await field(page).pressSequentially('cancion', { delay: 160 });
  await expect(row(page, 'cancion uno')).toBeVisible();
  await expect(results(page)).toHaveAttribute('aria-busy', 'false');
  await expect(row(page, 'cancion nuevo')).toBeVisible();
  const frames = await page.evaluate(() => (window as unknown as { searchFrames: string[] }).searchFrames);
  expect(frames.length).toBeGreaterThan(20);
  expect(frames.filter((frame) => frame === 'nothing')).toEqual([]);
});

test('the complete answer keeps the scroll, the focus and a pressed row in place', async ({ page }) => {
  let release!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  await mockStages(page, () => gate);
  // Short enough for the three quick rows to scroll.
  await page.setViewportSize({ width: page.viewportSize()!.width, height: 380 });
  await page.goto('/player/#/search?q=cancion');
  const pressed = row(page, 'cancion dos');
  await expect(pressed).toBeVisible();
  // The answer is this query's, and still loading.
  await expect(results(page)).toHaveAttribute('aria-busy', 'false');
  await expect(page.getByRole('status', { name: /Cargando/ })).toBeAttached();
  await pressed.focus();
  const element = await pressed.elementHandle();
  const scroller = page.locator('[data-primary-scroll]');
  const top = await scroller.evaluate((el) => { el.scrollTop = 60; return el.scrollTop; });
  expect(top).toBeGreaterThan(20);

  const box = await settledBox(page, pressed);
  await page.mouse.move(box.x + 20, box.y + box.height / 2);
  await page.mouse.down();
  const arrived = page.waitForResponse((response) => /catalog\/search/.test(response.url()) && !response.url().includes('stage='));
  release();
  await arrived;
  await page.waitForTimeout(150);
  await expect(row(page, 'cancion nuevo')).toHaveCount(0);
  // The press itself shrinks the row by a hair; an arrival would move it by a row.
  const held = (await pressed.boundingBox())!;
  expect(Math.abs(held.y + held.height / 2 - box.y - box.height / 2)).toBeLessThan(4);
  await page.mouse.up();

  await expect(row(page, 'cancion nuevo')).toBeAttached();
  await expect(page.locator('[data-omni-player]')).toContainText('cancion dos');
  // Moved down one place by the new first row, and still the same element.
  expect(await pressed.evaluate((el, before) => el === before, element)).toBe(true);
  await expect(pressed).toBeFocused();
  // Browsers that anchor scrolling adjust it to what came in above. None may
  // send the listener back to the top.
  expect(await scroller.evaluate((el) => el.scrollTop)).toBeGreaterThan(top / 2);
});

test('a row of the previous query plays itself, and the next query starts at its top', async ({ page }) => {
  let hold = false;
  let release!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  await mockStages(page, () => hold ? gate : Promise.resolve());
  await page.goto('/player/#/search?q=cancion&tab=track%2Clibrary_track');
  await expect(row(page, 'cancion extra 29')).toBeAttached();
  const scroller = page.locator('[data-primary-scroll]');
  const steady = (await row(page, 'cancion uno').boundingBox())!.y;
  // Nothing quick to show for the next query: the previous results are all there is.
  await page.route('**/api/catalog/search?*stage=quick*', (route) => route.fulfill({ json: { items: [], sections: [] } }));
  hold = true;
  await field(page).fill('balada');
  await expect(results(page)).toHaveAttribute('aria-busy', 'true');
  // The one visible sign that these are not the answer yet; the name a CSS
  // module gives keyframes it does not own matches nothing.
  const bar = page.getByRole('status', { name: /Cargando/ });
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  expect(await bar.evaluate((el) => getComputedStyle(el, '::after').animationName)).toBe('soundsible-sweep');
  await page.emulateMedia({ reducedMotion: 'reduce' });
  // The loading bar takes no room from the results.
  expect((await row(page, 'cancion uno').boundingBox())!.y).toBe(steady);
  await row(page, 'cancion uno').click();
  await expect(page.locator('[data-omni-player]')).toContainText('cancion uno');
  await scroller.evaluate((el) => { el.scrollTop = 300; });
  release();
  await expect(row(page, 'balada nuevo')).toBeInViewport();
  expect(await scroller.evaluate((el) => el.scrollTop)).toBe(0);
});
