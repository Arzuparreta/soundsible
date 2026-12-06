import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Locator, type Page } from '@playwright/test';
import { mockMusicEngine, openMiniPlayer, restoreQueueSession, TRACKS } from './music-browser-fixture';
import { settle } from './settle';
import { snapPlayerCarousel } from './playerGestures';
import { showPlayerPanel } from './playerPanels';

/** Requests, the collection and similar music share one scrollport. The
 * end of the queue says what follows it and holds the Autoplay switch. */
const newest = TRACKS[319];
/** Enough requests for the queue to overflow. */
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
  await expect(context).toContainText('Tu biblioteca');
  await expect(context.locator('[data-row-detail]')).toHaveText('319 pistas');

  const end = queue.locator('[data-section="autoplay"]');
  await expect(end).toContainText('La reproducción se detiene después de Tu biblioteca');
  await expect(end.getByRole('button', { name: 'Activar Autoplay' })).toBeVisible();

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
  await page.route('**/api/discovery/music/plan', async (route) => {
    await route.fulfill({
      json: {
        v: 1,
        plan_id: 'auto-plan-1',
        intent: 'autoplay',
        items: [
          {
            id: 'auto-mix-1',
            title: 'Tema automático',
            artist: 'Fito & Fitipaldis',
            source: 'preview',
            youtube_id: 'aut11111111',
            duration: 200,
          },
        ],
      },
    });
  });
  const queue = await playFromLibrary(page);

  await queue.locator('[data-queue-card="context"] [data-row-menu]').click();
  await page.getByRole('dialog').getByRole('button', { name: 'Quitar Tu biblioteca de la cola' }).click();
  await expect(queue.locator('[data-queue-card="context"]')).toHaveCount(0);
  await expect(queue.locator('[data-player-mini-header]')).toContainText('Canción de biblioteca 320');
  await expect(queue.locator('[data-drag-row]')).toHaveCount(0);

  const end = queue.locator('[data-section="autoplay"]');
  const autoplay = end.getByRole('button', { name: /Autoplay$/ });
  await expect(end).toContainText('La reproducción se detiene después de Canción de biblioteca 320');
  await autoplay.focus();
  await expect(autoplay).toHaveAccessibleName('Activar Autoplay');
  await page.keyboard.press('Enter');
  await expect(autoplay).toHaveAccessibleName('Desactivar Autoplay');
  await expect(autoplay).toBeFocused();
  await expect(end).toContainText('Música similar después de Canción de biblioteca 320');
  await expect(end).toContainText('Tema automático');
  expect(settings).toEqual([]);

  await page.keyboard.press('Enter');
  await expect(autoplay).toHaveAccessibleName('Activar Autoplay');
  await expect(end).not.toContainText('Tema automático');
});

test('starting Radio replaces the active collection while keeping requests, and stopping Radio restores Autoplay', async ({ page, isMobile }) => {
  await page.route('**/api/discovery/music/plan', async (route) => {
    await route.fulfill({
      json: {
        v: 1,
        plan_id: 'radio-plan-1',
        intent: 'radio',
        items: [
          {
            id: 'radio-mix-1',
            title: 'Tema de radio 1',
            artist: 'Marea',
            source: 'preview',
            youtube_id: 'rad11111111',
            duration: 200,
          },
        ],
      },
    });
  });
  const queue = await restoreLongQueue(page, PLAYLIST);
  const autoplay = queue.locator('[data-section="autoplay"]');
  const requests = queue.locator('[data-section="manual"] [data-drag-row]');
  const firstRequest = await requests.first().getAttribute('data-drag-row');

  await expect(autoplay).toBeVisible();
  await expect(queue.locator('[data-queue-card="context"]')).toContainText('Viaje');

  await showPlayerPanel(page, 'stage');
  await page.locator('[data-now-playing-tile="stage"]').getByRole('button', { name: 'Más opciones' }).locator('visible=true').first().click();
  await page.getByRole('dialog').getByRole('button', { name: 'Iniciar radio', exact: true }).click();
  await showPlayerPanel(page, 'queue');

  await expect(autoplay).toHaveCount(0);
  await expect(queue.locator('[data-queue-card="context"]')).toHaveCount(0);
  await expect(requests.first()).toHaveAttribute('data-drag-row', firstRequest!);
  await expect(page.locator('[data-omni-player]')).toContainText('Canción de biblioteca 320');

  const radioSection = queue.locator('[data-section="radio"]');
  await expect(radioSection).toContainText('Radio');
  await expect(radioSection).toContainText('Basada en Canción de biblioteca 320');
  await expect(radioSection).toContainText('Tema de radio 1');
  await expect.poll(() => queue.getByRole('heading', { name: 'En cola' })
    .evaluate(heading => heading.scrollWidth - heading.clientWidth)).toBe(0);

  const audit = await new AxeBuilder({ page }).include('[data-now-playing-tile="queue"]').analyze();
  expect(audit.violations).toEqual([]);

  await radioSection.getByRole('button', { name: 'Detener radio' }).click();
  await expect(radioSection).toHaveCount(0);
  await expect(autoplay).toContainText('La reproducción se detiene después de Canción de biblioteca 230');
  await expect(autoplay.getByRole('button', { name: 'Activar Autoplay' })).toBeVisible();
  await expect(queue.locator('[data-queue-card="context"]')).toHaveCount(0);
  await queue.locator('[data-player-list-scroll]').evaluate(node => { node.scrollTop = 0; });
  await expect(requests.first()).toHaveAttribute('data-drag-row', firstRequest!);
});

