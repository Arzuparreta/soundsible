import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Locator, type Page } from '@playwright/test';
import { mockMusicEngine, openMiniPlayer, restoreQueueSession, TRACKS } from './music-browser-fixture';
import { settle } from './settle';
import { snapPlayerCarousel } from './playerGestures';
import { showPlayerPanel } from './playerPanels';

/**
 * The queue shows what the listener decided — the song playing and the songs
 * they asked for — and then the finite collection as one card. Autoplay stays
 * in the queue header while songs scroll.
 */

const newest = TRACKS[319];
/** Enough requests that their lane cannot fit and has to scroll itself. */
const REQUESTS = TRACKS.slice(200, 230);

async function openQueuePanel(page: Page, song = /Canción de biblioteca 320/) {
  await openMiniPlayer(page, song);
  await showPlayerPanel(page, 'queue');
  const queue = page.locator('[data-now-playing-tile="queue"]');
  await expect(queue).toBeVisible();
  await settle(page, '[data-now-playing-tile="queue"]');
  return queue;
}

/** Play the song at the top of the library — the list reads newest first. */
async function playFromLibrary(page: Page) {
  await page.goto('/player/#/songs');
  await page.getByRole('button', { name: /Reproducir Canción de biblioteca 320/ }).click();
  return openQueuePanel(page);
}

/** Drop a row on the seam under `target`: the list places a drop at the seam
 * nearest the pointer, so aiming at the middle of a row is a coin toss. */
async function dragBelow(source: Locator, target: Locator) {
  const box = await target.boundingBox();
  await source.dragTo(target, { targetPosition: { x: 40, y: box!.height - 6 } });
}

/** A collection whose card unfolds its songs in the queue. */
const PLAYLIST = { id: 'playlist:Viaje', kind: 'playlist', label: 'Viaje', destination: '/playlists/Viaje' } as const;

/** Come back to a paused session with a long lane of requests. */
async function restoreLongQueue(page: Page, descriptor?: Parameters<typeof restoreQueueSession>[1]['descriptor']) {
  await restoreQueueSession(page, { current: newest, requests: REQUESTS, context: TRACKS.slice(0, 5), descriptor });
  await page.goto('/player/#/songs');
  return openQueuePanel(page);
}

test.beforeEach(async ({ page }) => {
  await mockMusicEngine(page);
});

test('the library continues as one card, not as a row per song', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 0) < 1024, 'the phone gets the same cards on its queue page');
  const queue = await playFromLibrary(page);

  // Compact docked queue shows the sounding song in the sticky mini-player
  // header instead of duplicating it as a static row in the list.
  await expect(queue.locator('[data-player-mini-header]')).toContainText('Canción de biblioteca 320');
  await expect(queue.locator('[data-drag-row]')).toHaveCount(0);
  const context = queue.locator('[data-queue-card="context"]');
  await expect(context).toBeVisible();
  // `text-transform: uppercase` is CSS only, so the DOM keeps the real casing.
  await expect(context).toContainText('Tu biblioteca');
  await expect(context.locator('[data-card-detail]')).toHaveText('Biblioteca · 319 pistas');

  await expect(queue.getByRole('button', { name: 'Autoplay · Desactivado' })).toBeVisible();

  const violations = await new AxeBuilder({ page }).include('[data-now-playing-tile="queue"]').analyze();
  expect(violations.violations).toEqual([]);
});

