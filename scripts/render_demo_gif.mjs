#!/usr/bin/env node
/**
 * Record the README hero demo GIF directly from the real Soundsible web player
 * using the deterministic Jamendo CC-BY showcase catalog (no network access).
 *
 * Choreography (zero overlaid labels — pure UI storytelling):
 *   1. Search & play: type "Josh Woodward" in Discover/Search, play Stickybee, open docked player
 *   2. Endless autoplay: open Queue showing Autoplay ON with automatically queued tracks
 *   3. Synced lyrics: switch to Lyrics and advance playback so the active line moves live
 *   4. Auto DJ + any device: switch to DJ mode (showing beat-matched route) and slide in the mobile UI
 *
 * Usage:
 *   node scripts/render_demo_gif.mjs              # renders dark & light into docs/images/
 *   node scripts/render_demo_gif.mjs --theme dark # renders dark only
 *
 * Downstream sync:
 *   The generated GIFs are used in three places: Soundsible's README.md,
 *   the Soundsible landing page (Arzuparreta/soundsible.github.io), and the
 *   personal landing page (Arzuparreta/Arzuparreta.github.io). After merging
 *   regenerated GIFs to main, update all three (see docs/internal/showcase/README.md).
 */
import { execFileSync, spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const UI_WEB = join(ROOT, 'ui_web');
const CATALOG_DIR = join(UI_WEB, 'showcase', 'catalog');
const OUT_DIR = join(ROOT, 'docs', 'images');

const require = createRequire(join(UI_WEB, 'package.json'));
const { chromium } = require('playwright');

const catalog = JSON.parse(readFileSync(join(CATALOG_DIR, 'catalog.json'), 'utf8'));
const tracks = catalog.tracks;
const albums = catalog.albums;
const artists = catalog.artists;

const library = (() => {
  const byAlbum = Map.groupBy(tracks.filter((row) => row.in_library), (row) => row.album_id);
  const rounds = Math.max(...[...byAlbum.values()].map((rows) => rows.length));
  return Array.from({ length: rounds }, (_, r) => [...byAlbum.values()].flatMap((rows) => rows[r] ?? [])).flat();
})();

const trackByTitle = (title) => {
  const found = tracks.find((row) => row.title === title);
  if (!found) throw new Error(`Showcase track not found: ${title}`);
  return found;
};

const STICKYBEE = trackByTitle('Stickybee');
const AUTOPLAY_PICKS = [
  'Already There',
  'Ambient Voyager',
  'Frequency',
  'Everybody On Your Block',
  'Crumbling Castle',
  'Heritage Place',
].map((title) => tracks.find((row) => row.title === title)).filter(Boolean);

const covers = new Map(albums.map((a) => [a.id, readFileSync(join(CATALOG_DIR, 'covers', `${a.id}.jpg`))]));
const artistImages = new Map(artists.map((a) => [a.id, readFileSync(join(CATALOG_DIR, 'artists', `${a.id}.jpg`))]));

const coverOf = (id) => {
  const row = tracks.find((t) => t.id === id);
  return row && covers.get(row.album_id);
};

const addedAt = (index) =>
  new Date(Date.UTC(2026, 8, 30) - index * 86_400_000).toISOString().replace(/Z$/, '');

const asTrack = (row, index = 0) => ({
  id: row.id,
  title: row.title,
  artist: row.artist,
  album: row.album,
  album_artist: row.album_artist,
  year: row.year,
  genre: row.genre,
  duration: row.duration,
  added_at: addedAt(index),
  artwork_revision: 'showcase',
  artwork_width: 500,
  artwork_height: 500,
  audio_quality: 'lossy',
});

function syncedLyrics(row) {
  if (!row.lyrics) return null;
  const lines = row.lyrics.split('\n').map((l) => l.trim()).filter(Boolean);
  // Tight cadence around t=40..54s so lyrics advance smoothly across multiple lines in Act 3.
  const start = 30;
  const step = 2.4;
  const stamp = (seconds) =>
    `${String(Math.floor(seconds / 60)).padStart(2, '0')}:${(seconds % 60).toFixed(2).padStart(5, '0')}`;
  return lines.map((line, idx) => `[${stamp(start + idx * step)}]${line}`).join('\n');
}

const silences = new Map();
function silence(seconds) {
  let wav = silences.get(seconds);
  if (wav) return wav;
  const samples = 8000 * seconds;
  wav = Buffer.alloc(44 + samples, 0x80);
  wav.write('RIFF', 0); wav.writeUInt32LE(wav.length - 8, 4); wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(8000, 24); wav.writeUInt32LE(8000, 28); wav.writeUInt16LE(1, 32);
  wav.writeUInt16LE(8, 34); wav.write('data', 36); wav.writeUInt32LE(samples, 40);
  silences.set(seconds, wav);
  return wav;
}

function serveStream(route, body) {
  const range = route.request().headers().range?.match(/bytes=(\d+)-(\d*)/);
  const headers = { 'Content-Type': 'audio/wav', 'Accept-Ranges': 'bytes' };
  if (!range) return route.fulfill({ status: 200, headers, body });
  const start = Number(range[1]);
  const end = range[2] ? Math.min(Number(range[2]), body.length - 1) : body.length - 1;
  return route.fulfill({
    status: 206,
    headers: { ...headers, 'Content-Range': `bytes ${start}-${end}/${body.length}` },
    body: body.subarray(start, end + 1),
  });
}

function catalogSearch(query) {
  const q = query.trim().toLowerCase();
  if (!q) return { query, items: [], sections: [] };
  const artist = artists.find((a) => a.name.toLowerCase().includes(q));
  if (!artist) return { query, items: [], sections: [] };

  // Put Stickybee first, then one song per album so every row shows a distinct cover.
  const byAlbum = Map.groupBy(
    tracks.filter((t) => t.artist === artist.name && t.id !== STICKYBEE.id),
    (t) => t.album_id,
  );
  const distinctAlbumSongs = [...byAlbum.values()].map((rows) => rows[0]).filter(Boolean);
  const artistSongs = [STICKYBEE, ...distinctAlbumSongs.slice(0, 6)];

  const songs = artistSongs.map((row) => ({
    id: row.in_library ? row.id : `youtube:${row.id}`,
    track_id: row.in_library ? row.id : undefined,
    type: 'track',
    source: row.in_library ? 'library' : 'youtube',
    title: row.title,
    artist: row.artist,
    album: row.album,
    duration: row.duration,
    cover: `/api/showcase/album/${row.album_id}`,
    action_state: { in_library: Boolean(row.in_library), playable: true, downloadable: !row.in_library },
  }));

  const records = albums.filter((a) => a.artist === artist.name).map((a) => ({
    id: `deezer:album:${a.id}`,
    type: 'album',
    source: 'deezer',
    title: a.title,
    artist: a.artist,
    subtitle: String(a.year),
    cover: `/api/showcase/album/${a.id}`,
    external_ids: { deezer_album_id: a.id },
  }));

  const top = {
    id: `deezer:artist:${artist.id}`,
    type: 'artist',
    source: 'deezer',
    title: artist.name,
    cover: `/api/showcase/artist/${artist.id}`,
    external_ids: { deezer_artist_id: artist.id },
  };

  return {
    query,
    top_result: top.id,
    items: [top, ...songs, ...records],
    sections: [
      { id: 'top', layout: 'hero', item_ids: [top.id], total: 1 },
      { id: 'songs', layout: 'rows', item_ids: songs.map((s) => s.id), total: songs.length },
      { id: 'albums', layout: 'grid', item_ids: records.map((r) => r.id), total: records.length },
    ],
  };
}

function listeningPlanItems(intent) {
  const bpms = [122, 123, 121, 124, 120, 122];
  const keys = ['A', 'A', 'E', 'D', 'A', 'E'];
  const techniques = ['long_blend', 'bass_swap', 'filter_blend', 'long_blend', 'bass_swap', 'long_blend'];
  return AUTOPLAY_PICKS.map((row, idx) => ({
    id: row.id,
    track_id: row.id,
    title: row.title,
    artist: row.artist,
    album: row.album,
    duration: row.duration,
    cover: `/api/showcase/album/${row.album_id}`,
    source: 'library',
    source_pool: idx % 2 === 0 ? 'local' : 'related',
    recommendation_identity: `music:track:${row.id}`,
    recommendation_source: intent,
    score: 0.94 - idx * 0.03,
    analysis: {
      duration: row.duration,
      bpm: bpms[idx % bpms.length],
      key: keys[idx % keys.length],
      mode: 'minor',
      confidence: 0.92,
      analysed: true,
      bar_seconds: 1.96,
    },
    transition: {
      technique: techniques[idx % techniques.length],
      out_cue: Math.max(90, row.duration - 28),
      in_cue: 12,
      overlap_seconds: 16,
      overlap_bars: 8,
      playback_rate: 1.0,
      score: 0.91,
      confidence: 0.9,
      fallback: false,
      sync: {
        out_period: 0.49,
        in_period: 0.49,
        phase_tolerance_ms: 15,
        grid_source: 'measured',
        alignment: 'bars',
      },
    },
  }));
}

async function installMockEngine(page, theme, { initialPlaying = false } = {}) {
  await page.routeWebSocket('**/socket.io/**', (socket) => socket.close());
  await page.route('**/socket.io/**', (route) => route.abort());
  await page.route('**/api/**', async (route) => {
    const url = new URL(route.request().url());
    const path = url.pathname;
    const json = (body) =>
      route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });

    if (path.startsWith('/api/static/stream/')) {
      const row = tracks.find((t) => t.id === decodeURIComponent(path.slice('/api/static/stream/'.length)));
      return serveStream(route, silence(row?.duration ?? 180));
    }
    if (path.startsWith('/api/static/cover/')) {
      const body = coverOf(decodeURIComponent(path.slice('/api/static/cover/'.length)));
      return body ? route.fulfill({ contentType: 'image/jpeg', body }) : route.fulfill({ status: 404 });
    }
    if (path.startsWith('/api/showcase/artist/')) {
      const body = artistImages.get(path.slice('/api/showcase/artist/'.length));
      return body ? route.fulfill({ contentType: 'image/jpeg', body }) : route.fulfill({ status: 404 });
    }
    if (path.startsWith('/api/showcase/album/')) {
      const body = covers.get(path.slice('/api/showcase/album/'.length));
      return body ? route.fulfill({ contentType: 'image/jpeg', body }) : route.fulfill({ status: 404 });
    }
    const lyricsMatch = path.match(/^\/api\/library\/tracks\/([^/]+)\/lyrics$/);
    if (lyricsMatch) {
      const row = tracks.find((t) => t.id === decodeURIComponent(lyricsMatch[1]));
      const synced = row && syncedLyrics(row);
      return json(
        synced
          ? { status: 'ready', synced, plain: row.lyrics, instrumental: false, cached: true }
          : { status: 'not_found', synced: null, plain: null, instrumental: false, cached: true },
      );
    }

    switch (path) {
      case '/api/auth/state':
        return json({
          requires_login: true,
          user: { id: 'showcase', username: 'alex', display_name: 'Alex', role: 'admin', has_password: true },
        });
      case '/api/library':
        return json({ tracks: library.map(asTrack), playlists: {}, settings: {}, podcast_subscriptions: [] });
      case '/api/library/saved-entities':
        return json({ entities: [] });
      case '/api/library/favourites':
        return json([]);
      case '/api/library/saved':
        return json({ saved: [] });
      case '/api/library/artists':
        return json({ artists: [] });
      case '/api/library/genres':
        return json({ genres: [] });
      case '/api/library/years':
        return json({ years: [] });
      case '/api/downloader/queue':
      case '/api/downloader/queue/status':
        return json({ queue: [], is_processing: false, logs: [] });
      case '/api/downloader/config':
        return json({ quality: 'high', auto_update_ytdlp: false });
      case '/api/discovery/settings':
        return json({ learning_enabled: true, autoplay_enabled: true });
      case '/api/discovery/music/feed':
        return json({ items: [], sections: [], browse_sections: [] });
      case '/api/discovery/music/plan':
        return json({
          items: listeningPlanItems('autoplay'),
          plan: { intent: 'autoplay', profile: 'balanced' },
          transitions: [],
        });
      case '/api/discovery/music/dj-plan':
        return json({
          items: listeningPlanItems('auto_mode'),
          requests: [],
          pool_counts: { local: 4, related: 2 },
          current_analysis: {
            duration: STICKYBEE.duration,
            bpm: 122,
            key: 'A',
            mode: 'minor',
            confidence: 0.94,
            analysed: true,
            bar_seconds: 1.96,
          },
        });
      case '/api/discovery/music/dj-transition':
        return json({
          transition: listeningPlanItems('auto_mode')[0].transition,
        });
      case '/api/devices':
        return json({
          devices: [
            { device_id: 'showcase-device', name: 'Desktop Browser', form_factor: 'desktop', online: true },
            { device_id: 'showcase-phone', name: 'Phone', form_factor: 'phone', online: true },
          ],
          server_now_ms: Date.now(),
        });
      case '/api/paired-devices':
      case '/api/pairing/sessions':
        return json({ devices: [], sessions: [] });
      case '/api/playback/state':
        if (route.request().method() !== 'GET') return json({ status: 'ok' });
        if (!initialPlaying) return json({ device_id: 'showcase-device', session: null });
        {
          const idx = library.indexOf(STICKYBEE);
          const context = { id: 'library', kind: 'library', label: 'Your library', destination: '/' };
          return json({
            device_id: 'showcase-device',
            device_name: 'Soundsible Web',
            track_id: STICKYBEE.id,
            track: asTrack(STICKYBEE, idx),
            position_sec: 48,
            is_playing: false,
            updated_at: Date.now() / 1000,
            session: {
              v: 1,
              mode: 'now_playing',
              queue: [
                { ...asTrack(STICKYBEE, idx), queueId: `q-${STICKYBEE.id}`, queueLane: 'context', queueSource: 'library', queueContext: context, queueContextIndex: idx },
              ],
              index: 0,
              shuffle: false,
              repeat: 'off',
              radio: { active: false, seedId: null },
              auto: null,
            },
          });
        }
      case '/api/catalog/search':
        return json(catalogSearch(url.searchParams.get('q') ?? ''));
      case '/api/catalog/resolve':
        return json({ track: asTrack(STICKYBEE, 0), track_id: STICKYBEE.id });
    }
    return json({});
  });

  await page.addInitScript(({ theme }) => {
    localStorage.clear();
    localStorage.setItem('lang', 'en');
    localStorage.setItem('theme', theme);
    localStorage.setItem('soundsible:interface-size', 'normal');
    localStorage.setItem('device_id', 'showcase-device');
  }, { theme });
}

