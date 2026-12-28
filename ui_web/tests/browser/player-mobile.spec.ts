import { snapCarousel, snapPlayerCarousel, holdCarousel, releaseCarousel, holdForMenu } from './playerGestures';
import { expect, test, type Page } from '@playwright/test';
import { settle } from './settle';
import AxeBuilder from '@axe-core/playwright';
import { fixtureStream } from './music-browser-fixture';
import { fullScreenPlayer } from './playerPanels';

const TRACKS = [
  {
    id: 'track-1',
    title: 'Una canción con un título deliberadamente largo para probar límites',
    artist: 'Artista con nombre especialmente largo',
    duration: 245,
    cover: 'data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22600%22 height=%22600%22%3E%3Crect width=%22600%22 height=%22600%22 fill=%22%23d46a10%22/%3E%3Ccircle cx=%22300%22 cy=%22300%22 r=%22180%22 fill=%22%23222%22/%3E%3C/svg%3E',
  },
  { id: 'track-2', title: 'Luz de verano', artist: 'Mar Abierta', duration: 198 },
  { id: 'track-3', title: 'Horizonte', artist: 'La Estación', duration: 221 },
];

async function mockEngine(page: Page) {
  await page.routeWebSocket('**/socket.io/**', (socket) => socket.close());
  await page.route('**/socket.io/**', (route) => route.abort());
  await page.route('**/api/**', async (route) => {
    const path = new URL(route.request().url()).pathname;
    let body: unknown = {};
    if (path === '/api/auth/state') {
      body = {
        requires_login: true,
        user: { id: 'qa-user', username: 'qa', display_name: 'QA', role: 'admin', has_password: true },
      };
    } else if (path === '/api/library') {
      body = { tracks: TRACKS, playlists: {}, settings: {}, podcast_subscriptions: [] };
    } else if (path === '/api/library/favourites') {
      body = [];
    } else if (path === '/api/downloader/queue') {
      body = { queue: [], is_processing: false, logs: [] };
    } else if (path === '/api/discovery/settings') {
      body = { learning_enabled: true, autoplay_enabled: false };
    } else if (path === '/api/downloader/config') {
      body = { quality: 'high', auto_update_ytdlp: false };
    } else if (path === '/api/discovery/music/feed') {
      body = { sections: [] };
    } else if (path === '/api/discovery/music/plan' || path === '/api/discovery/music/dj-plan') {
      body = { tracks: TRACKS.slice(1), items: TRACKS.slice(1), plan: {}, transitions: [] };
    } else if (path === '/api/devices' || path === '/api/paired-devices' || path === '/api/pairing/sessions') {
      body = { devices: [], sessions: [] };
    }
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
  });
  // Keep playback on its fixture song instead of decoding the API fallback's
  // JSON as audio, failing it and moving the transport beneath gesture tests.
  await fixtureStream(page);
  await page.addInitScript(() => {
    localStorage.clear();
    localStorage.setItem('lang', 'es');
    localStorage.setItem('soundsible:interface-size', 'normal');
  });
}

async function openNowPlaying(page: Page) {
  await page.goto('/player/#/songs');
  await page.getByRole('button', { name: /Reproducir Una canción/ }).click();
  await page.getByRole('button', { name: /Una canción con un título/ }).last().click();
  const surface = page.locator('[data-player-surface-open]');
  await expect(surface).toBeVisible();
  await surface.evaluate(async (element) => {
    await Promise.all(element.getAnimations().map((animation) => animation.finished.catch(() => undefined)));
  });
}

async function swipeSurfaceDown(page: Page, targetSelector: string, offsets = [150]) {
  await page.locator(targetSelector).evaluate((target, moves) => {
    const dispatch = (
      type: 'touchstart' | 'touchmove' | 'touchend',
      x: number,
      y: number,
    ) => {
      const touch = {
        identifier: 7,
        target,
        clientX: x,
        clientY: y,
        pageX: x,
        pageY: y,
        screenX: x,
        screenY: y,
      };
      const touchList = (items: Array<typeof touch>) => Object.assign(items, {
        item: (index: number) => items[index] ?? null,
      });
      const event = new Event(type, { bubbles: true, cancelable: true });
      Object.defineProperties(event, {
        touches: { value: touchList(type === 'touchend' ? [] : [touch]) },
        targetTouches: { value: touchList(type === 'touchend' ? [] : [touch]) },
        changedTouches: { value: touchList([touch]) },
      });
      target.dispatchEvent(event);
    };
    dispatch('touchstart', 180, 180);
    for (const offset of moves) dispatch('touchmove', 180, 180 + offset);
    dispatch('touchend', 180, 180 + moves.at(-1)!);
  }, offsets);
}

