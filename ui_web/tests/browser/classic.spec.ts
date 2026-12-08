import { expect, test, type Page } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';
import { fixtureWav, openMiniPlayer } from './music-browser-fixture';
import { showPlayerPanel } from './playerPanels';

const COMPOSER_BEETHOVEN = {
  id: 'composer:beethoven',
  mbid: '1f9df192-a621-4f54-8850-2c5373b7eac9',
  name: 'Ludwig van Beethoven',
  short_name: 'Beethoven',
  birth_year: 1770,
  death_year: 1827,
  epoch: 'Classical',
  country: 'DE',
  popular: true,
  recommended: true,
};

const WORK_B5_MOVEMENTS = [
  { position: 1, title: 'I. Allegro con brio', attacca_next: false, duration: 439 },
  { position: 2, title: 'II. Andante con moto', attacca_next: false, duration: 594 },
  { position: 3, title: 'III. Scherzo. Allegro', attacca_next: true, duration: 308 },
  { position: 4, title: 'IV. Allegro', attacca_next: false, duration: 660 },
];

const workB5 = (original = false) => ({
  id: 'work:beethoven-symphony-5',
  mbid: 'd03bff61-26fc-301b-98ac-4d8e85771cbc',
  composer_id: 'composer:beethoven',
  composer: COMPOSER_BEETHOVEN,
  title: 'Symphony No. 5 in C minor, Op. 67',
  display_title: original ? 'Symphonie Nr. 5 c-Moll op. 67' : 'Symphony No. 5 in C minor, Op. 67',
  title_original: 'Symphonie Nr. 5 c-Moll op. 67',
  catalogue_number: 'Op. 67',
  key: 'C minor',
  genre: 'Orchestral',
  year: 1808,
  popular: true,
  recommended: true,
  movements: WORK_B5_MOVEMENTS,
});

const REC_KLEIBER = {
  id: 'rec:kleiber-5',
  work_id: 'work:beethoven-symphony-5',
  performers: [
    { id: 'perf:kleiber', name: 'Carlos Kleiber', role: 'conductor' },
    { id: 'perf:vpo', name: 'Wiener Philharmoniker', role: 'orchestra' },
  ],
  performers_summary: 'Carlos Kleiber, Wiener Philharmoniker',
  year: 1975,
  label: 'Deutsche Grammophon',
  completeness: 'complete',
  is_excerpt: false,
  is_compilation: false,
  matched_count: 4,
  total_movements: 4,
  missing_movements: [],
  reissue_count: 2,
  audio_status: { status: 'playable', source_kind: 'release_album' },
};

const REC_UNRESOLVED = {
  id: 'rec:unres-5',
  work_id: 'work:beethoven-symphony-5',
  performers: [{ id: 'perf:alt', name: 'Orchestra Example', role: 'orchestra' }],
  performers_summary: 'Orchestra Example',
  year: 1998,
  label: 'Archive',
  completeness: 'complete',
  is_excerpt: false,
  is_compilation: false,
  matched_count: 4,
  total_movements: 4,
  missing_movements: [],
  reissue_count: 1,
  audio_status: { status: 'unknown' },
};