test('removing the context keeps the song and lets its continuation be turned on for this session', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 0) < 1024, 'keyboard regression for the desktop popover');
  const settings: unknown[] = [];
  await page.route((url) => url.pathname === '/api/discovery/settings', async (route) => {
    if (route.request().method() !== 'GET') settings.push(route.request().postDataJSON());
    await route.fulfill({ json: { learning_enabled: true, autoplay_enabled: false } });
  });
  const queue = await playFromLibrary(page);

  await queue.getByRole('button', { name: 'Quitar Tu biblioteca de la cola' }).click();
  await expect(queue.locator('[data-queue-card="context"]')).toHaveCount(0);
  await expect(queue.locator('[data-player-mini-header]')).toContainText('Canción de biblioteca 320');
  await expect(queue.locator('[data-drag-row]')).toHaveCount(0);

  const autoplay = queue.locator('[data-queue-autoplay]');
  await autoplay.focus();
  await page.keyboard.press('Enter');
  const menu = page.getByRole('menu', { name: 'Autoplay' });
  const off = menu.getByRole('menuitemradio', { name: 'Desactivado' });
  await expect(off).toBeFocused();
  await expect(off).toHaveAttribute('aria-checked', 'true');
  await page.keyboard.press('ArrowDown');
  await expect(menu.getByRole('menuitemradio', { name: 'Seguir la cola' })).toBeFocused();
  await page.keyboard.press('Enter');
  await expect(autoplay).toHaveAccessibleName('Autoplay · Seguir la cola');
  await expect(autoplay).toBeFocused();
  expect(settings).toEqual([]);
});

test('pinning the playing song from Autoplay keeps the collection and requests', async ({ page, isMobile }) => {
  const queue = await restoreLongQueue(page, PLAYLIST);
  const autoplay = queue.locator('[data-queue-autoplay]');
  const requests = queue.locator('[data-section="manual"] [data-drag-row]');
  const firstRequest = await requests.first().getAttribute('data-drag-row');
  const options = page.getByRole(isMobile ? 'dialog' : 'menu', { name: 'Autoplay' });
  const option = (name: string) => options.getByRole(isMobile ? 'button' : 'menuitemradio', { name, exact: true });

  await autoplay.click();
  await option('Similares a esta canción').click();
  await expect(autoplay).toHaveAccessibleName('Autoplay · Similares a Canción de biblioteca 320');
  await expect.poll(() => queue.getByRole('heading', { name: 'En cola' })
    .evaluate(heading => heading.scrollWidth - heading.clientWidth)).toBe(0);
  await expect(queue.locator('[data-queue-card="context"]')).toContainText('Viaje');
  await expect(requests.first()).toHaveAttribute('data-drag-row', firstRequest!);
  await expect(page.locator('[data-omni-player]')).toContainText('Canción de biblioteca 320');

  await autoplay.click();
  await expect(option('Similares a Canción de biblioteca 320')).toHaveAttribute(isMobile ? 'aria-pressed' : 'aria-checked', 'true');
  const audit = await new AxeBuilder({ page }).include(isMobile ? '[role="dialog"]' : '[role="menu"]').analyze();
  expect(audit.violations).toEqual([]);
  await option('Desactivado').click();
  await expect(autoplay).toHaveAccessibleName('Autoplay · Desactivado');
  await expect(queue.locator('[data-queue-card="context"]')).toContainText('Viaje');
  await expect(requests.first()).toHaveAttribute('data-drag-row', firstRequest!);
});

test('expanding the collection keeps the player open and exposes the real queue order', async ({ page, isMobile }) => {
  const queue = await restoreLongQueue(page, PLAYLIST);
  const card = queue.locator('[data-queue-card="context"]');
  const expand = card.locator('[data-card-expand]');
  await expand.click({ position: { x: 24, y: 24 } });
  await expect(expand).toHaveAttribute('aria-expanded', 'true');
  await expect(page.locator('[data-player-surface-open]')).toHaveCount(1);
  const songs = queue.locator('[data-card-songs]');
  await expect(songs.locator('[data-drag-row]')).toHaveCount(5);
  const dropdown = card.locator('button[aria-expanded]').last();
  const remove = card.getByRole('button', { name: /Quitar .* de la cola/ });
  const left = await dropdown.boundingBox(); const right = await remove.boundingBox();
  expect(left!.x + left!.width).toBeLessThanOrEqual(right!.x);
  const rows = songs.locator('[data-drag-row]');
  if (!isMobile) {
    const first = await rows.first().getAttribute('data-drag-row');
    await dragBelow(rows.first(), rows.nth(2));
    await expect(rows.nth(2)).toHaveAttribute('data-drag-row', first!);
    await expect(expand).toHaveAttribute('aria-expanded', 'true');
  }
  const violations = await new AxeBuilder({ page }).include('[data-now-playing-tile="queue"]').analyze();
  expect(violations.violations).toEqual([]);
  await songs.getByRole('button', { name: /Canción de biblioteca [1-5].*Artista/ }).first().click();
  await expect(page.locator('[data-omni-player]')).toContainText(/Canción de biblioteca [1-5]/);
  await expect(queue.locator('[data-card-songs]')).toBeVisible();
  await card.locator('button[aria-expanded]').last().click();
  await expect(queue.locator('[data-card-songs]')).toHaveCount(0);
});