test.beforeEach(async ({ page }) => {
  await mockEngine(page);
});

test('Now Playing keeps the visible card interactive after a lateral round trip', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  await openNowPlaying(page);
  const carousel = page.locator('[data-now-playing-carousel]');
  const stage = page.locator('[data-now-playing-tile="stage"]');

  {
    const side = page.locator('[data-now-playing-tile="queue"]');
    await holdCarousel(page, '[data-now-playing-carousel]');
    await snapCarousel(page, 'queue');

    // During native movement the tile that received the gesture remains the
    // only interactive one. It is never made inert underneath the finger.
    await expect(stage).not.toHaveAttribute('inert', '');
    await releaseCarousel(page, '[data-now-playing-carousel]');
    await expect(side).not.toHaveAttribute('inert', '');
    await expect(stage).toHaveAttribute('inert', '');

    await holdCarousel(page, '[data-now-playing-carousel]');
    await snapCarousel(page, 'stage');
    await expect(side).not.toHaveAttribute('inert', '');
    await releaseCarousel(page, '[data-now-playing-carousel]');
    await expect(stage).not.toHaveAttribute('inert', '');
    await expect(side).toHaveAttribute('inert', '');

    const transport = stage.getByRole('button', { name: /Reintentar|Pausa|Reproducir/ }).first();
    await transport.evaluate((element) => {
      (window as typeof window & { __playerTapCount?: number }).__playerTapCount = 0;
      element.addEventListener('click', () => {
        const target = window as typeof window & { __playerTapCount?: number };
        target.__playerTapCount = (target.__playerTapCount ?? 0) + 1;
      }, { once: true });
    });
    await expect.poll(() => transport.evaluate((element) => {
      const rect = element.getBoundingClientRect();
      const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2);
      return hit === element || element.contains(hit);
    })).toBe(true);
    const transportBox = await transport.boundingBox();
    expect(transportBox).not.toBeNull();
    await page.touchscreen.tap(
      transportBox!.x + transportBox!.width / 2,
      transportBox!.y + transportBox!.height / 2,
    );
    await expect.poll(() => page.evaluate(
      () => (window as typeof window & { __playerTapCount?: number }).__playerTapCount,
    )).toBe(1);
  }
});

test('DJ reuses the compact workspace, pager and touch lifecycle', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  await openNowPlaying(page);
  const nowPlayingStage = await page.locator('[data-now-playing-tile="stage"]').boundingBox();
  expect(nowPlayingStage).not.toBeNull();
  const nowPlayingCover = await page.locator('[data-now-playing-cover-slot]').boundingBox();
  const nowPlayingTransport = await page.locator('[data-player-stage-mode="now-playing"]')
    .getByRole('button', { name: /Reintentar|Pausa|Reproducir/ })
    .first()
    .boundingBox();
  expect(nowPlayingCover).not.toBeNull();
  expect(nowPlayingTransport).not.toBeNull();

  await page.getByRole('tab', { name: 'DJ' }).click();
  const surface = page.locator('[data-player-stage]');
  const carousel = page.locator('[data-auto-carousel]');
  const autoStage = page.locator('[data-auto-tile="stage"]');
  await expect(autoStage).toBeVisible();
  const autoStageBox = await autoStage.boundingBox();
  expect(autoStageBox).not.toBeNull();
  expect(Math.abs(autoStageBox!.x - nowPlayingStage!.x)).toBeLessThanOrEqual(1);
  expect(Math.abs(autoStageBox!.y - nowPlayingStage!.y)).toBeLessThanOrEqual(1);
  expect(Math.abs(autoStageBox!.width - nowPlayingStage!.width)).toBeLessThanOrEqual(1);
  expect(Math.abs(autoStageBox!.height - nowPlayingStage!.height)).toBeLessThanOrEqual(1);
  const autoCover = await page.locator('[data-auto-cover-slot]').boundingBox();
  const autoTransport = await page.locator('[data-player-stage-mode="auto"]')
    .getByRole('button', { name: /Reintentar|Pausa|Reproducir/ })
    .first()
    .boundingBox();
  expect(autoCover).not.toBeNull();
  expect(autoTransport).not.toBeNull();
  expect(Math.abs(autoCover!.x - nowPlayingCover!.x)).toBeLessThanOrEqual(1);
  expect(Math.abs(autoCover!.y - nowPlayingCover!.y)).toBeLessThanOrEqual(1);
  expect(Math.abs(autoTransport!.x - nowPlayingTransport!.x)).toBeLessThanOrEqual(1);
  expect(Math.abs(autoTransport!.y - nowPlayingTransport!.y)).toBeLessThanOrEqual(1);

  const containment = await surface.evaluate((element) => ({
    scrollLeft: element.scrollLeft,
    scrollTop: element.scrollTop,
    overflow: getComputedStyle(element).overflow,
  }));
  expect(containment.scrollLeft).toBe(0);
  expect(containment.scrollTop).toBe(0);
  expect(containment.overflow).toBe('clip');

  {
    const side = page.locator('[data-auto-tile="route"]');
    await holdCarousel(page, '[data-auto-carousel]');
    await snapPlayerCarousel(page, 'auto', 'route');
    await expect(autoStage).not.toHaveAttribute('inert', '');
    await releaseCarousel(page, '[data-auto-carousel]');
    await expect(side).not.toHaveAttribute('inert', '');
    await expect(autoStage).toHaveAttribute('inert', '');
    await expect(side.getByRole('heading', { name: 'Ruta preparada' })).toBeVisible();

    await holdCarousel(page, '[data-auto-carousel]');
    await snapPlayerCarousel(page, 'auto', 'stage');
    await expect(side).not.toHaveAttribute('inert', '');
    await releaseCarousel(page, '[data-auto-carousel]');
    await expect(autoStage).not.toHaveAttribute('inert', '');
    await expect(side).toHaveAttribute('inert', '');
  }

  await expect(carousel).toBeVisible();
  const accessibility = await new AxeBuilder({ page }).include('[data-player-surface-open]').analyze();
  expect(accessibility.violations).toEqual([]);

  await swipeSurfaceDown(page, '[data-auto-tile="stage"]');
  await expect(surface).not.toHaveAttribute('data-player-surface-open');
});