async function installClassicMocks(page: Page) {
  let preferOriginal = false;
  let devTraces = true;
  const savedWorks: ReturnType<typeof workB5>[] = [];
  const playlists: { id: string; name: string; description: string; items: { item_id: string; work_id: string; title: string }[] }[] = [];
  // Every kind the engine keeps, so a save's answer carries what was saved.
  const savedOther: Record<'recording' | 'composer' | 'performer', { id: string }[]> = { recording: [], composer: [], performer: [] };
  const library = () => ({
    works: savedWorks,
    recordings: savedOther.recording,
    composers: savedOther.composer,
    performers: savedOther.performer,
    playlists,
    history: [],
  });
  const traces = [
    {
      trace_id: 'tr:demo-1',
      kind: 'release_album_match',
      work_id: 'work:beethoven-symphony-5',
      recording_id: 'rec:kleiber-5',
      outcome: 'playable',
      reason: 'Matched via Hungarian assignment across 4 movements',
      sources_tried: ['ytmusic:search:Beethoven Symphonies 5 & 7 Kleiber'],
      candidates: [{ album_id: 'MPREb_kleiber', confidence: 0.991, matched: true }],
      timestamp: Date.now() / 1000,
    },
  ];

  await page.routeWebSocket('**/socket.io/**', (ws) => {
    ws.send('0{"sid":"stub-sid","upgrades":[],"pingInterval":25000,"pingTimeout":20000,"maxPayload":1000000}');
    ws.onMessage((raw) => {
      const msg = String(raw);
      if (msg === '40') {
        ws.send('40{"sid":"ns-sid"}');
      } else if (msg === '2') {
        ws.send('3');
      }
    });
  });
  await page.route('**/api/preview/stream/**', (route) => route.fulfill({ contentType: 'audio/wav', body: fixtureWav }));
  await page.route('**/api/static/stream/**', (route) => route.fulfill({ contentType: 'audio/wav', body: fixtureWav }));

  await page.route('**/api/**', async (route) => {
    const req = route.request();
    const url = new URL(req.url());
    const path = decodeURIComponent(url.pathname);
    const origParam = url.searchParams.get('original') === '1' || preferOriginal;

    if (path === '/api/auth/state') {
      return route.fulfill({
        json: {
          requires_login: true,
          user: { id: 'classic-qa', username: 'classic-qa', display_name: 'Classic QA', role: 'admin', has_password: true },
        },
      });
    }
    if (path === '/api/components') {
      return route.fulfill({
        json: {
          version: '1.0.0',
          components: [
            { id: 'soundsible-base', name: 'Soundsible Base', description: '', version: '1.0.0', installed: true, enabled: true, required: true, has_data: true, used_by_account: true, can_manage: false, release_asset_name: '' },
            { id: 'soundsible-main', name: 'Soundsible', description: '', version: '1.0.0', installed: true, enabled: true, required: false, has_data: false, used_by_account: true, can_manage: true, release_asset_name: '' },
            { id: 'soundsible-classic', name: 'Soundsible Classic', description: '', version: '1.0.0', installed: true, enabled: true, required: false, has_data: true, used_by_account: true, can_manage: true, release_asset_name: '' },
          ],
          links: { classic: '/classic/', main: '/player/' },
        },
      });
    }
    if (path === '/api/settings/volume-leveling') {
      return route.fulfill({ json: { status: 'ok' } });
    }
    if (path === '/api/classic/preferences') {
      if (req.method() === 'PUT') {
        const body = req.postDataJSON() as { title_language_mode?: string; developer_traces?: boolean };
        if (body.title_language_mode) preferOriginal = body.title_language_mode === 'original';
        if (typeof body.developer_traces === 'boolean') devTraces = body.developer_traces;
      }
      return route.fulfill({
        json: { title_language_mode: preferOriginal ? 'original' : 'app', developer_traces: devTraces },
      });
    }
    if (path === '/api/classic/home') {
      return route.fulfill({
        json: {
          periods: [{ epoch: 'Classical', composer_count: 12, portrait_url: null, lead_composer_id: 'composer:beethoven' }],
          genres: ['Orchestral', 'Chamber', 'Keyboard', 'Vocal', 'Stage'],
          composers: [COMPOSER_BEETHOVEN],
          essential_works: [workB5(origParam)],
          recent_history: [],
        },
      });
    }
    if (path === '/api/classic/composers') {
      return route.fulfill({
        json: { epochs: ['Baroque', 'Classical', 'Romantic'], composers: [COMPOSER_BEETHOVEN] },
      });
    }
    if (path === '/api/classic/composers/composer:beethoven') {
      return route.fulfill({
        json: { ...COMPOSER_BEETHOVEN, work_count: 1, genres: [{ genre: 'Orchestral', count: 1 }], works: [workB5(origParam)] },
      });
    }
    if (path === '/api/classic/composers/composer:beethoven/works') {
      return route.fulfill({ json: { works: [workB5(origParam)], total: 1, offset: 0 } });
    }
    if (path === '/api/classic/search') {
      return route.fulfill({
        json: {
          query: url.searchParams.get('q') || '',
          composers: [COMPOSER_BEETHOVEN],
          works: [workB5(origParam)],
          performers: [],
        },
      });
    }
    if (path === '/api/classic/works/work:beethoven-symphony-5/interpretations') {
      return route.fulfill({
        json: {
          work_id: 'work:beethoven-symphony-5',
          queries: ['Beethoven Op. 67'],
          recordings: [REC_KLEIBER, REC_UNRESOLVED],
          total_albums_examined: 2,
        },
      });
    }
    if (path === '/api/classic/works/work:beethoven-symphony-5') {
      return route.fulfill({ json: workB5(origParam) });
    }
    if (path === '/api/classic/recordings/rec:kleiber-5') {
      return route.fulfill({
        json: {
          work: workB5(origParam),
          recording: REC_KLEIBER,
          resolution: null,
          traces,
        },
      });
    }
    if (path === '/api/classic/recordings/rec:kleiber-5/resolve') {
      return route.fulfill({
        json: {
          recording_id: 'rec:kleiber-5',
          work_id: 'work:beethoven-symphony-5',
          status: 'playable',
          source_kind: 'ytmusic_album',
          movements: [
            { position: 1, title: 'I. Allegro con brio', attacca_next: false, duration: 180, video_id: 'ytBeeth0001', verified: true },
            { position: 2, title: 'II. Andante con moto', attacca_next: false, duration: 180, video_id: 'ytBeeth0002', verified: true },
            { position: 3, title: 'III. Scherzo. Allegro', attacca_next: true, duration: 180, video_id: 'ytBeeth0003', verified: true },
            { position: 4, title: 'IV. Allegro', attacca_next: false, duration: 180, video_id: 'ytBeeth0004', verified: true },
          ],
          choices: [],
          trace_id: 'tr:demo-1',
        },
      });
    }
    if (path === '/api/classic/recordings/rec:unres-5/resolve') {
      return route.fulfill({
        json: {
          recording_id: 'rec:unres-5',
          work_id: 'work:beethoven-symphony-5',
          status: 'unresolved',
          source_kind: 'abstained',
          movements: [],
          choices: [
            { id: 'alternate_release', number: 1, available: false, releases: [] },
            { id: 'missing_movements_only', number: 2, available: false, missing_movements: [] },
            { id: 'other_interpretations', number: 3, available: true, interpretations: [{ recording_id: 'rec:kleiber-5', performers_summary: 'Carlos Kleiber', year: 1975, label: 'DG', completeness: 'complete', status: 'playable' }] },
            { id: 'whole_work_video', number: 4, available: true, warning: 'Different source — may be a different performance.' },
            { id: 'movement_by_movement', number: 5, available: true, warning: 'May mix different performances. Each movement is tagged verified or unverified.' },
            { id: 'unavailable', number: 6, available: true, retry_after_sec: 300 },
          ],
          trace_id: 'tr:demo-unres',
        },
      });
    }
    if (path === '/api/classic/recordings/rec:unres-5/resolve-choice') {
      const body = (req.postDataJSON() || {}) as { choice?: string };
      const isWholeWork = body.choice === 'whole_work_video';
      const choiceTrace = {
        trace_id: isWholeWork ? 'tr:demo-whole' : 'tr:demo-mixed',
        kind: 'q2_choice_taken',
        work_id: 'work:beethoven-symphony-5',
        recording_id: 'rec:unres-5',
        outcome: 'playable',
        reason: isWholeWork ? 'Listener selected whole_work_video' : 'Listener selected movement_by_movement',
        sources_tried: [isWholeWork ? 'youtube:whole_work' : 'youtube:per_movement:1'],
        candidates: [{ movement_position: 1, score: 0.91, verified: !isWholeWork }],
        choice_taken: { choice: body.choice || 'movement_by_movement' },
        timestamp: Date.now() / 1000,
      };
      traces.unshift(choiceTrace);
      return route.fulfill({
        json: {
          recording_id: 'rec:unres-5',
          work_id: 'work:beethoven-symphony-5',
          status: 'playable',
          source_kind: isWholeWork ? 'whole_work_video' : 'movement_by_movement',
          mixed_performance_warning: !isWholeWork,
          source_warning: isWholeWork
            ? 'Different source — may be a different performance.'
            : 'May mix different performances. Each movement is tagged verified or unverified.',
          movements: [
            {
              position: 1,
              title: isWholeWork ? 'Symphony No. 5 (Whole Work)' : 'I. Allegro con brio',
              attacca_next: false,
              duration: 180,
              video_id: isWholeWork ? 'ytWhole0001' : 'ytMixed0001',
              verified: !isWholeWork,
              source_kind: isWholeWork ? 'whole_work_video' : 'movement_by_movement',
            },
          ],
          trace_id: choiceTrace.trace_id,
        },
      });
    }
    if (path === '/api/classic/library') {
      return route.fulfill({ json: library() });
    }
    if (path === '/api/classic/library/save') {
      const body = req.postDataJSON() as { kind: string; item?: ReturnType<typeof workB5>; id?: string };
      if (body.kind === 'work' && req.method() === 'POST' && body.item) savedWorks.unshift(body.item);
      if (body.kind === 'work' && req.method() === 'DELETE') savedWorks.splice(savedWorks.findIndex((w) => w.id === body.id), 1);
      if (body.kind in savedOther) {
        const list = savedOther[body.kind as keyof typeof savedOther];
        if (req.method() === 'POST' && body.item) list.unshift(body.item);
        if (req.method() === 'DELETE') list.splice(list.findIndex((entry) => entry.id === body.id), 1);
      }
      return route.fulfill({ json: { status: 'ok', library: library() } });
    }
    if (path === '/api/classic/library/playlists' && req.method() === 'POST') {
      const body = req.postDataJSON() as { name: string };
      const created = { id: 'cpl:1', name: body.name, description: '', items: [] };
      playlists.push(created);
      return route.fulfill({ status: 201, json: created });
    }
    if (path === '/api/classic/import/soundsible') {
      if (req.method() === 'GET') {
        return route.fulfill({
          json: {
            works: [
              {
                work_id: 'work:beethoven-symphony-5',
                title: 'Symphony No. 5 in C minor, Op. 67',
                composer: COMPOSER_BEETHOVEN,
                recording: { ...REC_KLEIBER, source: 'local', performers_summary: 'Local Beethoven 5' },
                match_reasons: ['c4_tags'],
                work: workB5(origParam),
              },
            ],
            playlists: [{ name: 'Imported Evenings', items: [] }],
            tracks_scanned: 10,
            matched_tracks: 4,
          },
        });
      }
      if (!savedWorks.some((w) => w.id === 'work:beethoven-symphony-5')) savedWorks.push(workB5(origParam));
      return route.fulfill({ json: { status: 'imported', imported_works: 1, imported_recordings: 1, imported_playlists: 1 } });
    }
    if (path === '/api/classic/traces') {
      return route.fulfill({ json: { traces } });
    }
    if (path === '/api/preview/prefetch' || path === '/api/preview/status') {
      const body = (req.postDataJSON() || {}) as { video_ids?: string[] };
      const prep = Object.fromEntries((body.video_ids || []).map((id) => [id, { state: 'ready' }]));
      return route.fulfill({ json: { preparation: prep } });
    }
    return route.fulfill({ json: {} });
  });

  await page.addInitScript(() => {
    localStorage.clear();
    localStorage.setItem('lang', 'en');
  });
}