test('a request dragged with the mouse shows where it will land and lands there', async ({ page, isMobile }) => {
  test.skip(isMobile, 'a phone moves songs from their menu');
  const queue = await restoreLongQueue(page, PLAYLIST);
  const rows = queue.locator('[data-section="manual"] [data-drag-row]');
  const id = (index: number) => rows.nth(index).getAttribute('data-drag-row');
  const [first, third, fourth] = [await id(0), await id(2), await id(3)];
  const from = (await rows.nth(0).boundingBox())!;
  const to = (await rows.nth(3).boundingBox())!;

  await page.mouse.move(from.x + 40, from.y + from.height / 2);
  await page.mouse.down();
  await page.mouse.move(from.x + 40, to.y + 6, { steps: 8 });
  // The line sits on the top edge of the fourth request: between it and the third.
  await expect(queue.locator(`[data-drag-row="${fourth}"]`)).toHaveAttribute('data-seam', 'before');
  await expect(queue.locator('[data-seam]')).toHaveCount(1);
  await page.mouse.up();

  await expect(rows.nth(2)).toHaveAttribute('data-drag-row', first!);
  await expect(rows.nth(1)).toHaveAttribute('data-drag-row', third!);
  await expect(rows.nth(3)).toHaveAttribute('data-drag-row', fourth!);
  await expect(queue.locator('[data-seam]')).toHaveCount(0);
});