test.describe('player drag return', () => {
  test.use({ reducedMotion: 'no-preference' });

  test('keeps the app painted until a short drag settles back in place', async ({ page, isMobile }) => {
    test.skip(!isMobile, 'the phone player covers the app');
    await openNowPlaying(page);
    const surface = page.locator('[data-player-surface-open]');
    const app = page.locator('#app');
    await expect(app).toBeHidden();

    // Pause on the first frame of the return so the assertion does not depend
    // on how much of the animation elapses between Playwright calls.
    await surface.evaluate((panel) => {
      const animate = panel.animate.bind(panel);
      panel.animate = (...args) => {
        const animation = animate(...args);
        animation.pause();
        animation.currentTime = 0;
        return animation;
      };
    });
    await swipeSurfaceDown(page, '[data-now-playing-tile="stage"]', [20]);
    await expect(surface).toHaveAttribute('data-swiping', '');
    await expect(app).toBeVisible();
    expect((await surface.boundingBox())!.y).toBeCloseTo(20, 0);

    const halfway = await surface.evaluate((panel) => {
      const [motion] = panel.getAnimations();
      motion.currentTime = Number(motion.effect!.getTiming().duration) / 2;
      return panel.getBoundingClientRect().y;
    });
    expect(halfway).toBeGreaterThan(0);
    expect(halfway).toBeLessThan(20);

    // A second pull can catch the player at the in-between position.
    await swipeSurfaceDown(page, '[data-now-playing-tile="stage"]', [20]);
    await expect(app).toBeVisible();
    expect((await surface.boundingBox())!.y).toBeCloseTo(halfway + 20, 0);

    await surface.evaluate((panel) => panel.getAnimations()[0].play());
    await expect(surface).not.toHaveAttribute('data-swiping', '');
    await expect(app).toBeHidden();
    expect((await surface.boundingBox())!.y).toBeCloseTo(0, 0);

    // Returning the finger to the origin needs no animation and leaves the
    // app covered in the same step as the release.
    await swipeSurfaceDown(page, '[data-now-playing-tile="stage"]', [20, 0]);
    await expect(surface).not.toHaveAttribute('data-swiping', '');
    await expect(app).toBeHidden();
    expect(await surface.evaluate((panel) => panel.getAnimations().length)).toBe(0);
  });

  test('a drag can take over while the player is still entering', async ({ page, isMobile }) => {
    test.skip(!isMobile, 'uses the phone player');
    await page.goto('/player/#/songs');
    await page.getByRole('button', { name: /Reproducir Una canción/ }).click();
    const surface = page.locator('[data-player-stage]');
    await expect(surface).toBeAttached();
    const before = await page.locator('[data-omni-player] button[aria-label^="NORMAL:"]').evaluate((button) => {
      button.click();
      const panel = document.querySelector<HTMLElement>('[data-player-stage]')!;
      const [entrance] = panel.getAnimations();
      entrance.pause();
      entrance.currentTime = Number(entrance.effect!.getTiming().duration) / 3;
      const animate = panel.animate.bind(panel);
      panel.animate = (...args) => {
        const motion = animate(...args);
        motion.pause();
        motion.currentTime = 0;
        return motion;
      };
      return panel.getBoundingClientRect().y;
    });
    expect(before).toBeGreaterThan(0);

    await swipeSurfaceDown(page, '[data-now-playing-tile="stage"]', [20]);
    await expect(surface).toHaveAttribute('data-swiping', '');
    expect((await surface.boundingBox())!.y).toBeCloseTo(before + 20, 0);
    await expect(page.locator('#app')).toBeVisible();

    await surface.evaluate((panel) => panel.getAnimations()[0].play());
    await expect(surface).not.toHaveAttribute('data-surface-animating', '');
    await expect(surface).not.toHaveAttribute('data-swiping', '');
    await expect(page.locator('#app')).toBeHidden();
  });
});