test('expanding the collection keeps the player open and exposes the real queue order', async ({ page, isMobile }) => {
  const queue = await restoreLongQueue(page, PLAYLIST);
  const card = queue.locator('[data-queue-card="context"]');
  const expand = card.locator('[data-row-disclosure]');
  await expand.click({ position: { x: 24, y: 24 } });
  await expect(expand).toHaveAttribute('aria-expanded', 'true');
  await expect(page.locator('[data-player-surface-open]')).toHaveCount(1);
  const songs = queue.locator('[data-card-songs]');
  await expect(songs.locator('[data-drag-row]')).toHaveCount(5);
  const menu = card.locator('[data-row-menu]');
  const left = await expand.boundingBox(); const right = await menu.boundingBox();
  expect(left!.x + left!.width).toBeLessThanOrEqual(right!.x);
  await menu.click();
  await expect(page.getByRole('dialog').getByRole('button', { name: 'Abrir Viaje' })).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(expand).toHaveAttribute('aria-expanded', 'true');
  const rows = songs.locator('[data-drag-row]');
  if (!isMobile) {
    const first = await rows.first().getAttribute('data-drag-row');
    await rows.nth(2).evaluate(node => node.scrollIntoView({ block: 'center' }));
    await dragBelow(rows.first(), rows.nth(2));
    await expect(rows.nth(2)).toHaveAttribute('data-drag-row', first!);
    await expect(expand).toHaveAttribute('aria-expanded', 'true');
  }
  const violations = await new AxeBuilder({ page }).include('[data-now-playing-tile="queue"]').analyze();
  expect(violations.violations).toEqual([]);
  await songs.getByRole('button', { name: /Canción de biblioteca [1-5].*Artista/ }).first().click();
  await expect(page.locator('[data-omni-player]')).toContainText(/Canción de biblioteca [1-5]/);
  await expect(queue.locator('[data-card-songs]')).toBeVisible();
  await expand.click();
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
  const expand = queue.locator('[data-row-disclosure]');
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
    await queue.locator('[data-row-disclosure]').click({ position: { x: 24, y: 24 } });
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
    await expect(queue.locator('[data-row-disclosure]')).toHaveAttribute('aria-expanded', 'true');
  });
}

test('the queue follows playback order in one scrollport', async ({ page }) => {
  const queue = await restoreLongQueue(page, PLAYLIST);
  const scrollport = queue.locator('[data-player-list-scroll]');
  const lastRequest = queue.locator('[data-section="manual"] [data-drag-row]').filter({ hasText: 'Canción de biblioteca 230' });
  const collection = queue.locator('[data-queue-card="context"]');
  await expect(collection).not.toBeInViewport();

  await scrollport.evaluate(node => { node.scrollTop = node.scrollHeight; });
  await expect(lastRequest).toBeInViewport();
  await expect(collection).toBeInViewport();
  await expect(queue.locator('[data-section="autoplay"]')).toBeInViewport();
  const last = (await lastRequest.boundingBox())!;
  const source = (await collection.boundingBox())!;
  expect(last.y + last.height).toBeLessThanOrEqual(source.y);
  const dock = await page.locator('[data-compact-dock]').boundingBox();
  if (dock) expect(source.y + source.height).toBeLessThan(dock.y);

  await collection.locator('[data-row-disclosure]').click();
  await scrollport.evaluate(node => { node.scrollTop = node.scrollHeight; });
  await expect(queue.locator('[data-card-songs] [data-drag-row]').last()).toBeInViewport();
  await scrollport.evaluate(node => { node.scrollTop = 0; });
  await expect(queue.locator('[data-section="manual"] [data-drag-row]').first()).toBeInViewport();

  const clear = queue.getByRole('button', { name: 'Vaciar peticiones' });
  await clear.press('Enter');
  await expect(queue.locator('[data-section="manual"]')).toHaveCount(0);
  await expect(queue.getByRole('heading', { name: 'En cola' })).toBeFocused();
  await expect(collection).toBeInViewport();
});

test('the queue scrolls vertically without sideways drift at every interface size', async ({ page, isMobile }) => {
  const queue = await restoreLongQueue(page, PLAYLIST);
  const scrollport = queue.locator('[data-player-list-scroll]');
  await queue.locator('[data-row-disclosure]').click();

  for (const size of ['compact', 'normal', 'large']) {
    await page.evaluate(size => { document.documentElement.dataset.interfaceSize = size; }, size);
    await settle(page, '[data-now-playing-tile="queue"]');
    await expect.poll(() => scrollport.evaluate(node => node.scrollWidth - node.clientWidth)).toBe(0);
    expect(await scrollport.evaluate(node => { node.scrollLeft = 100; return node.scrollLeft; })).toBe(0);
    await expect.poll(() => scrollport.evaluate(node => {
      node.scrollTop = node.scrollHeight;
      return node.scrollTop;
    })).toBeGreaterThan(0);
  }
  if (isMobile) {
    await snapPlayerCarousel(page, 'now-playing', 'stage');
    await expect(page.locator('[data-now-playing-tile="stage"]')).not.toHaveAttribute('inert', '');
  }
});