test('the library card opens the library and leaves the music playing', async ({ page, isMobile }) => {
  await page.goto('/player/#/songs');
  await page.getByRole('button', { name: /Reproducir Canción de biblioteca 320/ }).click();
  await page.goto('/player/#/playlists');
  const queue = await openQueuePanel(page);
  await expect(queue).not.toHaveAttribute('inert', '');
  // The whole library is a tap away in the navigation: its card never unfolds it.
  await expect(queue.locator('[data-queue-card="context"] [aria-expanded]')).toHaveCount(0);

  const open = queue.getByRole('button', { name: 'Abrir Tu biblioteca' });
  if (isMobile) await open.tap();
  else await open.click();
  await expect(page).toHaveURL(/#\/songs$/);
  if (isMobile) {
    // A phone's player covers the app, so it gets out of the way.
    await expect(page.locator('[data-player-surface-open]')).toHaveCount(0);
    await expect(page.locator('[data-omni-player]')).toContainText('Canción de biblioteca 320');
  } else {
    // Docked beside the app, the player stays where it is.
    await expect(page.locator('[data-player-surface-open]')).toBeVisible();
    await expect(page.locator('#now-playing-view [data-player-tile="stage"]')).toContainText('Canción de biblioteca 320');
  }
});

test('editing an expanded collection keeps it open with the songs it was showing', async ({ page, isMobile }) => {
  await restoreQueueSession(page, { current: newest, requests: [], context: TRACKS.slice(0, 40), descriptor: PLAYLIST });
  await page.goto('/player/#/songs');
  const queue = await openQueuePanel(page);
  const expand = queue.locator('[data-card-expand]');
  await expand.click({ position: { x: 24, y: 24 } });
  await queue.getByRole('button', { name: 'Mostrar más' }).click();
  const rows = queue.locator('[data-card-songs] [data-drag-row]');
  await expect(rows).toHaveCount(24);

  const row = rows.nth(15);
  const id = await row.getAttribute('data-drag-row');
  const moved = queue.locator(`[data-card-songs] [data-drag-row="${id}"]`);
  if (isMobile) {
    await moved.locator('[data-row-menu]').click();
    await page.getByRole('dialog').getByText('Mover', { exact: true }).click();
    await moved.locator('[data-edit-command="down"]').click();
    await expect(moved.locator('[data-edit-command="done"]')).toBeVisible();
    await moved.locator('[data-edit-command="done"]').click();
    await expect(moved.locator('[data-row-menu]')).toBeFocused();
  } else {
    // Both ends in sight first: a drop target scrolled into view after the
    // press would slide another row under the pointer before the drag starts.
    await moved.evaluate(node => node.scrollIntoView({ block: 'center' }));
    await dragBelow(moved, rows.nth(16));
  }
  await expect(rows.nth(16)).toHaveAttribute('data-drag-row', id!);
  await expect(rows).toHaveCount(24);

  await moved.locator('[data-row-menu]').click();
  await page.getByRole('dialog').getByText('Quitar de la cola', { exact: true }).click();
  await expect(moved).toHaveCount(0);
  await expect(rows).toHaveCount(24);
  await expect(expand).toHaveAttribute('aria-expanded', 'true');
});

for (const kind of ['album', 'artist', 'playlist', 'favourites', 'search'] as const) {
  test(`${kind} cards unfold a long collection twelve songs at a time`, async ({ page, isMobile }) => {
    await restoreQueueSession(page, { current: newest, requests: [], context: TRACKS.slice(0, 40),
      descriptor: { id: `fixture-${kind}`, kind, label: `Collection ${kind}` } });
    await page.goto('/player/#/songs');
    const queue = await openQueuePanel(page);
    await queue.locator('[data-card-expand]').click({ position: { x: 24, y: 24 } });
    const songs = queue.locator('[data-card-songs]');
    const rows = songs.locator('[data-drag-row]');
    const more = songs.getByRole('button', { name: 'Mostrar más' });
    await expect(rows).toHaveCount(12);
    await expect(songs).toContainText('Canción de biblioteca 1');
    for (const shown of [24, 36, 40]) {
      await more.click();
      await expect(rows).toHaveCount(shown);
    }
    await expect(songs).toContainText('Canción de biblioteca 40');
    await expect(more).toHaveCount(0);
    // The last page took the button away; focus went to the first song it revealed.
    await expect(rows.nth(36).locator('button').first()).toBeFocused();
    await expect(queue.locator('[data-card-expand]')).toHaveAttribute('aria-expanded', 'true');
  });
}

test('section labels never land on top of each other', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 0) < 1024, 'desktop-only regression');
  const queue = await restoreLongQueue(page);

  const heads = queue.locator('section[data-head] > div:first-child');
  await expect.poll(() => heads.count()).toBe(2);
  // The panel settled before the lanes existed. They arrive with an entrance of
  // their own, and a rect read inside it is a rect of something still growing.
  await settle(page, '[data-now-playing-tile="queue"]');

  const boxes = await heads.evaluateAll((nodes) =>
    nodes.map((node) => {
      const rect = node.getBoundingClientRect();
      return { top: rect.top, bottom: rect.bottom, text: node.textContent ?? '' };
    }),
  );
  for (let i = 1; i < boxes.length; i += 1) {
    const above = boxes[i - 1];
    const below = boxes[i];
    expect(above.bottom, `"${above.text}" overlaps "${below.text}"`).toBeLessThanOrEqual(below.top);
  }

  // A lane squeezed past its label is a lane showing none of its songs, which
  // is the same collapse seen from the other side. Polled rather than read
  // once: a lane that has not finished laying out measures zero.
  const laneRows = queue.locator('[data-section-rows]');
  await expect(laneRows).toHaveCount(1);
  await expect
    .poll(async () => {
      const heights = await laneRows.evaluateAll((nodes) => nodes.map((node) => node.getBoundingClientRect().height));
      return Math.min(...heights);
    }, { message: 'every lane must show songs, not only its label' })
    .toBeGreaterThan(40);
  // However long the requests get, the continuation stays in sight.
  await expect(queue.locator('[data-queue-card="context"]')).toBeInViewport();
  await expect(queue.locator('[data-queue-autoplay]')).toBeInViewport();
});