test('the compact mini-player overlays DJ state without taking title width', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  await page.setViewportSize({ width: 320, height: 568 });
  await page.goto('/player/#/songs');
  await page.getByRole('button', { name: /Reproducir Una canción/ }).click();

  const mini = page.locator('[data-omni-player]');
  const cover = mini.locator('[data-omni-cover]');
  const meta = mini.locator('[data-omni-meta]');
  await expect(mini.getByRole('button', { name: /NORMAL: Una canción/ })).toBeVisible();
  await expect(mini.locator('[data-omni-mode-badge]')).toHaveCount(0);
  const normalMeta = await meta.boundingBox();
  expect(normalMeta).not.toBeNull();
  expect(normalMeta!.width, 'the long title keeps the width recovered from the old mode control')
    .toBeGreaterThanOrEqual(100);

  await mini.getByRole('button', { name: /NORMAL: Una canción/ }).click();
  await page.getByRole('tab', { name: 'DJ' }).click();
  await page.getByRole('button', { name: 'Cerrar' }).click();

  const badge = mini.locator('[data-omni-mode-badge]');
  await expect(mini.getByRole('button', { name: /DJ: Una canción/ })).toBeVisible();
  await expect(badge).toHaveText('DJ');
  const [coverBox, badgeBox, djMeta] = await Promise.all([
    cover.boundingBox(), badge.boundingBox(), meta.boundingBox(),
  ]);
  expect(coverBox).not.toBeNull();
  expect(badgeBox).not.toBeNull();
  expect(djMeta).not.toBeNull();
  expect(badgeBox!.x).toBeGreaterThanOrEqual(coverBox!.x);
  expect(badgeBox!.y).toBeGreaterThanOrEqual(coverBox!.y);
  expect(badgeBox!.x + badgeBox!.width).toBeLessThanOrEqual(coverBox!.x + coverBox!.width);
  expect(badgeBox!.y + badgeBox!.height).toBeLessThanOrEqual(coverBox!.y + coverBox!.height);
  expect(Math.abs(djMeta!.width - normalMeta!.width), 'the DJ badge must not consume flex width')
    .toBeLessThanOrEqual(1);
  // Closing the sheet hands the mini-player back with an entrance to run, and
  // an audit taken inside it reads the badge through a fading ancestor: dark
  // text on a half-drawn orange, 4.2:1 where the settled colours are 7:1. The
  // wait is page-wide on purpose — what fades is the shell above the player,
  // so scoping to the player itself watches the wrong subtree.
  await settle(page);
  const accessibility = await new AxeBuilder({ page }).include('[data-omni-player]').analyze();
  expect(accessibility.violations).toEqual([]);
});

/* The route panel is 280px of a phone. Every badge on a row — which session it
 * came from, that it is cued, that it was placed by hand — was the same answer
 * as the row above it, and between them and a 44px ⋯ there was no width left
 * for the artist's name. The row is the song now: number, artwork, title,
 * artist. The menu it still has answers a hold. */
test('a route row exposes its menu and still answers a hold', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  await openNowPlaying(page);
  await page.getByRole('tab', { name: 'DJ' }).click();

  const route = page.locator('[data-auto-tile="route"]');
  await holdCarousel(page, '[data-auto-carousel]');
  await snapPlayerCarousel(page, 'auto', 'route');
  await releaseCarousel(page, '[data-auto-carousel]');
  await expect(route).not.toHaveAttribute('inert', '');

  await pickForRoute(page, 'Luz de verano');
  await expect(route).not.toHaveAttribute('inert', '');

  const row = route.locator('[data-music-list-row]').first();
  await expect(row).toBeVisible();
  await expect(row.locator('[data-row-menu]')).toBeVisible();
  // Number, then the artist, and nothing appended to either.
  await expect(row.locator('[data-row-detail]')).toHaveText(/^\d+ · \S/);

  const clipped = await route.locator('[data-music-list-row] [data-row-detail]').evaluateAll(
    (nodes) => nodes.filter((node) => node.scrollWidth > node.clientWidth + 1).map((node) => node.textContent),
  );
  expect(clipped, 'the artist must fit now that nothing is queuing beside it').toEqual([]);

  await holdForMenu(page, row);
  await expect(page.getByRole('dialog')).toBeVisible();
  await expect(page.getByRole('dialog').getByRole('button', { name: 'Quitar de la ruta' })).toBeVisible();
});

