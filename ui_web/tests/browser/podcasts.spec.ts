import { expect, test, type Locator, type Page } from '@playwright/test';
import { mockMusicEngine, TRACKS, fixtureWav } from './music-browser-fixture';
import { dragTouch } from './playerGestures';

const FOLLOWED = { id: 'show-1', title: 'Programa seguido', author: 'Autora', rss_url: 'https://feeds.example.com/seguido.xml', image_url: null, itunes_collection_id: '11' };
const POPULAR = { title: 'Programa popular', author: 'Alguien', feed_url: 'https://feeds.example.com/popular.xml', recommendation_identity: 'podcast:popular' };
const FOUND = { title: 'Programa buscado', author: 'Otra persona', feed_url: 'https://feeds.example.com/buscado.xml' };
const episode = (title: string) => ({ guid: title, title, enclosure_url: `https://cdn.example.com/${encodeURIComponent(title)}.mp3`, duration_sec: 600 });

/** An engine with one followed show, one popular show and one search result.
 * Following a show adds it to the library the way the engine does; the list of
 * what was followed is how a test tells opening a show from following it. */
async function mockPodcasts(page: Page) {
  const subscriptions = [FOLLOWED];
  const followed: string[] = [];
  await mockMusicEngine(page);
  await page.route((url) => url.pathname === '/api/library', (route) => route.fulfill({ json: {
    tracks: TRACKS, playlists: {}, settings: {}, podcast_subscriptions: subscriptions,
  } }));
  await page.route('**/api/discovery/podcasts/top?**', (route) => route.fulfill({ json: { country: 'us', results: [POPULAR] } }));
  await page.route('**/api/discovery/podcasts/top-episodes?**', (route) => route.fulfill({ json: { country: 'us', results: [] } }));
  await page.route('**/api/discovery/podcasts/search**', (route) => route.fulfill({ json: { results: [FOUND] } }));
  await page.route('**/api/podcasts/feeds/**', (route) => {
    const id = decodeURIComponent(new URL(route.request().url()).pathname.split('/')[4]);
    const subscription = subscriptions.find((sub) => sub.id === id);
    return route.fulfill({ json: { feed_id: id, subscription, episodes: [episode(`Episodio de ${subscription?.title}`)] } });
  });
  await page.route('**/api/podcasts/episodes-by-url?**', (route) => {
    const rss = new URL(route.request().url()).searchParams.get('rss_url');
    const show = [POPULAR, FOUND].find((row) => row.feed_url === rss)!;
    return route.fulfill({ json: { rss_url: rss, show: { title: show.title, author: show.author, image_url: '' },
      episodes: [episode(`Episodio de ${show.title}`)] } });
  });
  await page.route('**/api/podcasts/subscribe', (route) => {
    const body = route.request().postDataJSON() as { rss_url: string; title: string; author?: string };
    followed.push(body.rss_url);
    const subscription = { id: `show-${subscriptions.length + 1}`, title: body.title, author: body.author ?? '', rss_url: body.rss_url, image_url: null };
    subscriptions.push(subscription);
    return route.fulfill({ json: { status: 'success', subscription } });
  });
  return { followed };
}

/** Press the artwork, where nearly every tap on a card lands. */
async function tapArtwork(page: Page, target: Locator, isMobile: boolean) {
  await target.scrollIntoViewIfNeeded();
  const box = (await target.boundingBox())!;
  const point = { x: box.x + Math.min(box.width, box.height) / 2, y: box.y + Math.min(box.width, box.height) / 2 };
  if (isMobile) await page.touchscreen.tap(point.x, point.y); else await page.mouse.click(point.x, point.y);
}