test.describe('Soundsible Classic Shared-Shell E2E', () => {
  test.beforeEach(async ({ page }) => {
    await installClassicMocks(page);
  });

  test('boots cleanly inside shared shell, passes WCAG AA, searches Op. 67, plays a recording & opens the work-grouped queue', async ({ page }) => {
    const errors: string[] = [];
    page.on('pageerror', (err) => errors.push(err.message));

    await page.goto('/player/classic.html');
    await expect(page.getByRole('heading', { name: 'Composers to start with' })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Essential works' })).toBeVisible();
    await expect(page.getByRole('link', { name: /Beethoven/ }).first()).toBeVisible();
    await expect(page.locator('[data-omni-meta]')).toContainText('Nothing playing');
    await expect(page.locator('[data-omni-meta]')).not.toContainText('Offline');
    await expect(page.getByRole('button', { name: 'Import from Soundsible' })).toHaveCount(0);

    const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21aa', 'wcag22aa']).analyze();
    expect(axe.violations).toEqual([]);

    // Navigate via shared shell navigation (Sidebar on desktop, TabBar on mobile)
    await page.getByRole('navigation').getByRole('link', { name: 'Search' }).first().click();
    const searchInput = page.getByPlaceholder('Composer, work, Op., BWV, K., performer…');
    await expect(searchInput).toBeVisible();
    await searchInput.fill('Op. 67');

    await expect(page.getByText('Symphony No. 5 in C minor, Op. 67')).toBeVisible();
    await page.getByText('Symphony No. 5 in C minor, Op. 67').click();

    await expect(page.getByRole('heading', { name: 'Symphony No. 5 in C minor, Op. 67' })).toBeVisible();
    await expect(page.getByText('Scherzo. Allegro')).toBeVisible();
    await expect(page.getByText('attacca')).toBeVisible();

    const kleiberCard = page.getByTestId('interpretation-card-rec:kleiber-5');
    // A recording's menu offers the same verbs as a song's, and its details.
    await kleiberCard.locator('[data-row-menu]').click();
    await expect(page.getByRole('button', { name: 'Play next' })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Add to queue' })).toBeVisible();
    await page.getByRole('button', { name: 'Recording details' }).click();
    await expect(page.getByRole('heading', { name: 'Symphony No. 5 in C minor, Op. 67' })).toBeVisible();
    await expect(page.getByRole('link', { name: 'Carlos Kleiber' })).toBeVisible();
    await page.goBack();

    // Pressing a recording plays it, as pressing a song does.
    await kleiberCard.locator('[data-row-main]').click();

    // Shared OmniBar carries Classical mode + work/movement metadata
    await openMiniPlayer(page, /^Classical:/);
    await expect(page.getByTestId('classic-stage-meta')).toContainText('Symphony No. 5 in C minor, Op. 67');

    // Expand Queue view and confirm work-grouped headings + Shuffle works
    await showPlayerPanel(page, 'queue');
    await expect(page.getByText('Beethoven — Symphony No. 5 in C minor, Op. 67')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Shuffle works' })).toBeVisible();
    await expect(page.locator('[data-now-playing-tile="queue"]').getByRole('button', { name: /IV\. Allegro/ })).toBeVisible();

    expect(errors).toEqual([]);
  });

  test('presents all Q2 choices with explicit warnings and Trace Inspector overlay', async ({ page }) => {
    await page.goto('/player/classic.html#/work/work:beethoven-symphony-5');
    await expect(page.getByRole('heading', { name: 'Symphony No. 5 in C minor, Op. 67' })).toBeVisible();

    const unresCard = page.getByTestId('interpretation-card-rec:unres-5');
    await unresCard.locator('[data-row-main]').click();

    const panel = page.getByTestId('q2-resolution-panel');
    await expect(panel).toBeVisible();
    await expect(panel.getByText('Look for one video of the whole work')).toBeVisible();
    await expect(panel.getByText('Look movement by movement')).toBeVisible();

    await panel.getByTestId('q2-choice-whole_work_video').getByRole('button', { name: 'Choose' }).click();
    await expect(panel.getByTestId('q2-status-notice')).toContainText('Different source');

    // Open Now Playing stage -> explicit warning notice is shown on the player stage too
    await openMiniPlayer(page, /^Classical:/);
    await expect(page.getByTestId('classic-stage-warning')).toContainText('Different source');

    // Open Trace Inspector overlay
    await page.locator('[data-player-surface-open]').getByRole('button', { name: 'Resolution traces' }).click();
    const inspector = page.getByTestId('classic-trace-inspector');
    await expect(inspector).toBeVisible();
    await expect(inspector.getByText(/Listener selected whole_work_video/i)).toBeVisible();
    await inspector.getByRole('button', { name: 'Close' }).click();
    await expect(inspector).toBeHidden();
  });

  test('saves a work, keeps playlists, imports from Soundsible and inherits shared Settings', async ({ page }) => {
    // Saving from the work header shows in the library at once.
    await page.goto('/player/classic.html#/work/work:beethoven-symphony-5');
    await page.getByRole('button', { name: 'Save to library' }).click();
    await expect(page.getByRole('button', { name: 'Remove from library' })).toHaveAttribute('aria-pressed', 'true');
    // A recording row holds its own ＋, named apart from the work's bookmark.
    const kleiber = page.getByTestId('interpretation-card-rec:kleiber-5');
    await kleiber.getByRole('button', { name: 'Save recording to library' }).click();
    await expect(kleiber.getByRole('button', { name: 'Recording in your library' })).toBeDisabled();
    await page.goto('/player/classic.html#/library');
    await expect(page.getByText('Symphony No. 5 in C minor, Op. 67')).toBeVisible();

    // A new playlist opens its own page.
    await page.getByRole('button', { name: /Playlists/ }).click();
    await page.getByRole('button', { name: 'New playlist' }).click();
    await page.getByPlaceholder('Playlist name').fill('Vienna Evening');
    await page.getByRole('button', { name: 'Create' }).click();
    await expect(page.getByRole('heading', { name: 'Vienna Evening' })).toBeVisible();

    // Read-only import lives in Settings.
    await page.goto('/player/classic.html#/settings/import');
    await page.getByRole('button', { name: 'Look for classical music' }).click();
    await expect(page.getByText('Looked at 10 songs: 4 are classical, in 1 works and 1 playlists.')).toBeVisible();
    await page.getByRole('button', { name: 'Import everything found' }).click();
    await expect(page.getByText(/Imported 1 works/)).toBeVisible();

    // Shared Appearance -> Light theme switches root data-theme cleanly without renamed titles
    await page.goto('/player/classic.html#/settings');
    await expect(page.getByText('Preferences')).toBeVisible();
    await expect(page.getByText('Library and system')).toBeVisible();
    await page.getByRole('button', { name: /Appearance/ }).click();
    await page.getByRole('radio', { name: 'Light' }).click();
    await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');

    // Shared About section exposes C14 cross-link to Soundsible
    await page.goto('/player/classic.html#/settings/about');
    await expect(page.getByRole('link', { name: 'Open in Soundsible' })).toHaveAttribute('href', '/player/');

    // Classic preferences: uses shared Match volume across songs row + original titles switch
    await page.goto('/player/classic.html#/settings/classic');
    await expect(page.getByRole('switch', { name: 'Match volume across songs' })).toBeVisible();
    await page.getByRole('button', { name: 'Original language' }).click();
    await page.goto('/player/classic.html#/work/work:beethoven-symphony-5');
    await expect(page.getByRole('heading', { name: 'Symphonie Nr. 5 c-Moll op. 67' })).toBeVisible();
  });
});