/** "Añadir" asks for a song: the sheet steps aside for the library, and the
 * song played there lands at the end of the route instead of playing. */
async function pickForRoute(page: Page, title: string) {
  await page.locator('[data-auto-tile="route"]').getByRole('button', { name: 'Añadir', exact: true }).click();
  await expect(page.locator('[data-dj-errand]')).toBeVisible();
  await expect(page.locator('[data-player-surface-open]')).toHaveCount(0);
  await page.getByRole('button', { name: new RegExp(`^Reproducir ${title}`) }).first().click();
  await expect(page.locator('[data-dj-errand]')).toHaveCount(0);
  await expect(page.locator('[data-player-surface-open]')).toBeVisible();
}

async function openRouteForRowChecks(page: Page, withRequests = false) {
  await page.goto('/player/#/songs');
  await expect(page.getByRole('button', { name: /Reproducir Una canción/ })).toBeVisible();
  // Arrange the real DJ store; mode-tab and playback gestures have their own
  // cases. This leaves the budget for insertion or movement, respectively.
  await page.evaluate(async (requests) => {
    const modulePath = '/player/src/stores/index.ts';
    const { actions, state } = await import(/* @vite-ignore */ modulePath);
    const source = state.library.find((track: { id: string }) => track.id === 'track-1')!;
    actions.playFrom([source], 0);
    actions.enterAutoMode({ source, deferPlanning: true });
    if (requests) {
      await actions.placeAutoTrack(state.library.find((track: { id: string }) => track.id === 'track-2')!);
      await actions.placeAutoTrack(state.library.find((track: { id: string }) => track.id === 'track-3')!);
    }
  }, withRequests);
  await expect(page.locator('[data-player-surface-open]')).toBeVisible();
  const route = page.locator('[data-auto-tile="route"]');
  await holdCarousel(page, '[data-auto-carousel]');
  await snapPlayerCarousel(page, 'auto', 'route');
  await releaseCarousel(page, '[data-auto-carousel]');
  await expect(route).not.toHaveAttribute('inert', '');
  return route;
}

for (const title of ['Luz de verano', 'Horizonte']) {
  test(`mobile route requests picked in the app return with contextual insertion targets: ${title}`, async ({ page }) => {
    test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
    const route = await openRouteForRowChecks(page);
    await pickForRoute(page, title);
    await expect(route).not.toHaveAttribute('inert', '');
    const insertionTargets = route.locator('button[aria-label^="Insertar una canción antes de"]');
    await expect(insertionTargets).toHaveCount(1);
    await expect(insertionTargets.first()).toBeHidden();
    await expect(route).toContainText(title);
  });
}

test('mobile route insertion targets stay contextual and aligned', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  const route = await openRouteForRowChecks(page, true);
  const insertionTargets = route.locator('button[aria-label^="Insertar una canción antes de"]');
  await expect(insertionTargets).toHaveCount(2);
  await expect(insertionTargets.first()).toBeHidden();
  await expect(insertionTargets.last()).toBeHidden();
  const carriedRow = route.locator('[data-drag-row][draggable="true"]').first();
  await holdForMenu(page, carriedRow);
  await page.getByRole('dialog').getByRole('button', { name: 'Mover', exact: true }).click();
  await expect(insertionTargets.first()).toHaveAttribute('data-placement-active', '');
  await expect(insertionTargets.first()).toBeVisible();
  await expect(insertionTargets.last()).toBeVisible();
  const targetGeometry = await insertionTargets.evaluateAll((targets) => targets.map((target) => {
    const box = target.getBoundingClientRect();
    const previous = target.previousElementSibling?.getBoundingClientRect();
    const following = target.nextElementSibling?.getBoundingClientRect();
    const marker = target.querySelector('span')?.getBoundingClientRect();
    return {
      height: box.height,
      clearsPrevious: !previous || box.top >= previous.bottom,
      clearsFollowing: !following || box.bottom <= following.top,
      markerOffset: marker ? Math.abs((marker.top + marker.height / 2) - (box.top + box.height / 2)) : 99,
    };
  }));
  expect(new Set(targetGeometry.map((target) => target.height)).size).toBe(1);
  expect(targetGeometry.every((target) => target.clearsPrevious && target.clearsFollowing)).toBe(true);
  expect(targetGeometry.every((target) => target.markerOffset <= 1)).toBe(true);
});