test('NORMAL queue scrolls vertically without sideways drift at every interface size', async ({ page, isMobile }) => {
  const queue = await restoreLongQueue(page, PLAYLIST);
  await queue.locator('[data-card-expand]').click({ position: { x: 24, y: 24 } });

  for (const size of ['compact', 'normal', 'large']) {
    await page.evaluate(size => { document.documentElement.dataset.interfaceSize = size; }, size);
    await settle(page, '[data-now-playing-tile="queue"]');
    // Check the outer fallback scroller as well as each song lane. Overflow
    // hidden alone would mask an oversized header while still allowing drift.
    const scrollers = queue.locator('[data-section-rows]');
    await expect.poll(() => queue.evaluate(tile => {
      const lane = tile.querySelector('[data-section-rows]')!;
      const outer = lane.closest('section')!.parentElement!;
      return outer.scrollWidth - outer.clientWidth;
    }), { message: `${size}: the section headers must fit the queue` }).toBe(0);
    for (const scroller of await scrollers.all()) {
      expect(await scroller.evaluate(node => node.scrollWidth - node.clientWidth), `${size}: songs must fit their lane`).toBe(0);
      expect(await scroller.evaluate(node => { node.scrollLeft = 100; return node.scrollLeft; })).toBe(0);
    }
    const requests = queue.locator('[data-section="manual"] [data-section-rows]');
    await expect.poll(() => requests.evaluate(node => {
      node.scrollTop = node.scrollHeight;
      return node.scrollTop;
    }), { message: `${size}: vertical scrolling must still work` }).toBeGreaterThan(0);
  }
  if (isMobile) {
    // The queue must still hand horizontal navigation to NORMAL's pager.
    await snapPlayerCarousel(page, 'now-playing', 'stage');
    await expect(page.locator('[data-now-playing-tile="stage"]')).not.toHaveAttribute('inert', '');
  }
});

/**
 * On a phone the queue is one page, and the box holding its sections fills with
 * them and then almost never scrolls. The requests lane is the one that gives
 * way and scrolls; the cards close the list at the bottom of the page, above
 * the compact dock — with the lane's air under them and no more.
 */
test('the queue fills its page, and its cards end above the compact dock', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 0) >= 1024, 'mobile-only regression');
  await restoreLongQueue(page);
  await settle(page, '[data-now-playing-tile="queue"]');

  const queue = page.locator('[data-now-playing-tile="queue"]');
  const requests = queue.locator('section[data-section="manual"] [data-section-rows]');
  await expect
    .poll(() => requests.evaluate((lane) => lane.scrollHeight - lane.clientHeight),
      { message: 'the requests must be long enough to scroll' })
    .toBeGreaterThan(0);

  await expect
    .poll(() => queue.evaluate((tile) => {
      const sections = [...tile.querySelectorAll('section[data-section]')];
      const last = sections[sections.length - 1] as HTMLElement;
      return tile.getBoundingClientRect().bottom - last.getBoundingClientRect().bottom;
    }), { message: 'the queue left a strip of empty panel under its last section' })
    .toBeLessThanOrEqual(1);

  // A trip across the pager and back.
  await snapPlayerCarousel(page, 'now-playing', 'stage');
  await snapPlayerCarousel(page, 'now-playing', 'queue');
  await settle(page, '[data-now-playing-tile="queue"]');

  // Card and pill are read in the same frame: the pill, read back on its own
  // after a trip across the pager, can be caught still travelling.
  const rests = 'the last card rests just above the pager';
  await expect
    .poll(async () => {
      const air = await page.evaluate(() => {
        const cards = [...document.querySelectorAll('[data-now-playing-tile="queue"] [data-queue-card]')];
        const pill = document.querySelector('[data-compact-dock]');
        if (!cards.length || !pill) return null;
        const bottom = Math.max(...cards.map((card) => card.getBoundingClientRect().bottom));
        return Math.round(pill.getBoundingClientRect().top - bottom);
      });
      if (air === null) return 'the queue has no cards or no pill';
      if (air < 0) return `the last card sits ${-air}px under the pager`;
      // The lane's 24px of air under its last card, and the pager's own 6px.
      if (air > 32) return `${air}px of empty panel stands above the pager`;
      return rests;
    }, { message: 'the cards must end above the pager, with their air and no more' })
    .toBe(rests);
});