test('a followed show opens from its artwork', async ({ page, isMobile }) => {
  await mockPodcasts(page);
  await page.goto('/player/#/podcasts');
  const card = page.getByRole('link', { name: /Programa seguido/ });
  await expect(card).toBeVisible();
  await tapArtwork(page, card, isMobile);
  await expect(page).toHaveURL(/#\/podcasts\/show-1$/);
  await expect(page.getByText('Episodio de Programa seguido', { exact: true })).toBeVisible();
});

test('a show asks the engine for its artwork at the size each place draws it', async ({ page }) => {
  // The engine fetches every feed image itself (some hosts refuse a page's
  // request for one) and draws it at the size asked for, so the header asks
  // for a header's worth and each row for a row's, not the publisher's square.
  await mockPodcasts(page);
  const showArt = 'https://images.example.com/show.jpg';
  const episodeArt = 'https://images.example.com/episode.jpg';
  const subscription = { ...FOLLOWED, image_url: showArt };
  await page.route((url) => url.pathname === '/api/library', (route) => route.fulfill({ json: {
    tracks: TRACKS, playlists: {}, settings: {}, podcast_subscriptions: [subscription],
  } }));
  await page.route('**/api/podcasts/feeds/**', (route) => route.fulfill({ json: {
    subscription, changed: false,
    episodes: [{ ...episode('Con portada propia'), image: episodeArt }, episode('Con la del programa')],
  } }));
  const asked: string[] = [];
  const feedHosts: string[] = [];
  await page.route('**/api/podcasts/artwork?**', (route) => {
    const url = new URL(route.request().url());
    asked.push(`${url.searchParams.get('url')} ${url.searchParams.get('size')}`);
    return route.fulfill({ status: 404, body: '' });
  });
  await page.route('https://images.example.com/**', (route) => {
    feedHosts.push(route.request().url());
    return route.abort();
  });
  await page.goto('/player/#/podcasts/show-1');
  await expect(page.getByText('Con la del programa', { exact: true })).toBeVisible();
  await expect.poll(() => [...new Set(asked)].sort()).toEqual([
    `${episodeArt} 160`, `${showArt} 160`, `${showArt} 320`,
  ]);
  expect(feedHosts).toEqual([]);
});

test('episode virtualization accounts for a wrapping header at large interface size', async ({ page }) => {
  await mockPodcasts(page);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.addInitScript(() => localStorage.setItem('soundsible:interface-size', 'large'));
  const subscription = { ...FOLLOWED, title: 'Conversaciones sobre música, cultura y nuevas formas de escuchar. '.repeat(12) };
  const episodes = Array.from({ length: 150 }, (_, index) => episode(`Episodio ${index + 1}`));
  await page.route((url) => url.pathname === '/api/library', (route) => route.fulfill({ json: {
    tracks: TRACKS, playlists: {}, settings: {}, podcast_subscriptions: [subscription],
  } }));
  await page.route('**/api/podcasts/feeds/**', (route) => route.fulfill({ json: {
    subscription, episodes, changed: false,
  } }));
  await page.goto('/player/#/podcasts/show-1');
  await expect(page.getByRole('heading', { name: subscription.title.trim(), exact: true })).toBeVisible();
  const list = page.locator('[data-collection-rows]');
  await expect(list).toBeAttached();
  // Move just beyond the header: the first episodes must still be mounted,
  // even when the header is taller than the virtualizer's overscan window.
  await list.evaluate((element) => {
    const scroller = element.closest('[data-primary-scroll]') as HTMLElement;
    scroller.scrollTop += element.getBoundingClientRect().top - scroller.getBoundingClientRect().top;
  });
  await expect(page.getByText('Episodio 1', { exact: true })).toBeInViewport();
  await page.locator('[data-primary-scroll]').evaluate(element => { element.scrollTop = element.scrollHeight; });
  await expect(page.getByText('Episodio 150', { exact: true })).toBeInViewport();
  expect(await list.locator('[data-index]').count()).toBeLessThan(40);
});

test('a popular show opens before it is followed, and following it there moves to its own page', async ({ page, isMobile }) => {
  const { followed } = await mockPodcasts(page);
  await page.goto('/player/#/podcasts');
  const card = page.getByRole('link', { name: /Programa popular/ });
  await expect(card).toBeVisible();
  // A tap used to follow the show instead of opening it: nothing opened, and a
  // show got followed just for being looked at.
  await tapArtwork(page, card, isMobile);
  await expect(page).toHaveURL(/#\/podcasts\/feed\?url=https%3A%2F%2Ffeeds\.example\.com%2Fpopular\.xml$/);
  await expect(page.getByRole('heading', { name: 'Programa popular', exact: true })).toBeVisible();
  await expect(page.getByText('Episodio de Programa popular', { exact: true })).toBeVisible();
  expect(followed).toEqual([]);

  await page.getByRole('button', { name: 'Suscribir', exact: true }).click();
  await expect(page).toHaveURL(/#\/podcasts\/show-2$/);
  await page.locator('[data-entity-toolbar]').getByRole('button', { name: 'Más opciones', exact: true }).click();
  await expect(page.getByRole('dialog').getByRole('button', { name: 'Dejar de seguir', exact: true })).toBeVisible();
  await page.keyboard.press('Escape');
  expect(followed).toEqual([POPULAR.feed_url]);
  await page.goBack();
  await expect(page).toHaveURL(/#\/podcasts$/);
});

test('a search result opens its show, and its own button still follows without opening', async ({ page, isMobile }) => {
  const { followed } = await mockPodcasts(page);
  await page.goto('/player/#/podcasts?q=buscado');
  const result = page.getByText('Programa buscado', { exact: true });
  await expect(result).toBeVisible();
  if (!isMobile) {
    await page.getByRole('button', { name: 'Suscribir', exact: true }).click();
    await expect(page.getByRole('link', { name: /Programa buscado.*Suscrito/ })).toBeVisible();
    await expect(page).toHaveURL(/#\/podcasts\?q=buscado$/);
    expect(followed).toEqual([FOUND.feed_url]);
  }
  if (isMobile) await result.tap(); else await result.click();
  await expect(page.getByText('Episodio de Programa buscado', { exact: true })).toBeVisible();
  // Followed a moment ago on desktop, so it opens as the followed show.
  await expect(page).toHaveURL(isMobile ? /#\/podcasts\/feed\?url=/ : /#\/podcasts\/show-2$/);
});


/** The followed show's episodes as the engine answers each way of asking:
 * `cached` with what it kept, a look at the feed with `onCheck`'s answer, and
 * a refresh with an episode published since. Every mode asked is recorded. */
async function mockFeedModes(page: Page, onCheck: () => Promise<{ episodes: ReturnType<typeof episode>[]; changed: boolean }>) {
  const asked: string[] = [];
  const kept = [episode('Episodio guardado')];
  await page.route((url) => url.pathname === '/api/podcasts/feeds/show-1/episodes', async (route) => {
    const query = new URL(route.request().url()).searchParams;
    const mode = query.has('cached') ? 'cached' : query.has('refresh') ? 'refresh' : 'check';
    asked.push(mode);
    const answer = mode === 'cached' ? { episodes: kept, changed: false }
      : mode === 'refresh' ? { episodes: [episode('Episodio recién subido'), ...kept], changed: true }
        : await onCheck();
    return route.fulfill({ json: { feed_id: 'show-1', subscription: FOLLOWED, ...answer } });
  });
  return { asked, kept };
}

test('a followed show opens on what was kept, and the episode published since joins it', async ({ page }) => {
  await mockPodcasts(page);
  let publish!: () => void;
  const published = new Promise<void>((resolve) => { publish = resolve; });
  const { asked, kept } = await mockFeedModes(page, async () => {
    await published;
    return { episodes: [episode('Episodio nuevo'), ...kept], changed: true };
  });
  await page.goto('/player/#/podcasts/show-1');
  // The page does not wait on the feed to show the show.
  await expect(page.getByText('Episodio guardado', { exact: true })).toBeVisible();
  await expect(page.getByText('Episodio nuevo', { exact: true })).toHaveCount(0);
  publish();
  await expect(page.getByText('Episodio nuevo', { exact: true })).toBeVisible();
  expect(asked).toEqual(['cached', 'check']);
});

test('the refresh button reads the feed again', async ({ page, isMobile }) => {
  await mockPodcasts(page);
  const { asked, kept } = await mockFeedModes(page, async () => ({ episodes: kept, changed: false }));
  await page.goto('/player/#/podcasts/show-1');
  await expect(page.getByText('Episodio guardado', { exact: true })).toBeVisible();
  await expect.poll(() => asked).toEqual(['cached', 'check']);
  await page.locator('[data-entity-toolbar]').getByRole('button', { name: 'Más opciones', exact: true }).click();
  const button = page.getByRole('button', { name: 'Actualizar episodios', exact: true });
  if (isMobile) await button.tap(); else await button.click();
  await expect(page.getByText('Episodio recién subido', { exact: true })).toBeVisible();
  expect(asked).toEqual(['cached', 'check', 'refresh']);
});

test('a pull reveals episode search and a longer pull refreshes the feed', async ({ page, isMobile, browserName }) => {
  test.skip(!isMobile || browserName !== 'chromium', 'CDP provides real multi-event touch input');
  await mockPodcasts(page);
  const { asked, kept } = await mockFeedModes(page, async () => ({ episodes: kept, changed: false }));
  await page.goto('/player/#/podcasts/show-1');
  await expect(page.getByText('Episodio guardado', { exact: true })).toBeVisible();
  await expect.poll(() => asked).toEqual(['cached', 'check']);
  const search = page.getByRole('searchbox', { name: 'Buscar en episodios cargados' });
  await expect(search).toHaveCount(0);
  await dragTouch(page, '[data-primary-scroll]', { dy: 60 });
  await expect(search).toBeVisible();
  await expect(search).not.toBeFocused();
  expect(asked).toEqual(['cached', 'check']);
  await dragTouch(page, '[data-primary-scroll]', { dy: 260 });
  await expect(page.getByText('Episodio recién subido', { exact: true })).toBeVisible();
  expect(asked).toEqual(['cached', 'check', 'refresh']);
});

test('podcast buttons jump 15 seconds and each show resumes after switching and reloading', async ({ page, isMobile }) => {
  await mockPodcasts(page);
  await page.route('**/api/podcasts/enclosure/peek', route => route.fulfill({ json: { stream_token: 'episode' } }));
  await page.route('**/api/podcasts/stream/**', route => {
    const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers().range ?? '');
    const start = range ? Number(range[1]) : 0;
    const end = range?.[2] ? Math.min(Number(range[2]), fixtureWav.length - 1) : fixtureWav.length - 1;
    return route.fulfill({
      status: range ? 206 : 200, contentType: 'audio/wav', body: fixtureWav.subarray(start, end + 1),
      headers: { 'Accept-Ranges': 'bytes', ...(range ? { 'Content-Range': `bytes ${start}-${end}/${fixtureWav.length}` } : {}) },
    });
  });
  await page.goto('/player/#/podcasts/show-1');
  await page.getByRole('button', { name: /^Reproducir episodio:/ }).click();
  const pill = page.locator('[data-omni-player]');
  await expect(pill.getByRole('button', { name: 'Pausar', exact: true })).toBeVisible();
  await pill.getByRole('button', { name: /^NORMAL:/ }).click();
  const stage = page.locator('[data-player-stage-mode="now-playing"]');
  const position = () => page.evaluate(async () => {
    // Read the real media clock, so these assertions include the browser seek.
    const { audioService } = await import('/player/src/lib/audio.ts');
    return audioService.snapshot().position;
  });
  await expect.poll(() => page.evaluate(async () => {
    const { audioService } = await import('/player/src/lib/audio.ts');
    return audioService.snapshot().duration;
  })).toBe(180);
  const forward = stage.getByRole('button', { name: 'Avanzar 15 segundos' });
  const playingPosition = await position();
  if (isMobile) await forward.tap(); else await forward.click();
  await expect.poll(position).toBeGreaterThanOrEqual(playingPosition + 14);
  await expect.poll(() => page.evaluate(async () => {
    const { audioService } = await import('/player/src/lib/audio.ts');
    return audioService.snapshot().playing;
  })).toBe(true);
  const jumpedPosition = await position();
  await expect.poll(position).toBeGreaterThan(jumpedPosition + 0.1);
  await stage.getByRole('button', { name: 'Pausar', exact: true }).click();
  const startPosition = await position();
  await forward.click();
  await forward.click();
  await expect.poll(position).toBeCloseTo(startPosition + 30, 0);
  await stage.getByRole('button', { name: 'Retroceder 15 segundos' }).click();
  await expect.poll(position).toBeCloseTo(startPosition + 15, 0);
  await forward.click();
  await page.keyboard.press('Escape');
  await page.evaluate(() => { location.hash = '/podcasts/feed?url=https%3A%2F%2Ffeeds.example.com%2Fpopular.xml'; });
  await page.getByRole('button', { name: /^Reproducir episodio:/ }).click();
  await expect.poll(position).toBeLessThan(5);
  await page.evaluate(() => { location.hash = '/podcasts/show-1'; });
  await page.getByRole('button', { name: /^Reproducir episodio:/ }).click();
  await expect.poll(position).toBeGreaterThanOrEqual(29);
  await page.reload();
  await page.getByRole('button', { name: /^Reproducir episodio:/ }).click();
  await expect.poll(position).toBeGreaterThanOrEqual(29);
  await expect(pill.getByRole('button', { name: 'Avanzar 15 segundos' })).toBeVisible();
});

test('the globe selects the account country from the page controls', async ({ page, isMobile }, testInfo) => {
  await mockPodcasts(page);
  let country = 'us';
  await page.route('**/api/discovery/settings', async route => {
    if (route.request().method() === 'PATCH') country = route.request().postDataJSON().podcast_country;
    await route.fulfill({ json: { podcast_country: country, learning_enabled: true, autoplay_enabled: false } });
  });
  await page.route('**/api/discovery/podcasts/top?**', route => {
    const selected = new URL(route.request().url()).searchParams.get('country');
    return route.fulfill({ json: { country: selected, results: [{ ...POPULAR, title: `Podcast de ${selected}` }] } });
  });
  await page.route('**/api/discovery/podcasts/top-episodes?**', route => {
    const selected = new URL(route.request().url()).searchParams.get('country');
    return route.fulfill({ json: { country: selected, results: [{ ...POPULAR, episode_id: '900', itunes_collection_id: '123', title: `Episodio de ${selected}` }] } });
  });
  await page.goto('/player/#/podcasts');
  const selector = page.getByRole('combobox', { name: 'País para descubrir podcasts' });
  await expect(selector).toHaveValue('us');
  const search = page.getByRole('searchbox', { name: 'Buscar podcasts…' });
  if (isMobile) {
    await expect(search).toHaveCount(0);
    await expect(page.locator('[data-app-bar]').getByRole('combobox')).toHaveCount(1);
  } else {
    await expect(search).toBeVisible();
    const field = (await search.boundingBox())!;
    const globe = (await selector.boundingBox())!;
    expect(globe.x).toBeGreaterThan(field.x + field.width);
    expect(globe.y + globe.height / 2).toBeCloseTo(field.y + field.height / 2, 0);
  }
  await selector.selectOption('es');
  await expect(selector).toHaveValue('es');
  await expect(page.getByRole('heading', { name: 'Podcasts populares en España' })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Episodios populares en España' })).toBeVisible();
  await expect(page.getByText('Episodio de es', { exact: true })).toBeVisible();
  await expect(page.getByText('Podcast de us', { exact: true })).toHaveCount(0);
  await page.screenshot({ path: testInfo.outputPath('podcast-country.png') });
  await page.goto('/player/#/settings/playback');
  await expect(page.getByRole('combobox', { name: 'País para descubrir podcasts' })).toHaveValue('es');
});

test('changing country cancels a pending episode lookup and allows immediate playback from the new chart', async ({ page, isMobile }) => {
  await mockPodcasts(page);
  let country = 'us';
  await page.route('**/api/discovery/settings', route => {
    if (route.request().method() === 'PATCH') country = route.request().postDataJSON().podcast_country;
    return route.fulfill({ json: { podcast_country: country } });
  });
  await page.route('**/api/discovery/podcasts/top-episodes?**', route => {
    const country = new URL(route.request().url()).searchParams.get('country');
    return route.fulfill({ json: { results: [{ ...POPULAR, episode_id: country === 'us' ? '900' : '901',
      itunes_collection_id: '123', title: `Capítulo de ${country}` }] } });
  });
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  const resolved: string[] = [];
  await page.route('**/api/discovery/podcasts/episode?**', async route => {
    const id = new URL(route.request().url()).searchParams.get('episode_id')!;
    resolved.push(id);
    if (id === '900') await held;
    await route.fulfill({ json: { show_title: POPULAR.title, feed_url: POPULAR.feed_url,
      episode: { ...episode(id === '900' ? 'Capítulo de us' : 'Capítulo de es'), guid: `guid-${id}` } } }).catch(() => {});
  });
  await page.route('**/api/podcasts/enclosure/peek', route => route.fulfill({ json: { stream_token: 'episode-token' } }));
  await page.route('**/api/podcasts/stream/**', route => route.fulfill({ contentType: 'audio/wav', body: fixtureWav }));
  try {
    await page.goto('/player/#/podcasts');
    const old = page.getByText('Capítulo de us', { exact: true });
    await expect(old).toBeVisible(); await tapArtwork(page, old, isMobile);
    await expect.poll(() => resolved).toEqual(['900']);
    await page.getByRole('combobox', { name: 'País para descubrir podcasts' }).selectOption('es');
    const next = page.getByText('Capítulo de es', { exact: true });
    await expect(next).toBeVisible(); await tapArtwork(page, next, isMobile);
    await expect.poll(() => resolved).toEqual(['900', '901']);
    await expect(page.locator('[data-omni-player]')).toContainText('Capítulo de es');
    await expect(page.locator('[data-omni-player]').getByRole('button', { name: 'Pausar', exact: true })).toBeVisible();
  } finally { release(); }
});

test('a popular episode resolves and plays its exact audio without subscribing', async ({ page, isMobile }) => {
  const { followed } = await mockPodcasts(page);
  await page.route('**/api/discovery/podcasts/top-episodes?**', route => route.fulfill({ json: {
    results: [{ ...POPULAR, episode_id: '900', itunes_collection_id: '123', title: 'Capítulo popular exacto' }],
  } }));
  const resolved: string[] = [];
  await page.route('**/api/discovery/podcasts/episode?**', route => {
    const url = new URL(route.request().url());
    resolved.push(url.searchParams.get('episode_id')!);
    return route.fulfill({ json: { show_title: 'Programa popular', feed_url: POPULAR.feed_url,
      episode: { ...episode('Capítulo popular exacto'), guid: 'guid-900' } } });
  });
  await page.route('**/api/podcasts/enclosure/peek', route => route.fulfill({ json: { stream_token: 'episode-token' } }));
  await page.route('**/api/podcasts/stream/**', route => route.fulfill({ contentType: 'audio/wav', body: fixtureWav }));
  await page.goto('/player/#/podcasts');
  const row = page.getByText('Capítulo popular exacto', { exact: true });
  await expect(row).toBeVisible();
  expect(resolved).toEqual([]);
  await tapArtwork(page, row, isMobile);
  await expect.poll(() => resolved).toEqual(['900']);
  await expect(page.locator('[data-omni-player]')).toContainText('Capítulo popular exacto');
  await expect(page.locator('[data-omni-player]').getByRole('button', { name: 'Pausar', exact: true })).toBeVisible();
  expect(followed).toEqual([]);
});

for (const oldFeedId of [undefined, 'previous-subscription']) {
  test(`a popular episode reuses its RSS download with feed id ${oldFeedId ?? 'absent'}`, async ({ page, isMobile }) => {
    await mockPodcasts(page);
    const downloaded = { id: 'downloaded-900', title: 'Capítulo descargado', artist: 'Programa popular', duration: 600,
      media_kind: 'podcast_episode', podcast_episode_guid: 'guid-900', podcast_rss_url: POPULAR.feed_url,
      podcast_feed_id: oldFeedId };
    await page.route((url) => url.pathname === '/api/library', route => route.fulfill({ json: {
      tracks: [{ ...downloaded, id: 'unrelated-download', podcast_rss_url: FOUND.feed_url }, downloaded],
      playlists: {}, settings: {}, podcast_subscriptions: [{ ...FOLLOWED, rss_url: POPULAR.feed_url }],
    } }));
    await page.route('**/api/discovery/podcasts/top-episodes?**', route => route.fulfill({ json: {
      results: [{ ...POPULAR, episode_id: '900', itunes_collection_id: '123', title: 'Capítulo popular exacto' }],
    } }));
    await page.route('**/api/discovery/podcasts/episode?**', route => route.fulfill({ json: {
      show_title: 'Programa popular', feed_url: POPULAR.feed_url,
      episode: { ...episode('Capítulo popular exacto'), guid: 'guid-900' },
    } }));
    const streams: string[] = [], previews: string[] = [];
    await page.route('**/api/static/stream/**', route => {
      streams.push(new URL(route.request().url()).pathname);
      return route.fulfill({ contentType: 'audio/wav', body: fixtureWav });
    });
    await page.route('**/api/podcasts/enclosure/peek', route => {
      previews.push(route.request().url());
      return route.abort();
    });
    await page.goto('/player/#/podcasts');
    const row = page.getByText('Capítulo popular exacto', { exact: true });
    await expect(row).toBeVisible();
    await tapArtwork(page, row, isMobile);
    await expect(page.locator('[data-omni-player]')).toContainText(downloaded.title);
    await expect(page.locator('[data-omni-player]').getByRole('button', { name: 'Pausar', exact: true })).toBeVisible();
    await expect.poll(() => streams).toContain('/api/static/stream/downloaded-900');
    expect(streams).not.toContain('/api/static/stream/unrelated-download');
    expect(previews).toEqual([]);
  });
}

test('category filters both country rankings while keeping followed shows visible', async ({ page }) => {
  await mockPodcasts(page);
  const news = [{ id: '1489', name: 'Noticias' }], comedy = [{ id: '1303', name: 'Comedia' }];
  await page.route('**/api/discovery/podcasts/top?**', route => route.fulfill({ json: { results: [
    { ...POPULAR, title: 'Podcast noticias', genres: news }, { ...FOUND, title: 'Podcast comedia', genres: comedy },
  ] } }));
  await page.route('**/api/discovery/podcasts/top-episodes?**', route => route.fulfill({ json: { results: [
    { ...POPULAR, title: 'Episodio noticias', episode_id: '900', genres: news },
    { ...FOUND, title: 'Episodio comedia', episode_id: '901', genres: comedy },
  ] } }));
  await page.goto('/player/#/podcasts');
  const category = page.getByRole('combobox', { name: 'Filtrar estas listas por categoría' });
  await category.selectOption('1303');
  await expect(page.getByText('Podcast comedia', { exact: true })).toBeVisible();
  await expect(page.getByText('Episodio comedia', { exact: true })).toBeVisible();
  await expect(page.getByText('Podcast noticias', { exact: true })).toHaveCount(0);
  await expect(page.getByText('Episodio noticias', { exact: true })).toHaveCount(0);
  await expect(page.getByText('Programa seguido', { exact: true })).toBeVisible();
  await category.selectOption('');
  await expect(page.getByText('Podcast noticias', { exact: true })).toBeVisible();
});

test('one podcast search combines followed and directory shows and keeps local matches on directory failure', async ({ page, isMobile }) => {
  const { followed } = await mockPodcasts(page);
  const credit = 'Autora y productora del programa de entrevistas y conversaciones sobre música';
  await page.route(url => url.pathname === '/api/library', route => route.fulfill({ json: {
    tracks: TRACKS, playlists: {}, settings: {}, podcast_subscriptions: [{ ...FOLLOWED, author: credit }],
  } }));
  const followedVariant = { ...FOUND, title: 'Programa alias del directorio', feed_url: 'https://feeds.example.com/alias.xml', itunes_collection_id: FOLLOWED.itunes_collection_id };
  let failDirectory = false;
  await page.route('**/api/discovery/podcasts/search?**', route => route.fulfill(failDirectory
    ? { status: 502, json: { results: [] } }
    : { json: { results: [followedVariant, { ...followedVariant, feed_url: FOLLOWED.rss_url }, FOUND] } }));
  await page.goto('/player/#/podcasts');
  await expect(page.getByText('Programa seguido', { exact: true })).toBeVisible();
  await expect(page.locator('main input[type="search"]')).toHaveCount(1);
  const field = page.getByRole('searchbox', { name: 'Buscar podcasts…' });
  if (isMobile) await page.locator('[data-app-bar]').getByRole('button', { name: 'Buscar podcasts…' }).click();

  await field.fill('programa');
  const local = page.getByRole('link', { name: /Programa seguido.*Suscrito/ });
  await expect(local).toBeVisible();
  const marker = local.locator('xpath=ancestor::*[@data-music-list-row]').locator('[data-visible-annotation]');
  await expect(marker).toHaveText(/Suscrito/);
  expect(await marker.evaluate(element => element.scrollWidth <= element.clientWidth + 1)).toBe(true);
  await expect(page.getByText('Programa buscado', { exact: true })).toHaveCount(1);
  await expect(page.getByText('Programa alias del directorio')).toHaveCount(0);

  failDirectory = true;
  await field.fill('autora');
  await expect(local).toBeVisible();
  await expect(page.getByText('No se pudo completar la búsqueda.')).toBeVisible();
  await expect(page.getByText('Programa buscado', { exact: true })).toHaveCount(0);
  await local.click();
  await expect(page).toHaveURL(/#\/podcasts\/show-1$/);
  expect(followed).toEqual([]);
});

test('multi-line podcast episode rows never overlap when scrolling or narrowing on desktop', async ({ page, isMobile }) => {
  test.skip(isMobile, 'desktop podcast episode rows wrap to multi-line heights');
  await page.setViewportSize({ width: 1366, height: 768 });
  await mockPodcasts(page);
  const pageErrors: string[] = [];
  const dataIndexWarnings: string[] = [];
  page.on('pageerror', (error) => pageErrors.push(error.message));
  page.on('console', (msg) => {
    if (msg.type() === 'warning' && msg.text().includes('data-index')) dataIndexWarnings.push(msg.text());
  });

  const episodes = Array.from({ length: 150 }, (_, i) => ({
    guid: `wild-${380 - i}`,
    title: i % 2 === 0
      ? `The Wild Project #${380 - i} - Jordi Sabaté | 12.000€ al mes para mantenerlo con vida, Pedro Sánchez y ELA`
      : `The Wild Project #${380 - i} - Juan Ignacio Cirac | Alucinante charla con un Genio de la Física Cuántica`,
    enclosure_url: `https://cdn.example.com/wild-${380 - i}.mp3`,
    published: '2025-12-04T10:00:00Z',
    duration_sec: 9060,
    image: 'https://images.example.com/wild.jpg',
  }));
  const subscription = { ...FOLLOWED, title: 'The Wild Project', image_url: 'https://images.example.com/wild.jpg' };
  await page.route((url) => url.pathname === '/api/library', (route) => route.fulfill({ json: {
    tracks: TRACKS, playlists: {}, settings: {}, podcast_subscriptions: [subscription],
  } }));
  await page.route('**/api/podcasts/feeds/**', (route) => route.fulfill({ json: {
    subscription, episodes, changed: false,
  } }));
  await page.route('**/api/podcasts/artwork?**', (route) => route.fulfill({
    contentType: 'image/svg+xml',
    body: '<svg xmlns="http://www.w3.org/2000/svg" width="160" height="160"><rect width="160" height="160" fill="#ff9f0a"/><circle cx="80" cy="80" r="50" fill="#18181c"/></svg>',
  }));

  await page.goto('/player/#/podcasts/show-1');
  const firstRow = page.locator('[data-collection-rows] > [data-index="0"]');
  await expect(firstRow).toBeVisible();
  await page.evaluate(() => document.fonts.ready);

  const assertGeometry = async () => {
    await expect.poll(async () => {
      return page.locator('[data-collection-rows] > [data-index]').evaluateAll((elements) => {
        const rows = elements
          .map((el) => ({
            index: Number((el as HTMLElement).dataset.index),
            rect: el.getBoundingClientRect(),
            visible: getComputedStyle(el).display !== 'none',
          }))
          .filter((row) => row.visible && Number.isFinite(row.index))
          .sort((a, b) => a.index - b.index);
        if (rows.length < 4) return ['too few rows mounted'];
        const errors: string[] = [];
        for (let i = 0; i < rows.length; i += 1) {
          const curr = rows[i];
          if (curr.rect.height <= 64) {
            errors.push(`row ${curr.index}: height ${curr.rect.height} <= 64 (expected 2-line height)`);
          }
          const next = rows[i + 1];
          if (next && next.index === curr.index + 1) {
            if (next.rect.top < curr.rect.bottom - 1) {
              errors.push(`row ${curr.index} overlaps row ${next.index} by ${curr.rect.bottom - next.rect.top}px`);
            }
            if (next.rect.top - curr.rect.bottom > 4) {
              errors.push(`row ${curr.index} to ${next.index} gap ${next.rect.top - curr.rect.bottom}px > 4px`);
            }
          }
        }
        return errors;
      });
    }).toEqual([]);
  };

  await assertGeometry();

  // Wheel bursts down through unmeasured 2-line recycled slots, jump mid-list, and scroll back up.
  const scroller = page.locator('[data-primary-scroll]');
  const box = (await scroller.boundingBox())!;
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  for (let burst = 0; burst < 4; burst += 1) {
    await page.mouse.wheel(0, 620);
    await page.waitForTimeout(60);
  }
  await assertGeometry();

  await scroller.evaluate((el) => { el.scrollTop = Math.round(el.scrollHeight * 0.55); });
  await assertGeometry();

  await page.mouse.wheel(0, -480);
  await page.waitForTimeout(80);
  await page.mouse.wheel(0, -480);
  await assertGeometry();

  // Narrow width within desktop breakpoint so titles re-wrap without dropping below 1024px.
  await page.setViewportSize({ width: 1040, height: 768 });
  await assertGeometry();

  expect(pageErrors).toEqual([]);
  expect(dataIndexWarnings).toEqual([]);
});