test('the shared mode pill and DJ workspace stay contained in compact viewports', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  test.setTimeout(90_000);
  const viewports = [
    { width: 320, height: 568 },
    { width: 390, height: 844 },
    { width: 844, height: 390 },
  ];

  // Each viewport is entered by navigating, never by resizing the open surface
  // underneath itself. Reflowing a live Now Playing on WebKit's mobile
  // emulation — `isMobile`, three device pixels per CSS pixel — killed the web
  // process mid-`page.evaluate`, which surfaces as "Target page, context or
  // browser has been closed" and took `main` red. The desktop matrix in
  // interface-scale.spec.ts walks the same shape of loop and has never crashed
  // because it re-navigates for every size; this now does the same. The
  // assertions below are unchanged: what is being proven is still that the pill
  // and the workspace stay inside each compact viewport, in both modes.
  for (const viewport of viewports) {
    await page.setViewportSize(viewport);
    // `openNowPlaying` navigates to `/player/#/`, and going there from
    // `/player/#/` is a fragment change, not a load: the surface would still be
    // open and the library button underneath it unreachable. Blanking the page
    // first makes every iteration a real document load.
    await page.goto('about:blank');
    await openNowPlaying(page);

    for (const mode of ['now-playing', 'auto'] as const) {
      if (mode === 'auto') await page.getByRole('tab', { name: 'DJ' }).click();
      else await page.getByRole('tab', { name: 'NORMAL' }).click();

      // Switching modes slides the pill's marker, and the centring assertion
      // below allows one pixel. Measuring mid-transition is measuring where the
      // pill was passing through, not where it comes to rest.
      await settle(page);

      const pill = page.getByRole('tablist');
      const close = page.getByRole('button', { name: 'Cerrar' });
      const pillBox = await pill.boundingBox();
      const closeBox = await close.boundingBox();
      expect(pillBox).not.toBeNull();
      expect(closeBox).not.toBeNull();
      expect(pillBox!.x, `${mode} pill left at ${viewport.width}x${viewport.height}`).toBeGreaterThanOrEqual(0);
      expect(pillBox!.x + pillBox!.width, `${mode} pill right at ${viewport.width}x${viewport.height}`)
        .toBeLessThanOrEqual(viewport.width);
      expect(Math.abs(pillBox!.x + pillBox!.width / 2 - viewport.width / 2), `${mode} pill centering`)
        .toBeLessThanOrEqual(1);
      expect(pillBox!.x + pillBox!.width, `${mode} pill must not overlap close`)
        .toBeLessThanOrEqual(closeBox!.x);

      const workspace = page.locator(`[data-player-workspace="${mode}"]`);
      await expect(workspace).toBeVisible();
      const box = await workspace.boundingBox();
      expect(box).not.toBeNull();
      expect(box!.x, `${mode} left at ${viewport.width}x${viewport.height}`).toBeGreaterThanOrEqual(-1);
      expect(box!.y, `${mode} top at ${viewport.width}x${viewport.height}`).toBeGreaterThanOrEqual(-1);
      expect(box!.x + box!.width, `${mode} right at ${viewport.width}x${viewport.height}`)
        .toBeLessThanOrEqual(viewport.width + 1);
      expect(box!.y + box!.height, `${mode} bottom at ${viewport.width}x${viewport.height}`)
        .toBeLessThanOrEqual(viewport.height + 1);
    }
  }
});