function startDevServer(port) {
  const proc = spawn('npm', ['run', 'dev', '--', '--host', '127.0.0.1', '--port', String(port), '--strictPort'], {
    cwd: UI_WEB,
    env: { ...process.env, SOUNDSIBLE_DEV_ENGINE: 'http://127.0.0.1:9' },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Vite dev server start timeout')), 30_000);
    const onData = (chunk) => {
      const text = chunk.toString();
      if (text.includes(`http://127.0.0.1:${port}`)) {
        clearTimeout(timeout);
        resolve(proc);
      }
    };
    proc.stdout.on('data', onData);
    proc.stderr.on('data', onData);
    proc.on('exit', (code) => {
      clearTimeout(timeout);
      reject(new Error(`Vite dev server exited early (${code})`));
    });
  });
}

async function captureMobileFrame(browser, baseUrl, theme) {
  const context = await browser.newContext({
    viewport: { width: 390, height: 780 },
    deviceScaleFactor: 1,
    colorScheme: theme,
  });
  const page = await context.newPage();
  await installMockEngine(page, theme, { initialPlaying: true });
  await page.goto(`${baseUrl}/player/#/songs`);
  await page.waitForSelector('#startup-screen', { state: 'detached', timeout: 20_000 });
  const omni = page.locator('[data-omni-player]');
  await omni.waitFor({ state: 'visible', timeout: 15_000 });
  const playBtn = omni.getByRole('button', { name: 'Play' });
  if (await playBtn.isVisible().catch(() => false)) {
    await playBtn.click();
    await omni.getByRole('button', { name: 'Pause' }).waitFor({ state: 'visible', timeout: 5_000 }).catch(() => {});
  }
  await page.waitForTimeout(300);
  const png = await page.screenshot({ type: 'png' });
  await context.close();
  return `data:image/png;base64,${png.toString('base64')}`;
}