test('NORMAL and DJ share centered desktop Stage geometry through scale reflows', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) <= 1023, 'desktop player regression');
  // The stage beside its list is the full-screen player's.
  await fullScreenPlayer(page);
  await page.addInitScript(() => {
    localStorage.setItem('soundsible:interface-size', 'large');
  });
  await page.setViewportSize({ width: 1138, height: 640 });
  await openNowPlaying(page);
  await expect(page.locator('html')).toHaveAttribute('data-interface-size', 'large');

  const geometry = async (mode: 'now-playing' | 'auto') =>
    page.locator(`[data-player-stage-mode="${mode}"]`).evaluate((stage, stageMode) => {
      const box = (element: Element) => {
        const rect = element.getBoundingClientRect();
        return {
          x: rect.x,
          y: rect.y,
          width: rect.width,
          height: rect.height,
          bottom: rect.bottom,
          centerX: rect.x + rect.width / 2,
          centerY: rect.y + rect.height / 2,
        };
      };
      const transport = stage.querySelector<HTMLButtonElement>(
        'button[aria-label="Reintentar"], button[aria-label="Pausar"], button[aria-label="Reproducir"]',
      );
      const tile = stage.closest('[data-player-tile]');
      const cover = stage.querySelector('[data-player-cover-slot]');
      const coverArt = cover?.firstElementChild;
      if (!tile || !cover || !coverArt || !transport) throw new Error(`Incomplete ${stageMode} Stage`);
      return {
        body: box(stage),
        tile: box(tile),
        cover: box(cover),
        coverArt: box(coverArt),
        transport: box(transport),
        emptyPresentationElements:
          stage.querySelectorAll(':scope > div[aria-hidden="true"]:empty').length,
      };
    }, mode);

  for (const configuration of [
    { viewport: { width: 1366, height: 768 }, interfaceSize: 'normal' },
    { viewport: { width: 1138, height: 640 }, interfaceSize: 'large' },
    { viewport: { width: 1600, height: 900 }, interfaceSize: 'large' },
  ]) {
    const { viewport, interfaceSize } = configuration;
    await page.setViewportSize(viewport);
    await page.evaluate((size) => {
      document.documentElement.dataset.interfaceSize = size;
      localStorage.setItem('soundsible:interface-size', size);
    }, interfaceSize);
    await expect(page.locator('html')).toHaveAttribute('data-interface-size', interfaceSize);
    await page.evaluate(() => new Promise<void>((resolve) => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
    }));

    await page.getByRole('tab', { name: 'NORMAL' }).click();
    const nowPlaying = await geometry('now-playing');
    await page.getByRole('tab', { name: 'DJ' }).click();
    await expect(page.locator('[data-player-stage-mode="auto"]')).toBeVisible();
    const auto = await geometry('auto');

    expect(nowPlaying.emptyPresentationElements, `${viewport.width}x${viewport.height} separator`).toBe(0);
    expect(auto.emptyPresentationElements, `${viewport.width}x${viewport.height} Auto separator`).toBe(0);
    expect(nowPlaying.body.bottom).toBeLessThanOrEqual(nowPlaying.tile.bottom + 1);
    expect(auto.body.bottom).toBeLessThanOrEqual(auto.tile.bottom + 1);
    // Centred in its own tile: the full-screen stage sits beside its list.
    expect(Math.abs(nowPlaying.body.centerX - nowPlaying.tile.centerX)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.body.centerX - auto.tile.centerX)).toBeLessThanOrEqual(1);
    expect(Math.abs(nowPlaying.cover.width - nowPlaying.cover.height)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.cover.width - auto.cover.height)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.cover.centerX - nowPlaying.cover.centerX)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.cover.centerY - nowPlaying.cover.centerY)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.coverArt.width - nowPlaying.coverArt.width)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.coverArt.height - nowPlaying.coverArt.height)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.transport.centerX - nowPlaying.transport.centerX)).toBeLessThanOrEqual(1);
    expect(Math.abs(auto.transport.centerY - nowPlaying.transport.centerY)).toBeLessThanOrEqual(1);
  }
});


test('left swipe dismisses the mobile deck and another song restores it', async ({ page, context, browserName }) => {
  test.skip(browserName !== 'chromium' || (page.viewportSize()?.width ?? 1024) > 1023, 'real Chromium touch input');
  const samples = 8000 * 180;
  const wav = Buffer.alloc(44 + samples * 2);
  wav.write('RIFF', 0); wav.writeUInt32LE(wav.length - 8, 4); wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(8000, 24); wav.writeUInt32LE(16000, 28); wav.writeUInt16LE(2, 32);
  wav.writeUInt16LE(16, 34); wav.write('data', 36); wav.writeUInt32LE(samples * 2, 40);
  await page.route('**/api/static/stream/**', (route) => route.fulfill({ contentType: 'audio/wav', body: wav }));
  await page.goto('/player/#/songs');
  const bar = page.locator('[data-omni-player]');
  await expect(bar).toBeHidden();
  await page.getByRole('button', { name: /Reproducir Una canción/ }).click();
  await expect(bar).toBeVisible();
  const box = (await bar.boundingBox())!;
  const client = await context.newCDPSession(page);
  const x = box.x + box.width * 0.65;
  const y = box.y + box.height * 0.5;
  await client.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] });
  for (let step = 1; step <= 6; step++) {
    await client.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: x - step * 20, y }] });
  }
  await client.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  await expect(bar).toBeHidden();
  await expect(page.locator('[data-player-surface-open]')).toHaveCount(0);
  await page.getByRole('button', { name: /Reproducir Luz de verano/ }).click();
  await expect(bar).toBeVisible();
  await expect(bar).toContainText('Luz de verano');
});