async function injectOverlays(page, mobileDataUrl, theme) {
  await page.evaluate(({ mobileDataUrl, theme }) => {
    const style = document.createElement('style');
    style.textContent = `
      #demo-cursor {
        position: fixed;
        left: 0; top: 0;
        width: 24px; height: 24px;
        pointer-events: none;
        z-index: 999999;
        transform: translate3d(-100px, -100px, 0);
        filter: drop-shadow(0 2px 4px rgba(0,0,0,0.45));
      }
      #demo-ripple {
        position: fixed;
        left: 0; top: 0;
        width: 30px; height: 30px;
        margin-left: -15px; margin-top: -15px;
        border-radius: 50%;
        border: 2px solid #f97a12;
        background: rgba(249, 122, 18, 0.22);
        pointer-events: none;
        z-index: 999998;
        opacity: 0;
        transform: scale(0.4);
      }
      #demo-phone {
        position: fixed;
        left: 598px;
        top: 185px;
        width: 244px;
        padding: 6px;
        border: 2px solid ${theme === 'light' ? '#7b7c82' : '#55565a'};
        border-radius: 36px;
        background: #08090a;
        box-shadow: 0 20px 38px rgba(0,0,0,0.48), 0 4px 10px rgba(0,0,0,0.34), inset 0 0 0 2px #18191b;
        z-index: 999990;
        pointer-events: none;
        transform: translate3d(0, 660px, 0);
        opacity: 0;
      }
      #demo-phone .screen {
        position: relative;
        overflow: hidden;
        border-radius: 29px;
        background: ${theme === 'light' ? '#fcfbfc' : '#131215'};
      }
      #demo-phone .status {
        position: relative;
        height: 28px;
        color: ${theme === 'light' ? '#171719' : '#f5f5f5'};
        background: ${theme === 'light' ? 'linear-gradient(90deg, #fcfbfc, #fcfaf8)' : 'linear-gradient(90deg, #131215, #191514)'};
        font: 600 9px/1 -apple-system, BlinkMacSystemFont, sans-serif;
      }
      #demo-phone .time { position: absolute; left: 17px; top: 10px; }
      #demo-phone .cam {
        position: absolute; left: 50%; top: 7px;
        width: 56px; height: 14px;
        transform: translateX(-50%);
        border-radius: 16px; background: #000;
      }
      #demo-phone img { display: block; width: 100%; height: auto; }
    `;
    document.head.appendChild(style);

    const cursor = document.createElement('div');
    cursor.id = 'demo-cursor';
    cursor.innerHTML = `<svg viewBox="0 0 24 24" width="24" height="24" fill="none">
      <path d="M5 3L19 12.2L12.1 13.7L9.3 20.2L5 3Z" fill="#ffffff" stroke="#111111" stroke-width="1.6" stroke-linejoin="round"/>
    </svg>`;
    document.body.appendChild(cursor);

    const ripple = document.createElement('div');
    ripple.id = 'demo-ripple';
    document.body.appendChild(ripple);

    const phone = document.createElement('div');
    phone.id = 'demo-phone';
    phone.innerHTML = `
      <div class="screen">
        <div class="status"><span class="time">9:41</span><span class="cam"></span></div>
        <img src="${mobileDataUrl}" alt="" />
      </div>
    `;
    document.body.appendChild(phone);
  }, { mobileDataUrl, theme });
}