test('desktop keeps its deck visible and ignores touch swipes', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 0) < 1024, 'desktop transport');
  await page.goto('/player/#/songs');
  const bar = page.locator('[data-omni-player]');
  await expect(bar).toBeVisible();
  await page.getByRole('button', { name: /Reproducir Una canción/ }).click();
  for (const [type, x] of [['pointerdown', 280], ['pointermove', 140], ['pointerup', 140]] as const) {
    await bar.dispatchEvent(type, { pointerId: 1, pointerType: 'touch', isPrimary: true, clientX: x, clientY: 30 });
  }
  await expect(bar).toBeVisible();
  await expect(bar).toContainText('Una canción');
});

test('compact lyrics keyboard exit keeps focus inside the phone sheet and does not close the player', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  await openNowPlaying(page);
  const surface = page.locator('[data-player-surface-open]');
  const lyricsToggle = surface.locator('[data-compact-lyrics-toggle]');
  await lyricsToggle.focus();
  await lyricsToggle.press('Enter');
  const compactLyrics = surface.locator('[data-compact-lyrics]');
  await expect(compactLyrics).toBeVisible();

  const backButton = compactLyrics.locator('[data-player-mini-header] button').first();
  await backButton.focus();
  await backButton.press('Enter');
  await expect(compactLyrics).toHaveCount(0);
  await expect(surface).toBeVisible();
  await expect(lyricsToggle).toBeFocused();

  await lyricsToggle.press('Enter');
  await expect(compactLyrics).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(compactLyrics).toHaveCount(0);
  await expect(surface).toBeVisible();
  await expect(lyricsToggle).toBeFocused();
});

test('the compact dock fits cleanly at 320px large size in French without utility overlap', async ({ page }) => {
  test.skip((page.viewportSize()?.width ?? 1024) > 1023, 'compact player regression');
  await page.addInitScript(() => {
    localStorage.setItem('lang', 'fr');
    localStorage.setItem('soundsible:interface-size', 'large');
  });
  await page.setViewportSize({ width: 320, height: 568 });
  await page.goto('/player/#/songs');
  await page.getByRole('button', { name: /Una canción con un título/ }).first().click();
  await page.getByRole('button', { name: /Una canción con un título/ }).last().click();
  const surface = page.locator('[data-player-surface-open]');
  await expect(surface).toBeVisible();
  const dock = surface.locator('[data-compact-dock]');
  await expect(dock).toBeVisible();
  const geometry = await dock.evaluate((nav) => {
    const navRect = nav.getBoundingClientRect();
    const buttons = [...nav.querySelectorAll('button')].map((btn) => btn.getBoundingClientRect());
    const overlap = buttons.some((a, i) => buttons.some((b, j) => i < j && a.right > b.left + 1 && a.left < b.right - 1));
    return { navRight: navRect.right, navLeft: navRect.left, buttons, overlap };
  });
  expect(geometry.overlap).toBe(false);
  for (const box of geometry.buttons) {
    expect(box.left).toBeGreaterThanOrEqual(geometry.navLeft - 1);
    expect(box.right).toBeLessThanOrEqual(geometry.navRight + 1);
  }
});

test('dragging the Now Playing seek bar with touch scrubs smoothly without swiping panels or closing', async ({ page, context, browserName }) => {
  test.skip(browserName !== 'chromium' || (page.viewportSize()?.width ?? 1024) > 1023, 'real Chromium touch input');
  await openNowPlaying(page);
  const surface = page.locator('[data-player-surface-open]');
  const stage = page.locator('[data-now-playing-tile="stage"]');
  const queue = page.locator('[data-now-playing-tile="queue"]');
  const slider = stage.getByRole('slider', { name: 'Buscar en la pista' });
  await expect(slider).toBeEnabled();
  await expect.poll(async () => Number(await slider.getAttribute('max'))).toBeGreaterThan(100);

  const box = (await slider.boundingBox())!;
  const startX = box.x + box.width * 0.2;
  const endX = box.x + box.width * 0.75;
  const midY = box.y + box.height / 2;

  const client = await context.newCDPSession(page);
  await client.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: startX, y: midY }] });
  for (let step = 1; step <= 8; step += 1) {
    const x = startX + ((endX - startX) * step) / 8;
    const y = midY + (step % 2 === 0 ? 12 : -8);
    await client.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x, y }] });
  }
  await client.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  await client.detach();

  await expect(surface).toHaveAttribute('data-player-surface-open', '');
  await expect(stage).not.toHaveAttribute('inert', '');
  await expect(queue).toHaveAttribute('inert', '');
  await expect.poll(async () => Number(await slider.inputValue())).toBeGreaterThan(100);
});