async function recordTheme(browser, baseUrl, theme) {
  const workDir = mkdtempSync(join(tmpdir(), `soundsible-demo-${theme}-`));
  const framesDir = join(workDir, 'frames');
  mkdirSync(framesDir, { recursive: true });

  const mobileDataUrl = await captureMobileFrame(browser, baseUrl, theme);

  const context = await browser.newContext({
    viewport: { width: 1280, height: 760 },
    deviceScaleFactor: 1,
    colorScheme: theme,
  });
  const page = await context.newPage();
  await installMockEngine(page, theme, { initialPlaying: false });

  await page.goto(`${baseUrl}/player/#/search`);
  await page.waitForSelector('#startup-screen', { state: 'detached', timeout: 20_000 });
  await page.waitForTimeout(350);
  await injectOverlays(page, mobileDataUrl, theme);

  let frameNum = 0;
  let cursorX = 640;
  let cursorY = 380;

  const snap = async () => {
    const file = join(framesDir, `frame-${String(frameNum++).padStart(4, '0')}.png`);
    await page.screenshot({ path: file, type: 'png' });
  };

  const setCursor = async (x, y) => {
    cursorX = x;
    cursorY = y;
    await page.evaluate(([cx, cy]) => {
      const el = document.getElementById('demo-cursor');
      if (el) el.style.transform = `translate3d(${cx}px, ${cy}px, 0)`;
    }, [x, y]);
    await page.mouse.move(x, y);
  };

  const ease = (t) => (t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2);

  const glideTo = async (targetX, targetY, steps = 8) => {
    const startX = cursorX;
    const startY = cursorY;
    for (let i = 1; i <= steps; i++) {
      const p = ease(i / steps);
      await setCursor(startX + (targetX - startX) * p, startY + (targetY - startY) * p);
      await snap();
    }
  };

  const hold = async (frames) => {
    for (let i = 0; i < frames; i++) {
      await page.waitForTimeout(45);
      await snap();
    }
  };

  const clickAt = async (x, y) => {
    await glideTo(x, y, 7);
    await page.evaluate(([cx, cy]) => {
      const r = document.getElementById('demo-ripple');
      if (r) {
        r.style.left = `${cx}px`;
        r.style.top = `${cy}px`;
        r.style.opacity = '0.9';
        r.style.transform = 'scale(0.65)';
      }
    }, [x, y]);
    await page.mouse.click(x, y);
    await snap();
    await page.evaluate(() => {
      const r = document.getElementById('demo-ripple');
      if (r) {
        r.style.opacity = '0';
        r.style.transform = 'scale(1.4)';
      }
    });
    await snap();
  };

  const centerOf = async (locator) => {
    await locator.waitFor({ state: 'visible', timeout: 15_000 });
    const box = await locator.boundingBox();
    if (!box) throw new Error('Target element has no bounding box');
    return [box.x + box.width / 2, box.y + box.height / 2];
  };

  // --- ACT 1: Search & instant play ---
  await setCursor(520, 260);
  await hold(4);

  const searchInput = page.locator('input[type="search"], input[placeholder*="Search" i]').first();
  const [sx, sy] = await centerOf(searchInput);
  await clickAt(sx, sy);

  const query = 'Josh Woodward';
  for (let i = 0; i < query.length; i++) {
    await page.keyboard.type(query[i]);
    if (i % 2 === 1 || i === query.length - 1) await snap();
  }
  await page.waitForSelector('text=Stickybee', { timeout: 15_000 });
  await hold(7);

  // Click Stickybee song row to play immediately
  const stickyRow = page.getByText('Stickybee', { exact: true }).first();
  const [tx, ty] = await centerOf(stickyRow);
  await clickAt(tx, ty);
  await page.waitForSelector('[data-omni-player]', { state: 'visible', timeout: 10_000 });
  await page.waitForTimeout(250);
  await hold(5);

  // Open the docked right player panel
  const playerTrigger = page.locator('[data-omni-player]').getByRole('button', { name: /NORMAL|Stickybee/i }).first();
  const [px, py] = await centerOf(playerTrigger);
  await clickAt(px, py);
  await page.waitForSelector('[data-player-surface-open]', { state: 'visible', timeout: 10_000 });
  await page.waitForTimeout(300);

  // Seek Stickybee to ~40s via the real store so progress bar and lyrics sit mid-song
  await page.evaluate(async () => {
    const mod = await import(/* @vite-ignore */ '/player/src/stores/index.ts');
    mod.actions.seek(40);
  });
  await hold(10);

  // --- ACT 2: Endless Autoplay (open Queue showing Autoplay ON + trigger endless Radio queue) ---
  const queueBtn = page.locator('[data-compact-list-toggle]').first();
  const [qx, qy] = await centerOf(queueBtn);
  await clickAt(qx, qy);
  await page.waitForTimeout(300);
  await hold(8);

  // Click the Radio button in the compact dock to populate endless similar tracks live in the queue
  const radioBtn = page.locator('[data-compact-dock] button[aria-label*="radio" i]').first();
  if (await radioBtn.isVisible().catch(() => false)) {
    const [radX, radY] = await centerOf(radioBtn);
    await clickAt(radX, radY);
    await page.waitForTimeout(450);
  }
  await hold(18);

  // --- ACT 3: Synced Lyrics (live active line advancing) ---
  const lyricsBtn = page.locator('[data-compact-lyrics-toggle]').first();
  const [lx, ly] = await centerOf(lyricsBtn);
  await clickAt(lx, ly);
  await page.locator('[data-compact-lyrics]').waitFor({ state: 'visible', timeout: 10_000 });
  await page.waitForTimeout(250);

  // Step playback cleanly across 3 lyric lines so the highlight visibly advances in sync!
  const lyricTimes = [
    40.0, 40.4, 40.8, 41.2, 41.6, 42.0,
    42.6, 43.0, 43.4, 43.8, 44.2, 44.6,
    45.2, 45.6, 46.0, 46.4, 46.8, 47.2,
    47.8, 48.2, 48.6, 49.0,
  ];
  for (const sec of lyricTimes) {
    await page.evaluate(async (t) => {
      const mod = await import(/* @vite-ignore */ '/player/src/stores/index.ts');
      mod.actions.seek(t);
    }, sec);
    await page.waitForTimeout(55);
    await snap();
  }

  // --- ACT 4: Auto DJ + Any Device (Mobile UI sliding in) ---
  const djBtn = page.locator('[data-player-surface-open]').getByRole('tab', { name: /\bDJ\b/i }).first();
  const [dx, dy] = await centerOf(djBtn);
  await clickAt(dx, dy);
  await page.waitForTimeout(550);

  // Open DJ Route list if the toggle is present, otherwise show the DJ booth directly
  const routeToggle = page.locator('[data-compact-list-toggle]').first();
  if (await routeToggle.isVisible().catch(() => false)) {
    const [rx, ry] = await centerOf(routeToggle);
    await clickAt(rx, ry);
    await page.waitForTimeout(350);
  }
  await hold(10);

  // Park mouse safely away from interactive controls and fade the pointer out
  await page.mouse.move(10, 10);
  await page.evaluate(() => {
    const el = document.getElementById('demo-cursor');
    if (el) el.style.opacity = '0';
  });

  // Glide the synced Mobile phone frame smoothly up from the bottom
  const slideSteps = 10;
  for (let i = 1; i <= slideSteps; i++) {
    const p = 1 - Math.pow(1 - i / slideSteps, 3); // easeOutCubic
    const offsetY = Math.round(660 * (1 - p));
    const opacity = Math.min(1, p * 1.4);
    await page.evaluate(([oy, op]) => {
      const ph = document.getElementById('demo-phone');
      if (ph) {
        ph.style.transform = `translate3d(0, ${oy}px, 0)`;
        ph.style.opacity = String(op);
      }
    }, [offsetY, opacity]);
    await snap();
  }

  // Hold the hero Desktop DJ + Mobile frame before looping cleanly
  await hold(22);

  await context.close();

  // Encode palette-optimized GIF with FFmpeg
  mkdirSync(OUT_DIR, { recursive: true });
  const outGif = join(OUT_DIR, `demo-${theme}.gif`);
  const palette = join(workDir, 'palette.png');

  execFileSync('ffmpeg', [
    '-y',
    '-framerate', '12',
    '-i', join(framesDir, 'frame-%04d.png'),
    '-vf', 'scale=960:-1:flags=lanczos,palettegen=max_colors=128:stats_mode=diff',
    palette,
  ], { stdio: 'inherit' });

  execFileSync('ffmpeg', [
    '-y',
    '-framerate', '12',
    '-i', join(framesDir, 'frame-%04d.png'),
    '-i', palette,
    '-lavfi', 'scale=960:-1:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle',
    '-loop', '0',
    outGif,
  ], { stdio: 'inherit' });

  const bytes = statSync(outGif).size;
  rmSync(workDir, { recursive: true, force: true });
  console.log(`Generated ${outGif} (${frameNum} frames, ${(bytes / (1024 * 1024)).toFixed(2)} MB)`);
  return { outGif, bytes, frameNum };
}

const args = process.argv.slice(2);
const themeIdx = args.indexOf('--theme');
const themes = themeIdx !== -1 && args[themeIdx + 1] ? [args[themeIdx + 1]] : ['dark', 'light'];
const PORT = 4179;

const server = await startDevServer(PORT);
const browser = await chromium.launch();
try {
  for (const theme of themes) {
    await recordTheme(browser, `http://127.0.0.1:${PORT}`, theme);
  }
} finally {
  await browser.close();
  server.kill('SIGTERM');
}
