import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { ProgramTransportEvent } from '../lib/audio';
import type { DjTransitionPlan } from '../lib/api';
import type { Track } from '../types/music';
import { UNMEASURED_GAIN_DB, gainToLinear } from '../lib/loudness';
import { readFileSync } from 'node:fs';
import { URL as NodeURL } from 'node:url';

/** What levelling plays anything unmeasured at: the fixtures carry no loudness
 * readings, so every track here gets this rather than unity. */
const UNMEASURED_LEVEL = gainToLinear(UNMEASURED_GAIN_DB);
const structuralVectors: Array<{ name: string; duration: number; transition: DjTransitionPlan & { out_cue: number }; resolved?: { out_cue: number; technique: string; playback_rate: number } }> =
  JSON.parse(readFileSync(new NodeURL('../../../shared/contracts/dj_structural_plans.json', import.meta.url), 'utf8'));
const echoVectors: typeof structuralVectors =
  JSON.parse(readFileSync(new NodeURL('../../../shared/contracts/dj_echo_plans.json', import.meta.url), 'utf8'));

const metricVectors: typeof structuralVectors =
  JSON.parse(readFileSync(new NodeURL('../../../shared/contracts/dj_metric_plans.json', import.meta.url), 'utf8'));

const t1: Track = { id: 't1', title: 'One', artist: 'Artist', duration: 180 };
const t2: Track = { id: 't2', title: 'Two', artist: 'Artist', duration: 200 };
/** A 1:1 pulse held at 1.01 over measured coverage, as the server sends it. */
const PULSE_SYNC: NonNullable<DjTransitionPlan['sync']> = {
  out_period: .5, in_period: .505, phase_tolerance_ms: 5, grid_source: 'measured', alignment: 'beats',
  out_bar_seconds: null, in_bar_seconds: null, cycle_beats: [1, 1], relocation_seconds: .5,
  out_metre: { start: 0, end: 240, pulse_unit: 'quarter', beats_per_bar: 4, subdivision: 2, pulse_confidence: 1,
    metre_confidence: 0, downbeat_confidence: 0, subdivision_confidence: 1 },
  in_metre: { start: 0, end: 240, pulse_unit: 'quarter', beats_per_bar: 4, subdivision: 2, pulse_confidence: 1,
    metre_confidence: 0, downbeat_confidence: 0, subdivision_confidence: 1 },
};

describe('DJ session work and first mix', () => {
  it('seeds the first replacement gap from its real predecessor and keeps the measured mix', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 6 }, (_, index) => `route-${index}`)));
    const armTransition = vi.fn();
    const s = await loadStore({ planDjQueue, __previewPreparationState: () => 'ready' }, { armTransition });
    s.initStore();
    s.actions.playFrom([t1], 0);
    s.fireDeckEvent('playing');
    s.actions.enterAutoMode();
    await vi.waitFor(() => expect(s.state.playback.queue.length).toBe(7));
    await s.actions.placeAutoTrack(t2);

    const measured = { technique: 'bass_swap', out_cue: 170, in_cue: 2,
      overlap_seconds: 8, playback_rate: 1.01, confidence: .9, sync: PULSE_SYNC };
    const replan = autoPlan(['replacement-1', 'replacement-2']);
    planDjQueue.mockResolvedValue({ ...replan, items: replan.items.map(item => ({ ...item, transition: measured })) });
    s.actions.addAutoSource([t2], 'New source');
    await vi.waitFor(() => expect(s.state.playback.queue[1].id).toBe('replacement-1'));
    expect(planDjQueue.mock.calls.at(-1)![0].seed).toMatchObject({ id: t1.id });
    expect(s.state.playback.queue[2].id).toBe(t2.id);

    s.deck.currentTime = 130;
    s.fireDeckEvent('timeupdate');
    expect(armTransition.mock.calls[0][1]).toMatchObject({ technique: 'bass_swap' });
  });

  it('does not promote a ready bridge away from its request', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 6 }, (_, index) => `route-${index}`)));
    const placeDjTrack = vi.fn().mockResolvedValue({
      insert_at: 1,
      items: [
        { ...autoPlan(['bridge']).items[0], route_kind: 'bridge' },
        { ...t2, route_kind: 'user' },
      ],
    });
    const s = await loadStore({ planDjQueue, placeDjTrack,
      __previewPreparationState: (id: string) => id === 'bridge' ? 'ready' : 'streamable' });
    s.initStore();
    s.actions.playFrom([t1], 0);
    s.fireDeckEvent('playing');
    s.actions.enterAutoMode();
    await vi.waitFor(() => expect(s.state.playback.queue.length).toBe(7));
    await s.actions.placeAutoTrack(t2);
    const before = s.state.playback.queue.map(row => row.id);
    expect(before.slice(1, 4)).toEqual(['route-0', 'bridge', t2.id]);
    s.deck.currentTime = 130;
    s.fireDeckEvent('timeupdate');
    expect(s.state.playback.queue.map(row => row.id)).toEqual(before);
  });

  it('repairs the predecessor and measures a ready successor promoted ahead of a cold song', async () => {
    const measured = { technique: 'bass_swap', out_cue: 170, in_cue: 2,
      overlap_seconds: 8, playback_rate: 1.01, confidence: .9, sync: PULSE_SYNC };
    const refineDjTransition = vi.fn().mockResolvedValue({ measured: true, transition: measured });
    const armTransition = vi.fn();
    const s = await loadStore({ planDjQueue: vi.fn().mockResolvedValue(autoPlan(['route-00001', 'route-00002'])),
      refineDjTransition, __previewPreparationState: (id: string) => id === 'route-00002' ? 'ready' : 'streamable' }, { armTransition });
    s.initStore(); s.actions.playFrom([t1], 0); s.fireDeckEvent('playing'); s.actions.enterAutoMode();
    await vi.waitFor(() => expect(s.state.playback.queue.length).toBe(3));
    (s.deck as unknown as { currentTime: number }).currentTime = 10;
    s.fireDeckEvent('timeupdate'); s.fireDeckEvent('timeupdate'); await flush();
    expect(s.state.playback.queue[1].id).toBe('route-00002');
    expect(refineDjTransition).toHaveBeenCalledWith(expect.objectContaining({
      from: expect.objectContaining({ id: 't1' }), to: expect.objectContaining({ id: 'route-00002' }),
    }), expect.any(AbortSignal));
    (s.deck as unknown as { currentTime: number }).currentTime = 130;
    s.fireDeckEvent('timeupdate');
    // The player receives only the phase tolerance of the server's sync.
    expect(armTransition.mock.calls[0][1]).toMatchObject({ ...measured, sync: { phase_tolerance_ms: 5 } });
  });

  it.each(['armed', 'prerolling'] as const)('accepts late measured plans only while the prepared deck is silent: %s', async phaseAfterCommit => {
    let phase = 'idle';
    const pending = deferred<{ measured: boolean; transition: DjTransitionPlan }>();
    const armTransition = vi.fn((_url: string, _plan: unknown) => { phase = phaseAfterCommit; });
    const cancelMix = vi.fn(() => { phase = 'idle'; });
    const s = await loadStore({ planDjQueue: vi.fn().mockResolvedValue(autoPlan(['route-00001'])),
      refineDjTransition: vi.fn().mockReturnValue(pending.promise), __previewPreparationState: () => 'ready' },
    { armTransition, cancelMix, mixPhase: () => phase });
    s.initStore(); s.actions.playFrom([t1], 0); s.fireDeckEvent('playing'); s.actions.enterAutoMode();
    await vi.waitFor(() => expect(s.state.playback.queue.length).toBe(2));
    (s.deck as unknown as { currentTime: number }).currentTime = 110;
    s.fireDeckEvent('timeupdate');
    (s.deck as unknown as { currentTime: number }).currentTime = 130;
    s.fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledOnce();
    const measured = { technique: 'bass_swap' as const, out_cue: 170, in_cue: 2,
      overlap_seconds: 8, overlap_bars: 4, playback_rate: 1.01, confidence: .9, score: .9, fallback: false, sync: PULSE_SYNC };
    pending.resolve({ measured: true, transition: measured }); await flush();
    expect(armTransition).toHaveBeenCalledTimes(phaseAfterCommit === 'armed' ? 2 : 1);
    if (phaseAfterCommit === 'armed') expect(armTransition.mock.calls[1][1]).toMatchObject({
      technique: 'bass_swap', confidence: .9, out_cue: 170, in_cue: 2, playback_rate: 1.01,
    });
  });

  it('publishes only the actual runway and releases its demand on exit', async () => {
    const updateDjWork = vi.fn().mockResolvedValue(undefined);
    const s = await loadStore({ updateDjWork, planDjQueue: vi.fn().mockResolvedValue(autoPlan(['route-00001'])),
      __previewPreparationState: () => 'ready' });
    s.initStore(); s.actions.playFrom([t1], 0); s.fireDeckEvent('playing'); s.actions.enterAutoMode();
    await vi.waitFor(() => expect(s.state.playback.queue.length).toBe(2));
    s.fireDeckEvent('timeupdate');
    expect(updateDjWork.mock.calls.at(-1)?.[0].tracks.map((item: Track) => item.id)).toEqual(['t1', 'route-00001']);
    s.actions.exitAutoMode();
    expect(updateDjWork.mock.calls.at(-1)?.[0]).toMatchObject({ active: false });
  });
});

describe('collection events', () => {
  const doc = (cursor: string) => ({ v: 1, cursor, revision: 1, library_revision: 1, items: [], files: [], saved: [],
    playlists: [], shows: [], saved_entities: [], settings: {} });

  it('pulls the Sync document only for a collection it does not hold yet', async () => {
    vi.useFakeTimers();
    try {
      const getSync = vi.fn().mockResolvedValue(doc('c1'));
      const store = await loadStore({ __servesContract: true, getSync });
      store.initStore();
      await vi.advanceTimersByTimeAsync(2_000);
      const pulls = getSync.mock.calls.length;
      expect(pulls).toBeGreaterThan(0);

      store.fireSocketEvent('library_updated', { cursor: 'c1' });
      store.fireSocketEvent('favourites_updated', { cursor: 'c1' });
      await vi.advanceTimersByTimeAsync(2_000);
      expect(getSync).toHaveBeenCalledTimes(pulls);

      getSync.mockResolvedValue(doc('c2'));
      store.fireSocketEvent('favourites_updated', { cursor: 'c2' });
      await vi.advanceTimersByTimeAsync(2_000);
      expect(getSync).toHaveBeenCalledTimes(pulls + 1);
      // An engine older than contract 1 names no cursor: pull.
      store.fireSocketEvent('library_updated');
      await vi.advanceTimersByTimeAsync(2_000);
      expect(getSync).toHaveBeenCalledTimes(pulls + 2);
    } finally { vi.useRealTimers(); }
  });
});

describe('portable remote playback', () => {
  it('starts a DJ selection when play.tracks arrives for music during DJ mode, matching a local tap', async () => {
    const track = { id: 'dQw4w9WgXcQ', title: 'Song', artist: 'A', source: 'preview' as const };
    const confirmDialog = vi.fn().mockResolvedValue(false);
    const store = await loadStore({ __confirmDialog: confirmDialog }); store.initStore(); await flush();
    store.actions.playFrom([t1, t2], 0);
    store.actions.enterAutoMode();
    expect(store.state.autoMode.active).toBe(true);
    const ack = vi.fn();
    store.fireSocketEvent('device_command', { name: 'play.tracks', args: { tracks: [track], index: 0 } }, ack);
    await vi.waitFor(() => expect(ack).toHaveBeenCalled());
    expect(ack).toHaveBeenCalledWith(expect.objectContaining({ status: 'applied' }));
    expect(store.state.autoMode.active).toBe(true);
    expect(store.state.playback.currentTrack).toMatchObject(track);
    expect(store.state.playback.queue.map(item => item.id)).toEqual([track.id]);
    expect(confirmDialog).not.toHaveBeenCalled();
  });

  it('restores an offline podcast request paused and mints its token on resume', async () => {
    const track = { id: 'ep', title: 'Episode', artist: 'Show', source: 'preview' as const, media_kind: 'podcast_episode',
      podcast_episode_guid: 'ep', podcast_enclosure_url: 'https://example.com/episode.mp3' };
    const podcastPeek = vi.fn().mockResolvedValue({ stream_token: 'reconnected-token' });
    const store = await loadStore({ podcastPeek, getPlaybackState: vi.fn().mockResolvedValue({
      device_id: 'dev1', track_id: track.id, track, session: null, position_sec: 0, updated_at: Date.now() / 1000,
    }) });
    await store.actions.checkResume();
    expect(store.state.playback).toMatchObject({ currentTrack: track, phase: 'paused', isPlaying: false });
    expect(store.audioService.prime).not.toHaveBeenCalled();
    expect(podcastPeek).not.toHaveBeenCalled();
    store.actions.resumePlayback(); await flush();
    expect(podcastPeek).toHaveBeenCalledWith(track.podcast_enclosure_url);
    expect(store.audioService.load).toHaveBeenCalledWith('/podcast/reconnected-token', 1, expect.any(Number));
    expect(store.audioService.resume).not.toHaveBeenCalled();
  });

  it('retains stream identity, record metadata and row identities on the receiver', async () => {
    const store = await loadStore(); store.initStore(); await flush();
    const track = { id: 'dQw4w9WgXcQ', source: 'preview', title: 'Song', artist: 'A', album: 'Record',
      cover: 'https://example.com/cover.jpg', originKeys: ['deezer:42'], artists: ['A', 'B'] };
    const ack = vi.fn();
    store.fireSocketEvent('device_command', { name: 'play.tracks', args: { tracks: [track], index: 0 } }, ack);
    await vi.waitFor(() => expect(ack).toHaveBeenCalled());
    expect(store.state.playback.currentTrack).toMatchObject(track);
    expect(store.audioService.load).toHaveBeenCalledWith('/preview/dQw4w9WgXcQ', expect.any(Number));
  });

  it('mints a podcast token on the receiver from the portable episode identity', async () => {
    const podcastPeek = vi.fn().mockResolvedValue({ stream_token: 'receiver-token' });
    const store = await loadStore({ podcastPeek }); store.initStore(); await flush();
    const track = { id: 'ep', title: 'Episode', artist: 'Show', source: 'preview', media_kind: 'podcast_episode',
      podcast_episode_guid: 'ep', podcast_feed_id: 'feed', podcast_enclosure_url: 'https://example.com/episode.mp3' };
    const ack = vi.fn();
    store.fireSocketEvent('device_command', { name: 'play.tracks', args: { tracks: [track], index: 0 } }, ack);
    await vi.waitFor(() => expect(ack).toHaveBeenCalled());
    expect(store.state.playback.currentTrack).toMatchObject(track);
    expect(podcastPeek).toHaveBeenCalledWith(track.podcast_enclosure_url);
    expect(store.audioService.load).toHaveBeenCalledWith('/podcast/receiver-token', 1, expect.any(Number));
  });

  it('resolves a catalogue reference on the receiving device', async () => {
    const resolveCatalogItem = vi.fn().mockResolvedValue({ video_id: 'dQw4w9WgXcQ' });
    const store = await loadStore({ resolveCatalogItem }); store.initStore(); await flush();
    const track = { id: 'deezer:42', title: 'Song', artist: 'A', source: 'preview',
      pendingResolve: { catalogItemId: 'deezer:42', title: 'Song', artist: 'A' } };
    store.fireSocketEvent('device_command', { name: 'play.tracks', args: { tracks: [track], index: 0 } });
    await vi.waitFor(() => expect(store.state.playback.currentTrack?.id).toBe('dQw4w9WgXcQ'));
    expect(resolveCatalogItem).toHaveBeenCalled();
  });

  it('keeps a blocked remote selection ready for a tap without retrying or skipping and rejects with needs_gesture', async () => {
    const load = vi.fn().mockRejectedValue(new DOMException('Tap required', 'NotAllowedError'));
    const store = await loadStore({}, { load }); store.initStore(); await flush();
    const ack = vi.fn();
    store.fireSocketEvent('device_command', { name: 'play.tracks', args: { tracks: [{ ...t1, source: 'preview' }], index: 0 } }, ack);
    await vi.waitFor(() => expect(ack).toHaveBeenCalled());
    expect(ack).toHaveBeenCalledWith({ status: 'rejected', reason: 'needs_gesture' });
    expect(store.state.playback).toMatchObject({ currentTrack: { id: 't1' }, phase: 'paused', needsGesture: true, loadError: false, isLoading: false });
    expect(load).toHaveBeenCalledTimes(1);
    store.actions.resumePlayback(); await flush();
    expect(store.audioService.resume).toHaveBeenCalled();
    expect(store.state.playback.needsGesture).toBe(false);
  });
});

function autoPlan(ids: string[]) {
  return {
    v: 5 as const,
    plan_id: 'auto-plan', intent: 'auto_mode' as const, profile: 'balanced' as const,
    source_profile: 'balanced' as const,
    seed_identity: 'seed', degraded: false, generated_at: 1,
    pool_counts: { local: 0, related: ids.length, discovery: 0 }, requests: [],
    items: ids.map((id) => ({
      id, youtube_id: id, title: id, artist: 'Generated', source: 'preview' as const,
      source_pool: 'related' as const, recommendation_identity: `music:youtube:${id}`,
      recommendation_source: 'auto_mode' as const,
    })),
  };
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((r, fail) => {
    resolve = r;
    reject = fail;
  });
  return { promise, resolve, reject };
}

async function flush() {
  await Promise.resolve();
  await new Promise((resolve) => setTimeout(resolve, 0));
  await Promise.resolve();
}

/**
 * A stand-in for the OS media controls — a lock screen, a steering wheel, a car
 * head unit. jsdom has none, and `initStore` registers the handlers on import,
 * so this has to be in place before the store is loaded.
 */
function stubMediaSession() {
  const handlers = new Map<string, (details?: unknown) => void>();
  const mediaSession = {
    metadata: null,
    playbackState: 'none',
    setActionHandler: vi.fn((action: string, handler: (details?: unknown) => void) => {
      handlers.set(action, handler);
    }),
    setPositionState: vi.fn(),
  };
  Object.defineProperty(navigator, 'mediaSession', {
    configurable: true,
    value: mediaSession,
  });
  vi.stubGlobal('MediaMetadata', class { constructor(init: unknown) { Object.assign(this, init); } });
  return { mediaSession, press: (action: string) => handlers.get(action)?.() };
}

const storeCleanups: Array<() => void> = [];

async function loadStore(
  apiOverrides: Record<string, unknown> = {},
  audioOverrides: Record<string, unknown> = {},
) {
  vi.resetModules();
  localStorage.clear();
  localStorage.setItem('device_id', 'dev1');

  const relatedYouTube = (
    apiOverrides.relatedYouTube as ((
      id: string,
      signal?: AbortSignal,
      enrich?: boolean,
    ) => Promise<Array<Record<string, unknown>>>) | undefined
  ) ?? vi.fn().mockResolvedValue([]);
  const api = {
    getLibrary: vi.fn().mockResolvedValue({ tracks: [], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    getSaved: vi.fn().mockResolvedValue([]),
    // Nothing measured yet: the screen must read the same as before the meter
    // existed unless the engine has something to say.
    getLinkQuality: vi.fn().mockResolvedValue({ scope: 'lan', kbps: null, samples: 0, measured_at: null }),
    toggleSaved: vi.fn().mockResolvedValue({ is_saved: true }),
    toggleFavourite: vi.fn().mockResolvedValue({ is_favourite: true }),
    resolveCatalogItem: vi.fn().mockResolvedValue({ video_id: null }),
    enqueueDownload: vi.fn().mockResolvedValue({ status: 'ok' }),
    getDownloadQueue: vi.fn().mockResolvedValue({ queue: [], is_processing: false }),
    getPlaybackState: vi.fn().mockResolvedValue(undefined),
    putPlaybackState: vi.fn().mockResolvedValue({ status: 'ok' }),
    deleteTrack: vi.fn().mockResolvedValue({ status: 'ok' }),
    startLibraryScan: vi.fn().mockResolvedValue({
      scan_id: 'scan', state: 'completed', discovered: 0, processed: 0,
      added: 0, updated: 0, unchanged: 0, failed: 0,
      started_at: null, finished_at: null, error: null,
    }),
    getLibraryScan: vi.fn(),
    searchYouTube: vi.fn(),
    relatedYouTube,
    emitDiscoveryEvent: vi.fn().mockResolvedValue(undefined),
    placeDjTrack: vi.fn().mockImplementation(async (body: { track: Track; requested_queue_id: string; route: Array<{ queue_id: string }> }) => ({
      v: 1,
      insert_at: Math.min(1, body.route.length),
      before_queue_id: body.route[1]?.queue_id ?? null,
      requested_queue_id: body.requested_queue_id,
      items: [{
        id: body.track.id,
        youtube_id: body.track.id,
        title: body.track.title,
        artist: body.track.artist,
        source: 'preview',
        source_pool: 'related',
        recommendation_identity: `music:youtube:${body.track.id}`,
        recommendation_source: 'auto_mode',
        route_kind: 'user',
        request_id: body.requested_queue_id,
      }],
      degraded: false,
    })),
    placeDjTracks: vi.fn().mockImplementation(async (body: { requests: Array<{ track: Track; requested_queue_id: string }> }) => ({
      placements: body.requests.map((row, index) => ({
        v: 1, insert_at: index, before_queue_id: null, requested_queue_id: row.requested_queue_id,
        items: [{ ...row.track, source_pool: 'local', route_kind: 'user', request_id: row.requested_queue_id }], degraded: false,
      })),
    })),
    // Echoes the posted route straight back: a repair that changes nothing is
    // still a repair, and it keeps every assertion about what the *client* does
    // with the answer independent of what the planner chose.
    repairDjRoute: vi.fn().mockImplementation(async (body: {
      route: Array<{ queue_id: string; route_kind: string; title?: string; artist?: string }>;
    }) => ({
      v: 1,
      items: body.route.map((ref) => ({
        id: ref.queue_id,
        youtube_id: ref.queue_id,
        title: ref.title ?? ref.queue_id,
        artist: ref.artist ?? 'Generated',
        source: 'preview',
        source_pool: 'related',
        recommendation_identity: `music:youtube:${ref.queue_id}`,
        recommendation_source: 'auto_mode',
        queue_id: ref.queue_id,
        route_kind: ref.route_kind,
        transition: { technique: 'long_blend', score: 0.8 },
      })),
      dropped: [],
      degraded: false,
    })),
    sendPlayTiming: vi.fn().mockResolvedValue({ status: 'ok' }),
    getDiscoverySettings: vi.fn().mockResolvedValue({ learning_enabled: true, autoplay_enabled: true }),
    setAutoplayEnabled: vi.fn().mockResolvedValue({ autoplay_enabled: true }),
    setVolumeLeveling: vi.fn().mockResolvedValue({ volume_leveling: true }),
    requestLoudness: vi.fn().mockResolvedValue({ queued: 0 }),
    cancelPreview: vi.fn().mockResolvedValue({ cancelled: true }),
    refineDjTransition: vi.fn().mockResolvedValue({ measured: false }),
    ...apiOverrides,
  } as Record<string, any>;
  if (!apiOverrides.planMusicQueue) {
    api.planMusicQueue = vi.fn(async (body: {
      intent: 'autoplay' | 'radio' | 'auto_mode';
      profile: 'familiar' | 'balanced' | 'explore';
      seed: { youtube_id?: string };
    }, signal?: AbortSignal) => {
      const rows = await relatedYouTube(body.seed.youtube_id ?? '', signal, false);
      return {
        v: 1,
        plan_id: `plan-${body.intent}`,
        intent: body.intent,
        profile: body.profile,
        seed_identity: body.seed.youtube_id ?? '',
        degraded: rows.length === 0,
        generated_at: 1,
        pool_counts: { local: 0, related: rows.length, discovery: 0 },
        items: rows.map((row: Record<string, unknown>) => ({
          id: String(row.id ?? ''),
          youtube_id: String(row.id ?? ''),
          title: String(row.title ?? ''),
          artist: String(row.channel ?? ''),
          duration: typeof row.duration === 'number' ? row.duration : undefined,
          cover: typeof row.thumbnail === 'string' ? row.thumbnail : undefined,
          source: 'preview',
          source_pool: 'related',
          recommendation_identity: `music:youtube:${String(row.id ?? '')}`,
          recommendation_source: body.intent,
        })),
      };
    });
  }
  let deck!: HTMLAudioElement;
  const audioService = {
    load: vi.fn().mockResolvedValue(undefined),
    recover: vi.fn().mockResolvedValue(undefined),
    prime: vi.fn(),
    pause: vi.fn(),
    stop: vi.fn(),
    resume: vi.fn().mockResolvedValue(undefined),
    seek: vi.fn(),
    // A deck holding nothing: the default is a load that is not progressing, so
    // stall recovery behaves as it did before it learned to wait for one.
    bufferedEnd: vi.fn(() => 0),
    setVolume: vi.fn(),
    setMuted: vi.fn(),
    getVolume: vi.fn(() => 1),
    unlockAudio: vi.fn(() => false),
    graphReady: vi.fn(() => false),
    stage: vi.fn(),
    clearStaged: vi.fn(),
    takeStaged: vi.fn(() => null),
    mixPhase: vi.fn(() => 'idle' as const),
    mixIsDominant: vi.fn(() => false),
    cancelMix: vi.fn(),
    startMixNow: vi.fn(() => false),
    armTransition: vi.fn().mockResolvedValue(undefined),
    setLevels: vi.fn(),
    setLevelingEnabled: vi.fn(),
    levelingEnabled: vi.fn(() => true),
    snapshot: vi.fn(() => ({
      playing: !deck.paused && !deck.ended,
      sourcePlaying: !deck.paused && !deck.ended,
      position: deck.currentTime || 0,
      duration: Number.isFinite(deck.duration) ? deck.duration : 0,
      playbackRate: deck.playbackRate || 1,
      ended: deck.ended,
      readyState: deck.readyState,
      networkState: deck.networkState,
      mediaErrorCode: deck.error?.code ?? 0,
      hasSource: Boolean(deck.currentSrc || deck.getAttribute('src')),
      bufferedEnd: 0,
      activeIndex: 0,
      mixPhase: 'idle' as const,
      dominant: false,
      contextState: 'unavailable',
    })),
    ...audioOverrides,
  };

  // `request` is the raw helper the discover cache uses directly; initStore
  // warms it, so the mock has to cover it too.
  vi.doMock('../lib/api', async (importOriginal) => ({
    ...(await importOriginal<typeof import('../lib/api')>()), api, request: vi.fn().mockResolvedValue({}),
  }));
  deck = {
    duration: 180,
    currentTime: 0,
    paused: false,
    ended: false,
    readyState: 4,
    networkState: 1,
    currentSrc: '',
    getAttribute: vi.fn((name: string) => name === 'src' ? deck.currentSrc : null),
  } as unknown as HTMLAudioElement;
  /** Media events the store bound, so a test can fire one the way a deck would. */
  const deckHandlers = new Map<string, ((event: Event) => void)[]>();
  const fireDeckEvent = (type: string) => {
    for (const handler of deckHandlers.get(type) ?? []) {
      handler({ currentTarget: deck } as unknown as Event);
    }
  };
  let programTransportReporter: ((event: ProgramTransportEvent) => void) | null = null;
  vi.doMock('../lib/audio', () => ({
    onProgramEvent: vi.fn((type: string, handler: (snapshot: unknown, event: Event) => void) => {
      const list = deckHandlers.get(type) ?? [];
      const callback = (event: Event) => handler(audioService.snapshot(), event);
      list.push(callback);
      deckHandlers.set(type, list);
      return () => deckHandlers.set(type, (deckHandlers.get(type) ?? []).filter(item => item !== callback));
    }),
    setProgramTransportReporter: vi.fn((fn: (event: ProgramTransportEvent) => void) => {
      programTransportReporter = fn;
    }),
    audioService,
    disposeAudio: vi.fn(),
    storedVolume: () => 1,
    isCurrentLoad: () => true,
  }));
  // Faithful about *arity*, on purpose. These used to swallow any extra
  // argument, which is how a per-play attempt id rode into the stream URL —
  // making every play a fresh cache key — without a single test noticing. Now
  // anything the store passes beyond the id shows up in the URL, so a URL that
  // varies between two plays of the same track fails a test instead of a drive.
  const extra = (rest: unknown[]) => (rest.length ? `?${rest.join('&')}` : '');
  vi.doMock('../lib/media', () => ({
    registerArtworkMetadata: vi.fn(),
    patchArtworkMetadata: vi.fn(),
    streamUrl: (id: string, ...rest: unknown[]) => `/stream/${id}${extra(rest)}`,
    previewUrl: (id: string, ...rest: unknown[]) => `/preview/${id}${extra(rest)}`,
    playbackYoutubeId: (track: { id: string; youtube_id?: string | null; source?: 'preview' }) =>
      track.source === 'preview' ? track.id : track.youtube_id || null,
    podcastStreamUrl: (id: string, ...rest: unknown[]) => `/podcast/${id}${extra(rest)}`,
    coverUrl: (id: string) => `/cover/${id}`,
    trackCoverUrl: (track: { id: string; source?: string; cover?: string }) => track.source === 'preview' ? track.cover : `/cover/${track.id}`,
    bustCovers: vi.fn(),
  }));
  const previewPreparationState = (
    apiOverrides.__previewPreparationState as ((id: string) => 'cold' | 'pending' | 'streamable' | 'ready' | 'unavailable') | undefined
  ) ?? (() => 'ready' as const);
  const previewPreparation = (
    apiOverrides.__previewPreparation as ((id: string) => {
      state: 'cold' | 'pending' | 'streamable' | 'ready' | 'unavailable';
      downloaded_bytes?: number;
    } | undefined) | undefined
  ) ?? (() => undefined);
  let previewStatusListener: ((id: string, status: { state: 'cold' | 'pending' | 'streamable' | 'ready' | 'unavailable'; retry_after?: number }) => void) | null = null;
  const preparationOwners: Array<{
    ids: string[];
    update: ReturnType<typeof vi.fn<(ids: string[]) => void>>;
    revalidate: ReturnType<typeof vi.fn>;
    dispose: ReturnType<typeof vi.fn>;
  }> = [];
  const prefetchPreviews = vi.fn((_ids: string[], opts?: { onStatus?: typeof previewStatusListener }) => {
    if (opts?.onStatus) previewStatusListener = opts.onStatus;
  });
  vi.doMock('../lib/prefetch', () => ({
    prefetchPreviews,
    createPreparationOwner: (listener: NonNullable<typeof previewStatusListener>) => {
      previewStatusListener = listener;
      const owner = {
        ids: [] as string[],
        update: vi.fn((ids: string[]) => { owner.ids = ids; }),
        revalidate: vi.fn(),
        dispose: vi.fn(),
      };
      preparationOwners.push(owner);
      return owner;
    },
    previewPreparation,
    previewPreparationState,
    upcomingPreviewIds: (queue: Track[], index: number, repeatAll: boolean, count = 2) => {
      const ids: string[] = [];
      for (let step = 1; step < queue.length && ids.length < count; step += 1) {
        let next = index + step;
        if (next >= queue.length) {
          if (!repeatAll) break;
          next %= queue.length;
        }
        const track = queue[next];
        if (track?.source === 'preview' && !track.podcast_episode_guid) ids.push(track.id);
      }
      return ids;
    },
  }));
  // Held in the closure rather than built inside the factory, because the
  // factory runs again for every module-registry generation. A test that
  // re-imports `../lib/toast` to assert on it can otherwise get a *different*
  // `vi.fn()` from the one the store captured, and then a toast that was raised
  // looks like a toast that never happened. `toastAction` was always done this
  // way; the rest now match.
  const toastAction = vi.fn();
  const toastError = vi.fn();
  const toastSuccess = vi.fn();
  const toastInfo = vi.fn();
  const confirmDialog = (
    apiOverrides.__confirmDialog as ((options: unknown) => Promise<boolean>) | undefined
  ) ?? vi.fn().mockResolvedValue(true);
  vi.doMock('../lib/toast', () => ({
    toast: {
      success: toastSuccess,
      error: toastError,
      info: toastInfo,
      loading: vi.fn(() => ({ update: vi.fn(), dismiss: vi.fn() })),
      action: toastAction,
    },
  }));
  vi.doMock('../lib/confirm', () => ({ confirmDialog }));
  // An engine without contract v1: the store reads the major-0 library routes mocked above.
  // `__servesContract: true` puts it on contract v1, reading the mocked `getSync`.
  vi.doMock('../lib/contract', () => ({ servesContract: () => Boolean(apiOverrides.__servesContract), forgetHandshake: vi.fn() }));
  vi.doMock('../lib/haptics', () => ({ vibrate: vi.fn() }));
  /** Events the store subscribed to, so a test can send one the way the engine
   * would — a remote control command, a handoff from another device. */
  const socketHandlers = new Map<string, (...args: unknown[]) => void>();
  const disconnect = vi.fn();
  const connect = vi.fn();
  const createSocket = vi.fn(() => ({
    on: (event: string, handler: (...args: unknown[]) => void) => socketHandlers.set(event, handler),
    emit: vi.fn(), disconnect, connect, connected: false,
  }));
  vi.doMock('../lib/socket', () => ({
    createSocket,
  }));

  const store = await import('./index');
  storeCleanups.push(() => store.disposeStore());
  const fireSocketEvent = (event: string, ...args: unknown[]) => socketHandlers.get(event)?.(...args);
  const fireProgramTransport = (event: Partial<ProgramTransportEvent>) => programTransportReporter?.({
    kind: 'pause',
    origin: 'ui',
    mixPhase: 'idle',
    dominant: false,
    activeIndex: 0,
    hidden: false,
    deck0Playing: false,
    deck1Playing: false,
    ...event,
  });
  return {
    ...store,
    api,
    audioService,
    createSocket,
    connect,
    disconnect,
    deck,
    fireDeckEvent,
    fireSocketEvent,
    fireProgramTransport,
    firePreviewStatus: (id: string, status: { state: 'cold' | 'pending' | 'streamable' | 'ready' | 'unavailable'; retry_after?: number }) => previewStatusListener?.(id, status),
    prefetchPreviews,
    preparationOwners,
    toastAction,
    toastError,
    toastSuccess,
    toastInfo,
    confirmDialog,
  };
}

beforeEach(() => {
  vi.restoreAllMocks();
});

// Retire the whole authenticated client before the next module generation.
// Dismissing playback leaves library refreshes, sockets and runtime timers alive;
// a late callback can otherwise enter the next test's module/mock registry.
afterEach(async () => {
  for (const cleanup of storeCleanups.splice(0)) cleanup();
  // initStore warms discovery with a dynamic import. Disposing its lifetime
  // cancels callbacks, but cannot cancel module evaluation. Finish that graph
  // before the next test resets modules and installs another API mock.
  await vi.dynamicImportSettled();
});

describe('Solid store library and playback resume', () => {
  it('auto-restores same-device playback paused instead of showing the cross-device banner', async () => {
    const { actions, state, resumeState, audioService } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getPlaybackState: vi.fn().mockResolvedValue({
        device_id: 'dev1',
        device_name: 'Soundsible Web',
        track_id: 't1',
        track: t1,
        position_sec: 37,
        is_playing: false,
        updated_at: Date.now() / 1000,
      }),
    });

    await actions.syncLibrary();
    await actions.checkResume();

    expect(resumeState()).toBeNull();
    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(state.playback.isPlaying).toBe(false);
    expect(state.playback.currentTime).toBe(37);
    expect(audioService.prime).toHaveBeenCalledWith('/stream/t1', 37, UNMEASURED_LEVEL);
  });

  it('keeps other-device playback as an explicit resume banner', async () => {
    const { actions, state, resumeState } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getPlaybackState: vi.fn().mockResolvedValue({
        device_id: 'dev2',
        device_name: 'Phone',
        track_id: 't1',
        track: t1,
        position_sec: 12,
        is_playing: true,
        updated_at: Date.now() / 1000,
      }),
    });

    await actions.syncLibrary();
    await actions.checkResume();

    expect(state.playback.currentTrack).toBeNull();
    expect(resumeState()?.track_id).toBe('t1');
  });

  it('does not report a failed same-device preload as a playback failure on boot', async () => {
    const { initStore, state, deck, fireDeckEvent, audioService, toastError } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getPlaybackState: vi.fn().mockResolvedValue({
        device_id: 'dev1',
        device_name: 'Soundsible Web',
        track_id: 't1',
        track: t1,
        position_sec: 37,
        is_playing: false,
        updated_at: Date.now() / 1000,
      }),
    });

    initStore();
    await flush();

    expect(audioService.prime).toHaveBeenCalledWith('/stream/t1', 37, UNMEASURED_LEVEL);
    (deck as unknown as { currentSrc: string }).currentSrc = '/stream/t1';
    fireDeckEvent('error');

    expect(state.playback.phase).toBe('paused');
    expect(state.playback.loadError).toBe(false);
    expect(toastError).not.toHaveBeenCalled();
  });

  it('removes a deleted track from library-derived and playback state immediately', async () => {
    const { actions, state, audioService, api } = await loadStore({
      getLibrary: vi
        .fn()
        .mockResolvedValueOnce({ tracks: [t1, t2], playlists: { Mix: ['t1', 't2'] }, settings: {}, podcast_subscriptions: [] })
        .mockResolvedValueOnce({ tracks: [t2], playlists: { Mix: ['t2'] }, settings: {}, podcast_subscriptions: [] }),
      getSaved: vi
        .fn()
        .mockResolvedValueOnce([{ keys: ['lib:t1'], title: 'One', artist: 'Artist', favourite: true }])
        .mockResolvedValueOnce([]),
    });

    await actions.syncLibrary();
    actions.playFrom([t1, t2], 0);
    await actions.deleteTrack('t1');

    expect(state.library.map((t) => t.id)).toEqual(['t2']);
    expect(state.saved).toEqual([]);
    expect(state.playlists).toEqual({ Mix: ['t2'] });
    expect(state.playback.currentTrack).toBeNull();
    expect(state.playback.queue.map((t) => t.id)).toEqual(['t2']);
    // stop(), not pause(): the deleted track's stream must be released, not
    // left buffering a file that no longer exists.
    expect(audioService.stop).toHaveBeenCalled();
    expect(api.putPlaybackState).toHaveBeenCalledWith(expect.objectContaining({ track_id: null }), expect.anything());
  });

  it('playNow plays a song on its own: requests stay, the context it interrupts does not', async () => {
    const { actions, state } = await loadStore();
    const t3: Track = { id: 't3', title: 'Three', artist: 'Artist', youtube_id: 'yt333yt333y' };
    const asked: Track = { id: 'asked', title: 'Asked', artist: 'Me' };

    actions.playFrom([t1, t2], 0, { context: { id: 'album:record', kind: 'album', label: 'Record' } });
    actions.enqueue(asked);
    actions.playNow(t3);

    expect(state.playback.queue.map((t) => t.id)).toEqual(['t3', 'asked']);
    expect(state.playback.queue.map((t) => t.queueLane)).toEqual(['context', 'manual']);
    expect(state.playback.queue[0].queueContext?.kind).toBe('single');
    expect(state.playback.currentTrack?.id).toBe('t3');

    // Re-requesting the current occurrence is coalesced across source identity.
    actions.playNow({ id: 'yt333yt333y', title: 'Three', artist: 'Chan', source: 'preview' });
    expect(state.playback.queue.map((t) => t.id)).toEqual(['t3', 'asked']);
    expect(state.playback.currentTrack?.id).toBe('t3');
  });

  it('does not let an older library sync reinsert a track after optimistic delete', async () => {
    const stale = deferred<{ tracks: Track[]; playlists: Record<string, string[]>; settings: Record<string, never>; podcast_subscriptions: never[] }>();
    const getLibrary = vi
      .fn()
      .mockResolvedValueOnce({ tracks: [t1, t2], playlists: {}, settings: {}, podcast_subscriptions: [] })
      .mockReturnValueOnce(stale.promise)
      .mockResolvedValueOnce({ tracks: [t2], playlists: {}, settings: {}, podcast_subscriptions: [] });
    const { actions, state } = await loadStore({ getLibrary });

    await actions.syncLibrary();
    const staleSync = actions.syncLibrary();
    // The stale request must be the one in flight before the delete, however
    // many ticks the sync takes to ask for it.
    await vi.waitFor(() => expect(getLibrary).toHaveBeenCalledTimes(2));
    await actions.deleteTrack('t1');
    expect(state.library.map((t) => t.id)).toEqual(['t2']);

    stale.resolve({ tracks: [t1, t2], playlists: {}, settings: {}, podcast_subscriptions: [] });
    await staleSync;
    await flush();

    expect(getLibrary).toHaveBeenCalledTimes(3);
    expect(state.library.map((t) => t.id)).toEqual(['t2']);
  });
});

describe('volume levelling', () => {
  const measured: Track = {
    id: 'loud', title: 'Loud', artist: 'Artist', duration: 200,
    loudness_lufs: -6, loudness_peak_dbtp: -1,
  };

  it('attenuates a measured track and gives an unmeasured one the fixed cut', async () => {
    const { actions, audioService } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({
        tracks: [measured], playlists: {}, settings: {}, podcast_subscriptions: [],
      }),
    });
    await flush();

    actions.playTrack(measured);
    expect(audioService.load).toHaveBeenLastCalledWith('/stream/loud', expect.any(Number));
    // -6 LUFS against a -18 target, with 0 dB of headroom to the ceiling.
    expect(audioService.load.mock.lastCall?.[1]).toBeCloseTo(10 ** (-12 / 20), 4);

    actions.playTrack(t2);
    // Nothing has measured t2, so it keeps its place against the measured
    // library: the fixed unmeasured cut, not unity.
    expect(audioService.load).toHaveBeenLastCalledWith('/stream/t2', UNMEASURED_LEVEL);
  });

  it('reads the measurement from the library when the queue entry predates it', async () => {
    const { actions, state, audioService } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({
        tracks: [measured], playlists: {}, settings: {}, podcast_subscriptions: [],
      }),
    });
    await flush();

    // A queue entry is a snapshot taken when the track was enqueued, so a song
    // the sweep measured afterwards carries the numbers only on the library copy.
    await actions.syncLibrary();
    const stale: Track = { id: 'loud', title: 'Loud', artist: 'Artist', duration: 200 };
    actions.playTrack(stale);

    expect(state.library[0].loudness_lufs).toBe(-6);
    expect(audioService.load.mock.lastCall?.[1]).toBeLessThan(1);
  });

  it('levels a whole album to one reference, from the library copies', async () => {
    const loud: Track = {
      id: 'a1', title: 'Opener', artist: 'Artist', album: 'Record', duration: 200,
      loudness_lufs: -8, loudness_peak_dbtp: -1,
    };
    const interlude: Track = {
      id: 'a2', title: 'Interlude', artist: 'Artist', album: 'Record', duration: 60,
      loudness_lufs: -24, loudness_peak_dbtp: -12,
    };
    const { actions, audioService } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({
        tracks: [loud, interlude], playlists: {}, settings: {}, podcast_subscriptions: [],
      }),
    });
    await actions.syncLibrary();

    // Queued as an album, from snapshots that predate the measurements — the
    // path where album levelling used to fall back to per-track without saying so.
    const stale = [
      { id: 'a1', title: 'Opener', artist: 'Artist', album: 'Record', duration: 200 },
      { id: 'a2', title: 'Interlude', artist: 'Artist', album: 'Record', duration: 60 },
    ] as Track[];
    actions.playFrom(stale, 0, { context: { id: 'album:record', kind: 'album', label: 'Record' } });
    const first = audioService.load.mock.lastCall?.[1] as number;

    actions.next();
    const second = audioService.load.mock.lastCall?.[1] as number;

    // One reference for the record, so the quiet interlude stays 16 dB quieter
    // than the opener, exactly as it was mastered.
    expect(second).toBeCloseTo(first, 6);
  });

  it('asks for the same URL every time a track is played', async () => {
    // The URL is the browser's cache key. When it carried a per-play attempt id
    // every play was a cold fetch of a file the browser already had in full —
    // invisible on a LAN, seconds of spinner over a remote link.
    const { actions, audioService } = await loadStore();

    actions.playTrack(t1);
    const first = audioService.load.mock.lastCall?.[0];
    actions.playTrack(t2);
    actions.playTrack(t1);
    const second = audioService.load.mock.lastCall?.[0];

    expect(first).toBe(second);
    expect(first).not.toContain('?');
  });

  it('never asks the engine to measure what the library already knows', async () => {
    // Asking is not free: the engine used to answer it by reading the whole
    // library, on the same hub that was streaming the song being started. A
    // queue entry predating the measurement is the common case, so testing the
    // snapshot rather than the library meant asking again for every track, for
    // ever.
    const { actions, api, state, initStore, fireDeckEvent } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({
        tracks: [measured], playlists: {}, settings: {}, podcast_subscriptions: [],
      }),
    });
    initStore();
    await actions.syncLibrary();
    await flush();
    expect(state.library[0].loudness_lufs).toBe(-6);

    actions.playFrom([{ id: 'loud', title: 'Loud', artist: 'Artist', duration: 200 }], 0);
    fireDeckEvent('playing');
    await flush();

    expect(api.requestLoudness).not.toHaveBeenCalled();
  });

  it('asks at most once for the same track', async () => {
    const { actions, api, initStore, fireDeckEvent } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    fireDeckEvent('playing');
    await flush();
    expect(api.requestLoudness).toHaveBeenCalledTimes(1);
    expect(api.requestLoudness).toHaveBeenCalledWith(['t1', 't2']);

    actions.next();
    fireDeckEvent('playing');
    await flush();
    // The engine only announces new measurements every few minutes. Re-sending
    // the same ids in the meantime is work nobody is waiting for.
    expect(api.requestLoudness).toHaveBeenCalledTimes(1);
  });

  it('never stages the next track until the current one is sounding', async () => {
    // A staged deck pulls the whole of the next track. Starting that alongside
    // the song the listener just clicked puts two full files on the link at
    // once — measured on one session, eight clicks moved 171 MB and every
    // click had to share the connection with the song after it.
    const { actions, api, audioService, deck, initStore, fireDeckEvent } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    await flush();
    expect(audioService.stage).not.toHaveBeenCalled();
    expect(api.requestLoudness).not.toHaveBeenCalled();

    // Once it sounds, a verified local successor can safely be cued without
    // competing for upstream bytes.
    fireDeckEvent('playing');
    await flush();
    expect(audioService.stage).toHaveBeenCalledWith('/stream/t2', expect.any(Number));
    expect(api.requestLoudness).toHaveBeenCalled();

    // Inside the last minute, where nothing is waiting on the link.
    (deck as unknown as { currentTime: number }).currentTime = 130;
    fireDeckEvent('timeupdate');
    await flush();
    expect(audioService.stage).toHaveBeenCalledWith('/stream/t2', expect.any(Number));
  });

  it('plays everything at unity while the setting is off', async () => {
    const { actions, audioService } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({
        tracks: [measured], playlists: {}, settings: {}, podcast_subscriptions: [],
      }),
    });
    await actions.syncLibrary();
    await actions.setVolumeLeveling(false);

    actions.playTrack(measured);
    expect(audioService.load).toHaveBeenLastCalledWith('/stream/loud', 1);
    expect(audioService.setLevelingEnabled).toHaveBeenCalledWith(false);
  });
});

describe('Playback load coalescing', () => {
  const preview: Track = { id: 'previewid01', title: 'Preview', artist: 'Chan', source: 'preview' };

  it('collapses repeated taps on the entry already loading into one request', async () => {
    const { actions, state, audioService } = await loadStore();

    actions.playTrack(preview);
    expect(state.playback.isLoading).toBe(true);
    expect(audioService.load).toHaveBeenCalledTimes(1);

    // A preview click costs the engine a yt-dlp resolution and a proxied
    // stream; the impatient re-taps must not each buy another one.
    actions.playTrack(preview);
    actions.playTrack(preview);
    actions.playNow(preview);
    expect(audioService.load).toHaveBeenCalledTimes(1);
  });

  it('cancels the server fill when the listener cancels a loading preview', async () => {
    const { actions, api, state } = await loadStore();

    actions.playTrack(preview);
    actions.pausePlayback();

    expect(api.cancelPreview).toHaveBeenCalledWith(preview.id);
    expect(state.playback.phase).toBe('paused');
    expect(state.playback.isLoading).toBe(false);
  });

  it('switching to a different preview mid-load loads exactly the newest one', async () => {
    const { actions, state, audioService } = await loadStore();
    const other: Track = { id: 'previewid02', title: 'Other', artist: 'Chan', source: 'preview' };

    actions.playTrack(preview);
    actions.playTrack(other);

    expect(audioService.load).toHaveBeenCalledTimes(2);
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/previewid02', UNMEASURED_LEVEL);
    expect(state.playback.currentTrack?.id).toBe('previewid02');
  });

  it('resumes rather than restarting when the active entry is paused', async () => {
    // The auto-restored (paused) track from the last session: tapping it must
    // pick up at the saved position, not throw it away and start over.
    const { actions, state, audioService } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getPlaybackState: vi.fn().mockResolvedValue({
        device_id: 'dev1',
        track_id: 't1',
        track: t1,
        position_sec: 37,
        is_playing: false,
        updated_at: Date.now() / 1000,
      }),
    });

    await actions.syncLibrary();
    await actions.checkResume();
    expect(state.playback.isPlaying).toBe(false);

    actions.playTrack(t1);
    expect(audioService.load).not.toHaveBeenCalled();
    expect(audioService.resume).toHaveBeenCalledTimes(1);
    expect(state.playback.currentTime).toBe(37);
  });

  it('skips to the next entry when a track cannot be played, then gives up', async () => {
    const { actions, state, audioService } = await loadStore({}, {
      load: vi.fn().mockRejectedValue(new Error('502')),
      recover: vi.fn().mockRejectedValue(new Error('502')),
    });

    actions.playFrom([t1, t2], 0);
    await flush();

    // t1 failed → advanced to t2, which also failed → nothing left to try.
    expect(audioService.load).toHaveBeenCalledTimes(2);
    expect(state.playback.currentTrack?.id).toBe('t2');
    expect(state.playback.loadError).toBe(true);
    expect(state.playback.isPlaying).toBe(false);
  });

  it('keeps an explicitly selected preview on Retry instead of skipping its context', async () => {
    const selected: Track = {
      id: 'chosen00001', title: 'Long work', artist: 'Artist', source: 'preview',
    };
    const { actions, state, audioService } = await loadStore({}, {
      load: vi.fn().mockRejectedValue(new Error('502')),
      recover: vi.fn().mockRejectedValue(new Error('502')),
    });

    actions.playFrom([selected, t2], 0);
    await flush();

    expect(audioService.load).toHaveBeenCalledTimes(1);
    expect(state.playback.currentTrack?.id).toBe(selected.id);
    expect(state.playback.loadError).toBe(true);
  });

  it('reports one failure per attempt, not one per error channel', async () => {
    // A failed load surfaces twice: play() rejects AND the element fires
    // `error`. Counting both would skip two entries for one broken track — and
    // blame the innocent one that just started.
    const load = vi.fn().mockRejectedValueOnce(new Error('502')).mockResolvedValue(undefined);
    const { actions, state, audioService } = await loadStore({}, {
      load,
      recover: vi.fn().mockRejectedValueOnce(new Error('502')),
    });
    const t3: Track = { id: 't3', title: 'Three', artist: 'Artist' };

    actions.playFrom([t1, t2, t3], 0);
    await flush();

    expect(audioService.load).toHaveBeenCalledTimes(2);
    expect(state.playback.currentTrack?.id).toBe('t2');
    expect(state.playback.loadError).toBe(false);
  });

  it('retryCurrent re-requests the failed entry', async () => {
    const load = vi.fn().mockRejectedValueOnce(new Error('502')).mockResolvedValue(undefined);
    const { actions, state, audioService } = await loadStore({}, {
      load,
      recover: vi.fn().mockRejectedValueOnce(new Error('502')),
    });

    actions.playTrack(preview);
    await flush();
    expect(state.playback.loadError).toBe(true);

    actions.retryCurrent();
    expect(audioService.load).toHaveBeenCalledTimes(1);
    expect(audioService.recover).toHaveBeenCalledTimes(2);
    expect(audioService.recover).toHaveBeenLastCalledWith('/preview/previewid01', 0, UNMEASURED_LEVEL, { requestPlayback: true });
    expect(state.playback.loadError).toBe(false);
  });

  it('waits for a verified preview at ended and resumes from the readiness event', async () => {
    const readiness: Record<string, 'pending' | 'ready'> = { 'next0000001': 'pending' };
    const next: Track = { id: 'next0000001', title: 'Next', artist: 'Artist', source: 'preview' };
    const { actions, state, audioService, deck, initStore, fireDeckEvent, firePreviewStatus } = await loadStore({
      __previewPreparationState: (id: string) => readiness[id] ?? 'pending',
    });
    initStore();
    actions.playFrom([t1, next], 0);
    fireDeckEvent('playing');
    (deck as unknown as { currentTime: number; duration: number }).currentTime = 180;
    fireDeckEvent('ended');

    expect(state.playback.phase).toBe('starved');
    expect(audioService.load).toHaveBeenCalledTimes(1);
    readiness[next.id] = 'ready';
    firePreviewStatus(next.id, { state: 'ready' });

    expect(state.playback.currentTrack?.id).toBe(next.id);
    expect(audioService.load).toHaveBeenCalledTimes(2);
  });

  it('drops an unavailable context occurrence and stages the next track in that context', async () => {
    const failed: Track = { id: 'fail0000001', title: 'Failed', artist: 'Artist', source: 'preview' };
    const healthy: Track = { id: 'good0000001', title: 'Healthy', artist: 'Artist', source: 'preview' };
    const readiness: Record<string, 'pending' | 'ready'> = {
      [failed.id]: 'pending',
      [healthy.id]: 'ready',
    };
    const { actions, state, audioService, initStore, fireDeckEvent, firePreviewStatus } = await loadStore({
      __previewPreparationState: (id: string) => readiness[id] ?? 'pending',
    });
    initStore();
    actions.playFrom([t1, failed, healthy], 0);
    fireDeckEvent('playing');

    firePreviewStatus(failed.id, { state: 'unavailable', retry_after: 30 });

    expect(state.playback.queue.some((entry) => entry.id === failed.id)).toBe(false);
    expect(state.playback.queue[1].id).toBe(healthy.id);
    expect(audioService.stage).toHaveBeenLastCalledWith(`/preview/${healthy.id}`, expect.any(Number));
  });

  it('keeps the outgoing Auto track alive when the incoming deck fails', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    let mixCallbacks: { onError: () => void } | null = null;
    const armTransition = vi.fn((
      _url: string,
      _plan: unknown,
      callbacks: { onError: () => void },
    ) => {
      mixCallbacks = callbacks;
    });
    const { actions, state, audioService, toastError } = await loadStore(
      { planDjQueue },
      { armTransition },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));
    const failed = state.playback.queue[1];

    await actions.autoSkip();
    expect(armTransition).toHaveBeenCalledOnce();
    expect(mixCallbacks).not.toBeNull();
    mixCallbacks!.onError();

    expect(state.playback.currentTrack?.id).toBe('current');
    expect(state.playback.isPlaying).toBe(true);
    expect(state.playback.loadError).toBe(false);
    expect(state.playback.queue.some((entry) => entry.queueId === failed.queueId)).toBe(false);
    expect(audioService.load).toHaveBeenCalledTimes(1);
    expect(toastError).toHaveBeenCalled();
  });

  it('arms Auto only with server-confirmed bytes and promotes a prepared fallback', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    const armTransition = vi.fn();
    const readiness: Record<string, 'streamable' | 'ready'> = {
      'route-00001': 'streamable',
      'route-00002': 'ready',
    };
    const { actions, state, initStore, fireDeckEvent, deck } = await loadStore(
      {
        planDjQueue,
        refineDjTransition: vi.fn().mockResolvedValue({ measured: false }),
        __previewPreparationState: (id: string) => readiness[id] ?? 'streamable',
      },
      { armTransition },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    initStore();
    actions.playFrom([current], 0);
    fireDeckEvent('playing');
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    (deck as unknown as { currentTime: number }).currentTime = 150;
    fireDeckEvent('timeupdate');
    expect(armTransition).not.toHaveBeenCalled();
    expect(state.playback.queue[1].id).toBe('route-00002');

    fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledOnce();
    expect(armTransition.mock.calls[0][0]).toBe('/preview/route-00002');
  });

  it('retries pending analysis and network errors until a measured seam arrives, with one request in flight', async () => {
    let now = 10_000;
    const clock = vi.spyOn(performance, 'now').mockImplementation(() => now);
    const pending = deferred<{ measured: boolean }>();
    const measured = { technique: 'bass_swap', out_cue: 170, in_cue: 2, overlap_seconds: 8,
      overlap_bars: 4, playback_rate: 1.01, confidence: .9, sync: PULSE_SYNC };
    const refineDjTransition = vi.fn().mockReturnValueOnce(pending.promise)
      .mockRejectedValueOnce(new Error('temporary network failure'))
      .mockResolvedValue({ measured: true, transition: measured });
    const armTransition = vi.fn();
    const { actions, state, initStore, fireDeckEvent, deck } = await loadStore(
      { planDjQueue: vi.fn().mockResolvedValue(autoPlan(['route-00001'])), refineDjTransition,
        __previewPreparationState: () => 'ready' }, { armTransition });
    try {
      initStore();
      actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', duration: 180 }], 0);
      fireDeckEvent('playing'); actions.enterAutoMode();
      await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));
      (deck as unknown as { currentTime: number }).currentTime = 110;
      fireDeckEvent('timeupdate');
      expect(refineDjTransition).toHaveBeenCalledTimes(1);
      now += 2_000; fireDeckEvent('timeupdate');
      expect(refineDjTransition).toHaveBeenCalledTimes(1);
      pending.resolve({ measured: false }); await flush();
      fireDeckEvent('timeupdate'); await flush();
      expect(refineDjTransition).toHaveBeenCalledTimes(2);
      fireDeckEvent('timeupdate');
      expect(refineDjTransition).toHaveBeenCalledTimes(2);
      now += 2_000; fireDeckEvent('timeupdate'); await flush();
      expect(refineDjTransition).toHaveBeenCalledTimes(3);
      const next = state.playback.queue[1];
      expect(state.autoMode.plan[next.queueId].transition).toMatchObject(measured);
      now += 2_000; fireDeckEvent('timeupdate');
      expect(refineDjTransition).toHaveBeenCalledTimes(3);
      (deck as unknown as { currentTime: number }).currentTime = 126;
      fireDeckEvent('timeupdate');
      expect(armTransition).toHaveBeenCalledOnce();
      expect(armTransition.mock.calls[0][1]).toMatchObject({ technique: 'bass_swap', confidence: .9 });
    } finally { actions.exitAutoMode(); clock.mockRestore(); }
  });

  it.each([...structuralVectors, ...echoVectors, ...metricVectors])('executes the shared server plan $name without moving its cues', async (vector) => {
    const armTransition = vi.fn();
    const response = autoPlan(['route-00001']);
    const planDjQueue = vi.fn().mockResolvedValue({ ...response,
      items: response.items.map(item => ({ ...item, transition: vector.transition })) });
    const { actions, state, initStore, fireDeckEvent, deck } = await loadStore(
      { planDjQueue, __previewPreparationState: () => 'ready' }, { armTransition });
    initStore();
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Synthetic', duration: vector.duration }], 0);
    (deck as unknown as { duration: number }).duration = vector.duration;
    fireDeckEvent('playing'); actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));
    (deck as unknown as { currentTime: number }).currentTime = (vector.resolved?.out_cue ?? vector.transition.out_cue) - 44;
    fireDeckEvent('timeupdate');
    expect(armTransition, vector.name).toHaveBeenCalledOnce();
    expect(armTransition.mock.calls[0][1], vector.name).toMatchObject({
      technique: vector.transition.technique, out_cue: vector.transition.out_cue,
      in_cue: vector.transition.in_cue, overlap_seconds: vector.transition.overlap_seconds,
      playback_rate: vector.transition.playback_rate,
      ...vector.resolved,
      ...(vector.transition.echo_delay_seconds != null ? { echo_delay_seconds: vector.transition.echo_delay_seconds } : {}),
      // Plans for a shared tempo reach the mixer with both deck speeds.
      ...(vector.transition.out_playback_rate != null ? { out_playback_rate: vector.transition.out_playback_rate,
        out_rate_ramp: vector.transition.out_rate_ramp } : {}),
    });
    actions.exitAutoMode();
  });

  it('ignores analysis that arrives after the conservative seam is committed', async () => {
    const pending = deferred<{ measured: boolean; transition: { confidence: number } }>();
    const refineDjTransition = vi.fn().mockReturnValue(pending.promise);
    const armTransition = vi.fn();
    const { actions, state, initStore, fireDeckEvent, deck } = await loadStore(
      { planDjQueue: vi.fn().mockResolvedValue(autoPlan(['route-00001'])), refineDjTransition,
        __previewPreparationState: () => 'ready' }, { armTransition });
    initStore();
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', duration: 180 }], 0);
    fireDeckEvent('playing'); actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));
    (deck as unknown as { currentTime: number }).currentTime = 110;
    fireDeckEvent('timeupdate');
    expect(refineDjTransition).toHaveBeenCalledOnce();
    (deck as unknown as { currentTime: number }).currentTime = 130;
    fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledOnce();
    const next = state.playback.queue[1];
    const original = state.autoMode.plan[next.queueId].transition;
    pending.resolve({ measured: true, transition: { confidence: .9 } }); await flush();
    expect(state.autoMode.plan[next.queueId].transition).toBe(original);
    expect(armTransition.mock.calls[0][1]).toMatchObject({ technique: 'safe_fade' });
    actions.exitAutoMode();
  });

  it('plays each Auto song to the end of its file and cuts into the next when mixing is off', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    const armTransition = vi.fn();
    const refineDjTransition = vi.fn().mockResolvedValue({ measured: false });
    const setDjMixing = vi.fn().mockResolvedValue({ dj_mixing: false });
    const { actions, state, initStore, fireDeckEvent, deck } = await loadStore(
      { planDjQueue, refineDjTransition, setDjMixing, __previewPreparationState: () => 'ready' },
      { armTransition },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    initStore();
    expect(await actions.setDjMixing(false)).toBe(true);
    expect(setDjMixing).toHaveBeenCalledWith(false);
    expect(localStorage.getItem('djMixing')).toBe('off');
    actions.playFrom([current], 0);
    fireDeckEvent('playing');
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    // A mix out of this song would already be committed here: its cue sits
    // before the end. A whole song is committed against the end of its file.
    (deck as unknown as { currentTime: number }).currentTime = 130;
    fireDeckEvent('timeupdate');
    expect(armTransition).not.toHaveBeenCalled();

    (deck as unknown as { currentTime: number }).currentTime = 136;
    fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledOnce();
    expect(armTransition.mock.calls[0][1]).toEqual({
      technique: 'direct', out_cue: 180, in_cue: 0, overlap_seconds: 0, overlap_bars: 0, playback_rate: 1, confidence: 0,
    });
    expect(state.autoMode.transition.technique).toBe('direct');
    // Measuring the pair only serves a blend, and there will be none.
    expect(refineDjTransition).not.toHaveBeenCalled();
  });

  it('skips straight into the next Auto song when mixing is off', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    const armTransition = vi.fn();
    const { actions, state } = await loadStore(
      { planDjQueue, setDjMixing: vi.fn().mockResolvedValue({ dj_mixing: false }) },
      { armTransition },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    await actions.setDjMixing(false);
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    await actions.autoSkip();
    expect(armTransition).toHaveBeenCalledOnce();
    expect(armTransition.mock.calls[0][1]).toMatchObject({
      technique: 'direct', out_cue: 0, in_cue: 0, overlap_seconds: 0, playback_rate: 1,
    });
  });

  it('keeps the DJ mixing when the account cannot save the change', async () => {
    const { actions, state, toastError } = await loadStore({
      setDjMixing: vi.fn().mockRejectedValue(new Error('offline')),
    });
    expect(await actions.setDjMixing(false)).toBe(false);
    expect(state.playback.djMixing).toBe(true);
    expect(localStorage.getItem('djMixing')).toBe('on');
    expect(toastError).toHaveBeenCalled();
  });

  it('stops on the exact Auto track that failed after handoff instead of cascading', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    const recover = vi.fn().mockRejectedValue(new Error('503'));
    const { actions, state, audioService, deck, initStore, fireDeckEvent } = await loadStore(
      { planDjQueue },
      { recover },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    initStore();
    actions.playFrom([current], 0);
    fireDeckEvent('playing');
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    (deck as unknown as { currentSrc: string }).currentSrc = '/preview/current';
    fireDeckEvent('error');
    await flush();

    expect(recover).toHaveBeenCalledOnce();
    expect(state.playback.currentTrack?.id).toBe('current');
    expect(state.playback.index).toBe(0);
    expect(state.playback.loadError).toBe(true);
    expect(state.playback.isPlaying).toBe(false);
    expect(audioService.load).toHaveBeenCalledTimes(1);

    actions.retryCurrent();
    expect(state.playback.currentTrack?.id).toBe('current');
    expect(audioService.load).toHaveBeenCalledTimes(1);
    expect(audioService.recover).toHaveBeenCalledTimes(2);
  });

  it('pauses automatic handoffs after repeated failures instead of burning the whole route', async () => {
    // The incident this pins: a station-wide upstream outage failed every
    // candidate the same way, and nothing stopped the runway from re-arming
    // the next one on the very next `timeupdate` — clearing an entire
    // eight-song route in an instant, none of it ever heard.
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    let mixCallbacks: { onError: () => void } | null = null;
    const armTransition = vi.fn((
      _url: string,
      _plan: unknown,
      callbacks: { onError: () => void },
    ) => {
      mixCallbacks = callbacks;
    });
    const { actions, state, initStore, fireDeckEvent, deck, toastError } = await loadStore(
      {
        planDjQueue,
        // Within the refine window too; the conservative fallback plan is fine.
        refineDjTransition: vi.fn().mockResolvedValue({ measured: false }),
      },
      { armTransition },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    initStore();
    actions.playFrom([current], 0);
    fireDeckEvent('playing');
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    // Within COMMIT_LEAD_SECONDS of the (untrusted, fallback) out-cue: every
    // `timeupdate` from here re-satisfies the automatic commit condition.
    (deck as unknown as { currentTime: number }).currentTime = 150;

    fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledTimes(1);
    mixCallbacks!.onError();
    expect(toastError).toHaveBeenLastCalledWith('Track unavailable — skipping');

    fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledTimes(2);
    mixCallbacks!.onError();
    expect(toastError).toHaveBeenLastCalledWith(
      'Previews unavailable right now — DJ will try again shortly',
    );

    // The breaker is open: a third automatic candidate is never even tried,
    // and the original track — never interrupted through any of this — is
    // still what is playing.
    const routeLength = state.playback.queue.length;
    fireDeckEvent('timeupdate');
    expect(armTransition).toHaveBeenCalledTimes(2);
    expect(state.playback.queue.length).toBe(routeLength);
    expect(state.playback.currentTrack?.id).toBe('current');
  });

  it('does not gate a listener-requested skip behind the automatic breaker', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan([
      'route-00001', 'route-00002', 'route-00003', 'route-00004',
      'route-00005', 'route-00006', 'route-00007', 'route-00008',
    ]));
    const armTransition = vi.fn();
    const { actions, state, initStore, fireDeckEvent } = await loadStore(
      { planDjQueue },
      { armTransition },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    initStore();
    actions.playFrom([current], 0);
    fireDeckEvent('playing');
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    await actions.autoSkip();
    await actions.autoSkip();
    await actions.autoSkip();

    // Three listener-requested skips, none of them counted toward the
    // automatic breaker — every one reached `armTransition`.
    expect(armTransition).toHaveBeenCalledTimes(3);
  });
});

describe('Playback queue lanes', () => {
  it('keeps explicit requests ahead of a finite context with FIFO add and LIFO play-next', async () => {
    const { actions, state } = await loadStore();
    const context = [
      { id: 'c0', title: 'Context 0', artist: 'A' },
      { id: 'c1', title: 'Context 1', artist: 'A' },
      { id: 'c2', title: 'Context 2', artist: 'A' },
    ];
    const add1 = { id: 'add-1', title: 'Add 1', artist: 'Me' };
    const add2 = { id: 'add-2', title: 'Add 2', artist: 'Me' };
    const next1 = { id: 'next-1', title: 'Next 1', artist: 'Me' };
    const next2 = { id: 'next-2', title: 'Next 2', artist: 'Me' };

    actions.playFrom(context, 0, {
      context: { id: 'playlist:test', kind: 'playlist', label: 'Test' },
    });
    actions.enqueue(add1);
    actions.enqueue(add2);
    actions.playNext(next1);
    actions.playNext(next2);

    expect(state.playback.queue.map((track) => track.id)).toEqual([
      'c0',
      'next-2',
      'next-1',
      'add-1',
      'add-2',
      'c1',
      'c2',
    ]);
    expect(state.playback.queue.slice(1, 5).every((entry) => entry.queueLane === 'manual')).toBe(true);
    expect(state.playback.queue.slice(5).every((entry) => entry.queueLane === 'context')).toBe(true);
  });

  it('preserves manual occurrences when a new context is chosen and allows duplicates', async () => {
    const { actions, state } = await loadStore();
    const duplicate = { id: 'requested', title: 'Requested', artist: 'Me' };

    actions.playFrom([t1, t2], 0);
    actions.enqueue(duplicate);
    actions.enqueue(duplicate);
    actions.playFrom(
      [
        { id: 'fresh-0', title: 'Fresh 0', artist: 'B' },
        { id: 'fresh-1', title: 'Fresh 1', artist: 'B' },
      ],
      0,
      { context: { id: 'album:fresh', kind: 'album', label: 'Fresh' } },
    );

    expect(state.playback.queue.map((track) => track.id)).toEqual([
      'fresh-0',
      'requested',
      'requested',
      'fresh-1',
    ]);
    expect(state.playback.queue[1].queueId).not.toBe(state.playback.queue[2].queueId);
    actions.clearManualQueue();
    expect(state.playback.queue.map((track) => track.id)).toEqual(['fresh-0', 'fresh-1']);
  });

  it('does not shuffle or repeat manual requests as context', async () => {
    const { actions, state } = await loadStore();
    actions.playFrom(
      [
        { id: 'c0', title: 'Context 0', artist: 'A' },
        { id: 'c1', title: 'Context 1', artist: 'A' },
        { id: 'c2', title: 'Context 2', artist: 'A' },
      ],
      0,
    );
    actions.enqueue({ id: 'manual', title: 'Manual', artist: 'Me' });
    actions.toggleShuffle();
    expect(state.playback.queue[1].id).toBe('manual');

    actions.cycleRepeat();
    while (state.playback.index < state.playback.queue.length - 1) actions.next();
    actions.next();
    expect(state.playback.queue.every((entry) => entry.queueLane === 'context')).toBe(true);
    expect(state.playback.currentTrack?.id).toBe('c0');
  });
});

describe('Contextual queue', () => {
  const album = { id: 'album:record', kind: 'album' as const, label: 'Record', destination: '/album/Record?artist=Band' };
  /** A catalog song the context holds before it has been matched to a video. */
  const unmatched = (title: string) => ({
    id: `pending:${title}`,
    title,
    artist: 'Band',
    source: 'preview' as const,
    pendingResolve: { catalogItemId: `deezer:${title}`, artist: 'Band', title },
  });
  const matched = (title: string): Track => ({ id: `vid-${title}`, title, artist: 'Band', source: 'preview' });
  const byTitle = (videos: Record<string, string | null>) =>
    vi.fn(async ({ title }: { title: string }) => ({ video_id: title in videos ? videos[title] : `vid-${title}` }));

  it('plays from the tapped song and matches only what comes next, in order', async () => {
    const resolveCatalogItem = byTitle({});
    const { actions, state, audioService, initStore, fireDeckEvent } = await loadStore({ resolveCatalogItem });
    initStore();

    actions.playFrom([unmatched('a'), matched('b'), unmatched('c'), unmatched('d')], 1, { context: album });
    expect(state.playback.index).toBe(1);
    expect(state.playback.currentTrack?.id).toBe('vid-b');
    expect(resolveCatalogItem).not.toHaveBeenCalled();

    fireDeckEvent('playing');
    await flush();
    expect(resolveCatalogItem.mock.calls.map(([body]) => body.title)).toEqual(['c', 'd']);
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['pending:a', 'vid-b', 'vid-c', 'vid-d']);
    expect(state.playback.queue.every((entry) => entry.queueContext?.destination === album.destination)).toBe(true);

    actions.next();
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/vid-c', expect.any(Number));
    // Going back reaches a song nobody matched yet: it is matched, then played.
    actions.prev();
    actions.prev();
    await flush();
    expect(state.playback.currentTrack?.id).toBe('vid-a');
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/vid-a', expect.any(Number));
  });

  it('names a song that is still being matched at once, and loads it when the match lands', async () => {
    const match = deferred<{ video_id: string | null }>();
    const resolveCatalogItem = vi.fn().mockReturnValue(match.promise);
    const { actions, state, audioService } = await loadStore({ resolveCatalogItem });

    actions.playFrom([t1, unmatched('c')], 0, { context: album });
    audioService.load.mockClear();
    actions.next();

    expect(state.playback.currentTrack?.title).toBe('c');
    expect(state.playback.phase).toBe('loading');
    expect(audioService.pause).toHaveBeenCalled();
    expect(audioService.load).not.toHaveBeenCalled();

    match.resolve({ video_id: 'vid-c' });
    await flush();
    expect(state.playback.currentTrack?.id).toBe('vid-c');
    expect(audioService.load).toHaveBeenCalledWith('/preview/vid-c', expect.any(Number));
  });

  it('takes a song asked for before it was matched, and matches it as its turn nears', async () => {
    const resolveCatalogItem = byTitle({});
    const { actions, state, audioService, initStore, fireDeckEvent } = await loadStore({ resolveCatalogItem });
    initStore();

    actions.playFrom([t1], 0);
    fireDeckEvent('playing');
    actions.enqueue(unmatched('later'));
    actions.playNext(unmatched('soon'));
    await flush();

    expect(state.playback.queue.map((entry) => [entry.id, entry.queueSource])).toEqual([
      ['t1', expect.anything()], ['vid-soon', 'play_next'], ['vid-later', 'add_to_queue'],
    ]);
    expect(state.playback.queue.some((entry) => entry.pendingResolve)).toBe(false);
    actions.next();
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/vid-soon', expect.any(Number));
  });

  it('skips a context song the engine cannot find, keeping the rest of the context', async () => {
    const resolveCatalogItem = byTitle({ c: null });
    const { actions, state, audioService, toastError } = await loadStore({ resolveCatalogItem });

    actions.playFrom([t1, unmatched('c'), unmatched('d')], 0, { context: album });
    actions.next();
    await flush();

    expect(toastError).toHaveBeenCalled();
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t1', 'vid-d']);
    expect(state.playback.currentTrack?.id).toBe('vid-d');
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/vid-d', expect.any(Number));
  });

  it('lets an upcoming song that cannot be found leave without touching the one playing', async () => {
    const resolveCatalogItem = byTitle({ c: null });
    const { actions, state, initStore, fireDeckEvent } = await loadStore({ resolveCatalogItem });
    initStore();

    actions.playFrom([t1, unmatched('c'), unmatched('d')], 0, { context: album });
    fireDeckEvent('playing');
    await flush();

    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t1', 'vid-d']);
    expect(state.playback.index).toBe(0);
    expect(state.playback.currentTrack?.id).toBe('t1');
  });

  it('removes the context: the song and the requests stay, Autoplay follows, a late match restores nothing', async () => {
    const match = deferred<{ video_id: string | null }>();
    const resolveCatalogItem = vi.fn().mockReturnValue(match.promise);
    const relatedYouTube = vi.fn().mockResolvedValue(
      Array.from({ length: 8 }, (_, index) => ({ id: `auto-${index}`, title: `Auto ${index}`, channel: 'Related' })),
    );
    const { actions, state, initStore, fireDeckEvent } = await loadStore({ resolveCatalogItem, relatedYouTube });
    initStore();

    actions.playFrom([t1, unmatched('c'), t2], 0, { context: album });
    actions.enqueue({ id: 'asked', title: 'Asked', artist: 'Me' });
    fireDeckEvent('playing');
    await flush();
    expect(resolveCatalogItem).toHaveBeenCalledTimes(1);

    actions.removeContext();
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t1', 'asked']);
    expect(state.playback.currentTrack?.id).toBe('t1');

    match.resolve({ video_id: 'vid-c' });
    await vi.waitFor(() =>
      expect(state.playback.queue.some((entry) => entry.queueSource === 'autoplay')).toBe(true),
    );
    expect(state.playback.queue.slice(0, 2).map((entry) => entry.id)).toEqual(['t1', 'asked']);
    expect(state.playback.queue.some((entry) => entry.id === 'vid-c')).toBe(false);
    expect(state.playback.queue.some((entry) => entry.queueLane === 'context' && entry !== state.playback.queue[0])).toBe(false);
  });

  it('ends repeat-all with the context it was going round', async () => {
    const { actions, state } = await loadStore();
    actions.playFrom([t1, t2], 0, { context: album });
    while (state.playback.repeat !== 'all') actions.cycleRepeat();

    actions.removeContext();
    expect(state.playback.repeat).toBe('off');
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t1']);
  });

  it('never interrupts a selection that is still being matched when the context goes', async () => {
    const match = deferred<{ video_id: string | null }>();
    const resolveCatalogItem = vi.fn().mockReturnValue(match.promise);
    const { actions, state, audioService } = await loadStore({ resolveCatalogItem });

    actions.playFrom([t1, unmatched('c'), unmatched('d')], 0, { context: album });
    actions.next();
    actions.removeContext();
    expect(state.playback.queue.map((entry) => entry.title)).toEqual(['One', 'c']);

    match.resolve({ video_id: 'vid-c' });
    await flush();
    // The match in flight for the playing selection was never abandoned.
    expect(resolveCatalogItem).toHaveBeenCalledTimes(1);
    expect(state.playback.currentTrack?.id).toBe('vid-c');
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/vid-c', expect.any(Number));
  });

  it('holds a selection paused while it is matched, and play loads the match', async () => {
    const match = deferred<{ video_id: string | null }>();
    const resolveCatalogItem = vi.fn().mockReturnValue(match.promise);
    const { actions, state, audioService } = await loadStore({ resolveCatalogItem });

    actions.playFrom([t1, unmatched('c')], 0, { context: album });
    actions.next();
    actions.pausePlayback();
    audioService.load.mockClear();

    match.resolve({ video_id: 'vid-c' });
    await flush();
    expect(state.playback.phase).toBe('paused');
    expect(audioService.load).not.toHaveBeenCalled();

    actions.resumePlayback();
    expect(audioService.resume).not.toHaveBeenCalled();
    expect(audioService.load).toHaveBeenCalledWith('/preview/vid-c', expect.any(Number));
  });

  it('forgets the old context when a new one is chosen', async () => {
    const match = deferred<{ video_id: string | null }>();
    const resolveCatalogItem = vi.fn().mockReturnValue(match.promise);
    const { actions, state, initStore, fireDeckEvent } = await loadStore({ resolveCatalogItem });
    initStore();

    actions.playFrom([t1, unmatched('c')], 0, { context: album });
    fireDeckEvent('playing');
    await flush();
    const signal = resolveCatalogItem.mock.calls[0][1] as AbortSignal;

    actions.playFrom([t2], 0);
    expect(signal.aborted).toBe(true);
    match.resolve({ video_id: 'vid-c' });
    await flush();
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t2']);
  });

  it('cues nothing for a restored song that was never matched, and matches it on play', async () => {
    const pending = { ...unmatched('c'), queueId: 'q-c', queueLane: 'context', queueSource: 'album', queueContext: album };
    const resolveCatalogItem = byTitle({});
    const { actions, state, audioService } = await loadStore({
      resolveCatalogItem,
      getPlaybackState: vi.fn().mockResolvedValue({
        device_id: 'dev1',
        track_id: pending.id,
        track: pending,
        position_sec: 0,
        is_playing: false,
        updated_at: Date.now() / 1000,
        session: {
          v: 1, mode: 'now_playing', queue: [pending], index: 0, shuffle: false, repeat: 'off',
          radio: { active: false, seedId: null }, auto: null,
        },
      }),
    });

    await actions.syncLibrary();
    await actions.checkResume();
    expect(state.playback.currentTrack?.title).toBe('c');
    expect(state.playback.queue[0].queueContext?.destination).toBe(album.destination);
    expect(audioService.prime).not.toHaveBeenCalled();

    actions.resumePlayback();
    await flush();
    expect(audioService.load).toHaveBeenLastCalledWith('/preview/vid-c', expect.any(Number));
  });
});

describe('Global Autoplay', () => {
  it('prepares a small generated tail near the end and keeps manual requests first', async () => {
    const relatedYouTube = vi.fn().mockResolvedValue(
      Array.from({ length: 10 }, (_, index) => ({
        id: `auto-${index}`,
        title: `Auto ${index}`,
        channel: 'Related',
      })),
    );
    const { actions, state } = await loadStore({ relatedYouTube });
    const context: Track[] = Array.from({ length: 4 }, (_, index) => ({
      id: `context-${index}`,
      title: `Context ${index}`,
      artist: 'A',
      youtube_id: `yt-context-${index}`,
    }));

    actions.playFrom(context, 0);
    await flush();
    expect(relatedYouTube).not.toHaveBeenCalled();

    actions.next();
    await vi.waitFor(() =>
      expect(state.playback.queue.some((entry) => entry.queueSource === 'autoplay')).toBe(true),
    );
    expect(state.playback.queue.slice(0, 4).map((entry) => entry.id)).toEqual([
      'context-0',
      'context-1',
      'context-2',
      'context-3',
    ]);

    actions.enqueue({ id: 'manual', title: 'Manual', artist: 'Me' });
    expect(state.playback.queue.map((entry) => entry.id)).toEqual([
      'context-0',
      'context-1',
      'manual',
      'context-2',
      'context-3',
    ]);
    expect(state.playback.queue[2].queueLane).toBe('manual');
  });

  it('is account-configurable and never runs for podcasts', async () => {
    const relatedYouTube = vi.fn().mockResolvedValue([
      { id: 'auto-1', title: 'Auto 1', channel: 'Related' },
    ]);
    const { actions, state, api } = await loadStore({ relatedYouTube });
    actions.playFrom([
      { id: 'episode', title: 'Episode', artist: 'Show', media_kind: 'podcast_episode' },
    ], 0);
    await flush();
    expect(relatedYouTube).not.toHaveBeenCalled();

    await actions.setAutoplayEnabled(false);
    expect(state.playback.autoplayEnabled).toBe(false);
    expect(api.setAutoplayEnabled).toHaveBeenCalledWith(false);
  });
});

describe('Auto Mode store contract', () => {
  it('drops generated branches but preserves the manual queue and playback preferences on exit', async () => {
    const related = Array.from({ length: 10 }, (_, i) => ({
      id: `auto-${i}`,
      title: `Auto ${i}`,
      channel: `Artist ${i}`,
    }));
    const { actions, state } = await loadStore({
      relatedYouTube: vi.fn().mockResolvedValue(related),
      searchYouTube: vi.fn().mockResolvedValue([{ id: 'yt-current' }]),
    });
    const paused: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
    const manual: Track = { id: 'manual', title: 'Manual next', artist: 'Listener' };
    actions.playFrom([paused], 0);
    actions.enqueue(manual);
    const wasPlaying = state.playback.isPlaying;
    actions.toggleShuffle();
    actions.cycleRepeat();
    actions.cycleRepeat();

    actions.enterAutoMode();
    expect(state.autoMode.active).toBe(true);
    expect(state.playback.isPlaying).toBe(wasPlaying);
    expect(state.playback.shuffle).toBe(false);
    expect(state.playback.repeat).toBe('off');
    expect(state.playback.queue.slice(0, 2).map((track) => track.id)).toEqual(['current', 'manual']);

    await vi.waitFor(() => expect(state.playback.queue.length).toBeGreaterThan(2));
    expect(state.playback.queue.slice(0, 2).map((track) => track.id)).toEqual(['current', 'manual']);

    actions.exitAutoMode();
    expect(state.autoMode.active).toBe(false);
    expect(state.playback.isPlaying).toBe(wasPlaying);
    expect(state.playback.shuffle).toBe(true);
    expect(state.playback.repeat).toBe('one');
    expect(state.playback.queue.map((track) => track.id)).toEqual(['current', 'manual']);
  });

  it('keeps every explicit request ahead of Auto Mode generation', async () => {
    const related = Array.from({ length: 10 }, (_, i) => ({ id: `auto-${i}`, title: `Auto ${i}`, channel: `Artist ${i}` }));
    const { actions, state } = await loadStore({
      relatedYouTube: vi.fn().mockResolvedValue(related),
      searchYouTube: vi.fn().mockResolvedValue([{ id: 'yt-current' }]),
    });
    const cur: Track = { id: 'current', title: 'Cur', artist: 'A', youtube_id: 'yt-current' };
    const manuals: Track[] = Array.from({ length: 5 }, (_, i) => ({ id: `m${i}`, title: `M${i}`, artist: 'L' }));
    actions.playFrom([cur], 0);
    manuals.forEach((track) => actions.enqueue(track));

    actions.enterAutoMode();
    expect(state.playback.queue.map((t) => t.id).slice(0, 6)).toEqual([
      'current',
      'm0',
      'm1',
      'm2',
      'm3',
      'm4',
    ]);

    await vi.waitFor(() => expect(state.playback.queue.length).toBeGreaterThan(6));
    expect(state.playback.queue.slice(0, 6).map((t) => t.id)).toEqual([
      'current',
      'm0',
      'm1',
      'm2',
      'm3',
      'm4',
    ]);
    actions.exitAutoMode();
  });

  it('keeps Auto and treats a manual Play action as an immediate pivot', async () => {
    let mixCallbacks: {
      onDominant: () => void;
      onComplete: (position: number) => void;
    } | null = null;
    const armTransition = vi.fn((
      _url: string,
      _plan: unknown,
      callbacks: { onDominant: () => void; onComplete: (position: number) => void },
    ) => {
      mixCallbacks = callbacks;
    });
    const { actions, state } = await loadStore({
      relatedYouTube: vi.fn().mockResolvedValue([]),
      searchYouTube: vi.fn().mockResolvedValue([{ id: 'yt-current' }]),
    }, { armTransition });
    const current: Track = { id: 'current', title: 'Current', artist: 'A', youtube_id: 'yt-current' };
    const later: Track = { id: 'later', title: 'Later', artist: 'B' };
    const now: Track = { id: 'now', title: 'Now', artist: 'C' };
    actions.playFrom([current], 0);
    actions.enterAutoMode();

    actions.enqueue(later);
    actions.playNext({ ...later, id: 'next' });
    expect(state.autoMode.active).toBe(true);

    actions.playNow(now);
    expect(state.autoMode.active).toBe(true);
    expect(state.playback.currentTrack?.id).toBe('current');
    expect(state.playback.queue[state.playback.index + 1]?.id).toBe('now');
    expect(armTransition).toHaveBeenCalledOnce();

    mixCallbacks!.onDominant();
    expect(state.playback.currentTrack?.id).toBe('now');
    expect(state.autoMode.sources.flatMap((source) => source.tracks.map((track) => track.id))).toEqual(['current']);
    expect(state.autoMode.heard.at(-1)).toMatchObject(now);
    mixCallbacks!.onComplete(0);
  });

  it('finishes the audible blend, then mixes the latest requested song', async () => {
    let phase: 'idle' | 'crossfading' = 'idle';
    const callbacks: Array<{
      onDominant: () => void;
      onComplete: (position: number) => void;
    }> = [];
    const armTransition = vi.fn((
      _url: string,
      _plan: unknown,
      handlers: { onDominant: () => void; onComplete: (position: number) => void },
    ) => callbacks.push(handlers));
    const { actions, state } = await loadStore({}, {
      armTransition,
      mixPhase: vi.fn(() => phase),
    });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'A' }], 0);
    actions.enterAutoMode();

    actions.playNow({ id: 'first', title: 'First', artist: 'B' });
    phase = 'crossfading';
    callbacks[0].onDominant();
    actions.playNow({ id: 'second', title: 'Second', artist: 'C' });
    actions.playNow({ id: 'latest', title: 'Latest', artist: 'D' });
    expect(armTransition).toHaveBeenCalledOnce();
    expect(state.playback.currentTrack?.id).toBe('first');

    phase = 'idle';
    callbacks[0].onComplete(0);
    await flush();
    expect(armTransition).toHaveBeenCalledTimes(2);
    expect(armTransition.mock.calls[1][0]).toBe('/stream/latest');
    expect(state.autoMode.active).toBe(true);
  });

  it('opens an empty DJ session from the collection chosen as its source', async () => {
    const sourcePlan = {
      ...autoPlan(['after-opening']),
      v: 6 as const,
      opening: {
        id: 'opening', title: 'Opening', artist: 'Selector', source: 'preview' as const,
        source_pool: 'related' as const,
        recommendation_identity: 'music:youtube:opening', recommendation_source: 'auto_mode' as const,
      },
    };
    const planDjQueue = vi.fn().mockResolvedValue(sourcePlan);
    const { actions, state, audioService } = await loadStore({ planDjQueue });
    actions.enterAutoMode();
    actions.addAutoSource([
      { id: 'opening', title: 'Opening', artist: 'Selector', source: 'preview' },
      { id: 'other', title: 'Other', artist: 'Selector', source: 'preview' },
    ], 'Selected album');

    await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('opening'));
    expect(state.autoMode.active).toBe(true);
    expect(state.playback.queue.map((track) => track.id)).toEqual(['opening', 'after-opening']);
    expect(planDjQueue.mock.calls[0][0]).not.toHaveProperty('seed');
    expect(audioService.load).toHaveBeenCalledWith('/preview/opening', UNMEASURED_LEVEL);
  });

  it.each([false, true])('retries source opening automatically unless the session exited: %s', async (exit) => {
    const planDjQueue = vi.fn().mockRejectedValueOnce(new Error('offline')).mockResolvedValue({
      ...autoPlan(['next-1', 'next-2', 'next-3', 'next-4', 'next-5', 'next-6', 'next-7', 'next-8']),
      opening: { id: 'opening', title: 'Opening', artist: 'Selector', source: 'preview',
        source_pool: 'related', recommendation_identity: 'music:youtube:opening' },
    });
    const { actions, state } = await loadStore({ planDjQueue });
    vi.useFakeTimers();
    actions.enterAutoMode();
    actions.addAutoSource([{ id: 'opening', title: 'Opening', artist: 'Selector' }], 'Source');
    await vi.advanceTimersByTimeAsync(0);
    expect(state.autoMode.phase).toBe('degraded');
    if (exit) actions.exitAutoMode();
    await vi.advanceTimersByTimeAsync(2_000);
    expect(planDjQueue).toHaveBeenCalledTimes(exit ? 1 : 2);
    expect(state.playback.currentTrack?.id).toBe(exit ? undefined : 'opening');
    actions.exitAutoMode();
    vi.useRealTimers();
  });

  it('asks before a podcast switches a DJ session back to Normal', async () => {
    const confirmDialog = vi.fn().mockResolvedValue(true);
    const { actions, state } = await loadStore({ __confirmDialog: confirmDialog });
    actions.playFrom([{ id: 'music', title: 'Music', artist: 'Artist' }], 0);
    actions.enterAutoMode();

    actions.playNow({
      id: 'episode', title: 'Episode', artist: 'Show', media_kind: 'podcast_episode',
    });
    expect(state.autoMode.active).toBe(true);
    await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('episode'));
    expect(confirmDialog).toHaveBeenCalledOnce();
    expect(state.autoMode.active).toBe(false);
  });

  /**
   * Entering is what starts the session, whatever the transport is doing.
   *
   * `isPlaying` used to be half of that decision, and it is false in more places
   * than "the listener pressed pause" — a page thawed after a spell frozen in a
   * pocket is the one that produced the report. Auto opened onto an empty route
   * that nothing but a play press would fill.
   */
  it('starts the session on entry, not on the next press of play', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1']));
    const { actions, state, audioService, initStore, fireDeckEvent } = await loadStore({ planDjQueue });
    initStore();
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
    actions.playFrom([current], 0);
    fireDeckEvent('play');
    fireDeckEvent('playing');
    await flush();
    fireDeckEvent('pause');
    expect(state.playback.isPlaying).toBe(false);
    audioService.resume.mockClear();

    actions.enterAutoMode();

    await vi.waitFor(() => expect(state.playback.queue.map((entry) => entry.id))
      .toEqual(['current', 'route-0', 'route-1']));
    expect(state.autoMode.phase).toBe('ready');
    expect(state.autoMode.heard).toEqual([expect.objectContaining({ id: 'current' })]);
    // A planned route is not a play request.
    expect(audioService.resume).not.toHaveBeenCalled();
    expect(state.playback.isPlaying).toBe(false);
  });

  it('takes direction from a source while the transport sits still', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 8 }, (_, i) => `route-${i}`)));
    const { actions, state, initStore, fireDeckEvent } = await loadStore({ planDjQueue });
    initStore();
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    fireDeckEvent('play');
    fireDeckEvent('playing');
    await flush();
    fireDeckEvent('pause');
    actions.enterAutoMode();
    await vi.waitFor(() => expect(planDjQueue).toHaveBeenCalledTimes(1));

    actions.addAutoSource([{ id: 'steer', title: 'Steer', artist: 'Someone' }], 'Steer');

    expect(state.autoMode.pendingDirection).toBe(true);
    await vi.waitFor(() => expect(planDjQueue).toHaveBeenCalledTimes(2), { timeout: 2000 });
    expect(state.playback.isPlaying).toBe(false);
  });

  it('can enter empty and a source never implies playback', async () => {
    const { actions, state } = await loadStore();
    actions.enterAutoMode();
    expect(state.autoMode.active).toBe(true);
    expect(state.autoMode.sources).toEqual([]);
    expect(state.playback.currentTrack).toBeNull();

    const source: Track = { id: 'source', title: 'Source', artist: 'Artist' };
    actions.addAutoSource([source], 'My selection');
    expect(state.playback.currentTrack).toBeNull();
    expect(state.autoMode.sources[0]).toMatchObject({ label: 'My selection', activation: 1 });
  });

  describe('entering with nothing playing', () => {
    const openingPlan = () => ({
      ...autoPlan(['after-opening']),
      v: 6 as const,
      opening: {
        id: 'opening', title: 'Opening', artist: 'Selector', source: 'preview' as const,
        source_pool: 'local' as const,
        recommendation_identity: 'music:youtube:opening', recommendation_source: 'auto_mode' as const,
      },
    });
    const favourite = (index: number): Track => ({
      id: `favourite0${index}`, title: `Favourite ${index}`, artist: 'Artist', source: 'preview',
    });

    it('lets the DJ choose the first song from the library and starts it', async () => {
      const planDjQueue = vi.fn().mockResolvedValue(openingPlan());
      const { actions, state, audioService } = await loadStore({
        planDjQueue,
        getLibrary: vi.fn().mockResolvedValue({ tracks: [t1, t2], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      });
      await actions.syncLibrary();

      actions.enterAutoMode();

      // The press is the only gesture that will ever vouch for this playback.
      expect(audioService.unlockAudio).toHaveBeenCalled();
      expect(state.autoMode.sources).toEqual([expect.objectContaining({ label: 'Library' })]);
      await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('opening'));
      const body = planDjQueue.mock.calls[0][0];
      expect(body).not.toHaveProperty('seed');
      expect(body.sources[0].tracks.map((track: Track) => track.id).sort()).toEqual(['t1', 't2']);
      expect(state.playback.queue.map((entry) => entry.id)).toEqual(['opening', 'after-opening']);
      expect(audioService.load).toHaveBeenCalledWith('/preview/opening', UNMEASURED_LEVEL);
    });

    it('prefers the songs marked out once there are enough of them to vary', async () => {
      const planDjQueue = vi.fn().mockResolvedValue(openingPlan());
      const { actions, state } = await loadStore({
        planDjQueue,
        getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      });
      await actions.syncLibrary();
      for (let index = 0; index < 8; index += 1) actions.toggleFavouriteTrack(favourite(index));

      actions.enterAutoMode();

      expect(state.autoMode.sources).toHaveLength(1);
      expect(state.autoMode.sources[0].label).toBe('Favourites');
      expect(state.autoMode.sources[0].tracks.map((track) => track.id).sort())
        .toEqual(Array.from({ length: 8 }, (_, index) => `favourite0${index}`));
      await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('opening'));
    });

    it('opens from Discover when the listener has no music yet', async () => {
      const planDjQueue = vi.fn().mockResolvedValue(openingPlan());
      const getDiscoveryMusicFeed = vi.fn().mockResolvedValue({
        items: [
          { id: 'rec', title: 'Recommended', artist: 'Someone', external_ids: { youtube_id: 'rec' } },
          { id: 'unplayable', title: 'Unresolved', artist: 'Someone', external_ids: {} },
        ],
      });
      const { actions, state } = await loadStore({ planDjQueue, getDiscoveryMusicFeed });

      actions.enterAutoMode();

      expect(state.autoMode.phase).toBe('planning');
      await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('opening'));
      expect(state.autoMode.sources).toEqual([expect.objectContaining({
        label: 'Discover',
        tracks: [expect.objectContaining({ id: 'rec', source: 'preview' })],
      })]);
    });

    it('says so when there is nothing at all to open from', async () => {
      const planDjQueue = vi.fn();
      const { actions, state } = await loadStore({
        planDjQueue,
        getDiscoveryMusicFeed: vi.fn().mockResolvedValue({ items: [] }),
      });

      actions.enterAutoMode();

      await vi.waitFor(() => expect(state.autoMode.activity).toMatchObject({ status: 'error', key: 'autoMode.noSeed' }));
      expect(state.autoMode.phase).toBe('idle');
      expect(state.autoMode.active).toBe(true);
      expect(planDjQueue).not.toHaveBeenCalled();
    });

    it('gives way to music the listener chose while it was still looking', async () => {
      const feed = deferred<{ items: unknown[] }>();
      const { actions, state } = await loadStore({
        planDjQueue: vi.fn().mockResolvedValue(openingPlan()),
        getDiscoveryMusicFeed: vi.fn(() => feed.promise),
      });
      actions.enterAutoMode();

      actions.addAutoSource([{ id: 'chosen', title: 'Chosen', artist: 'Listener' }], 'My pick');
      feed.resolve({ items: [{ id: 'rec', title: 'Recommended', artist: 'Someone', external_ids: { youtube_id: 'rec' } }] });
      await flush();

      expect(state.autoMode.sources.map((source) => source.label)).toEqual(['My pick']);
    });
  });

  it('starts an empty Auto session only when a song is placed in the route', async () => {
    const { actions, state } = await loadStore();
    actions.enterAutoMode();
    const placed: Track = { id: 'placed', title: 'Placed', artist: 'Listener' };

    await actions.placeAutoTrack(placed);

    expect(state.playback.currentTrack?.id).toBe('placed');
    expect(state.playback.queue[0].autoRoute).toMatchObject({ kind: 'user', placement: 'dj' });
    expect(state.autoMode.sources.flatMap((source) => source.tracks.map((track) => track.id))).toEqual(['placed']);
  });

  it('adds a running source and replans generated music without implying playback', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 8 }, (_, index) => `route-${index}`)));
    const { actions, state } = await loadStore({ planDjQueue });
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));
    const routeBefore = state.playback.queue.map((track) => track.queueId);

    actions.useAutoTrackAsSource(state.playback.queue[2]);

    expect(state.autoMode.sources.at(-1)).toMatchObject({ activation: 2, tracks: [expect.objectContaining({ id: 'route-1' })] });
    await vi.waitFor(() => expect(planDjQueue).toHaveBeenCalledTimes(2));
    expect(state.playback.queue[0].queueId).toBe(routeBefore[0]);
  });

  it('places a song in the existing route without making it a source or replacing neighbours', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 5 }, (_, index) => `route-${index}`)));
    const { actions, state } = await loadStore({ planDjQueue });
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(6));
    const neighbours = state.playback.queue.slice(1).map((entry) => entry.queueId);

    await actions.placeAutoTrack({ id: 'wanted', title: 'Wanted', artist: 'Listener' });

    const placed = state.playback.queue.find((entry) => entry.id === 'wanted');
    expect(placed?.autoRoute).toMatchObject({ kind: 'user', placement: 'dj' });
    expect(state.autoMode.sources.flatMap((source) => source.tracks.map((track) => track.id))).toEqual(['current']);
    expect(state.playback.queue.slice(1).filter((entry) => entry.id !== 'wanted').map((entry) => entry.queueId)).toEqual(neighbours);
    expect(planDjQueue).toHaveBeenCalledTimes(1);
  });

  it('keeps all collection occurrences through a bounded repair and a source replan', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1']));
    const { actions, state, api } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(3));
    const collection = Array.from({ length: 24 }, (_, index) => ({ id: `song-${index % 20}`, title: `Song ${index}`, artist: 'Listener' }));
    await actions.placeAutoTracks(collection);
    const requests = state.playback.queue.filter((row) => row.autoRoute?.kind === 'user');
    expect(requests).toHaveLength(24);
    expect(new Set(requests.map((row) => row.queueId)).size).toBe(24);
    await actions.repairAutoRoute();
    expect(api.repairDjRoute.mock.calls[0][0].route).toHaveLength(16);
    expect(state.playback.queue.filter((row) => row.autoRoute?.kind === 'user').map((row) => row.queueId)).toEqual(requests.map((row) => row.queueId));
    actions.addAutoSource([t2], 'Direction');
    await vi.waitFor(() => expect(planDjQueue).toHaveBeenCalledTimes(2));
    expect(state.playback.queue.filter((row) => row.autoRoute?.kind === 'user').map((row) => row.queueId)).toEqual(requests.map((row) => row.queueId));
  });

  it('rebases pending collection requests onto a changed route without resurrecting removed songs', async () => {
    const gate = deferred<{ placements: [] }>();
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1']));
    const { actions, state } = await loadStore({ planDjQueue, placeDjTracks: vi.fn().mockReturnValue(gate.promise) });
    actions.playFrom([t1], 0); actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(3));
    const pending = actions.placeAutoTracks([t2, t2]);
    const removed = state.playback.queue[1].queueId;
    actions.removeAutoRouteOccurrence(removed);
    gate.resolve({ placements: [] }); await pending;
    expect(state.playback.queue.some((row) => row.queueId === removed)).toBe(false);
    expect(state.playback.queue.filter((row) => row.id === t2.id)).toHaveLength(2);
    expect(state.playback.currentTrack?.id).toBe(t1.id);
  });

  it('discards a collection answer after leaving its session', async () => {
    const gate = deferred<{ placements: [] }>();
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0']));
    const { actions, state } = await loadStore({ planDjQueue, placeDjTracks: vi.fn().mockReturnValue(gate.promise) });
    actions.playFrom([t1], 0); actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));
    const pending = actions.placeAutoTracks([t2, t2]);
    actions.exitAutoMode();
    const ids = state.playback.queue.map((row) => row.queueId);
    gate.resolve({ placements: [] }); await pending;
    expect(state.playback.queue.map((row) => row.queueId)).toEqual(ids);
  });

  it('carries a bridge with the song it leads into, and pins only the song', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1', 'route-2', 'route-3']));
    const placeDjTrack = vi.fn().mockImplementation(async (body: { track: Track; requested_queue_id: string }) => ({
      v: 1,
      insert_at: 0,
      before_queue_id: null,
      requested_queue_id: body.requested_queue_id,
      items: [
        {
          id: 'bridge', youtube_id: 'bridge', title: 'Bridge', artist: 'DJ', source: 'preview',
          source_pool: 'related', recommendation_identity: 'music:youtube:bridge',
          recommendation_source: 'auto_mode', route_kind: 'bridge',
        },
        {
          id: body.track.id, youtube_id: body.track.id, title: body.track.title, artist: body.track.artist,
          source: 'preview', source_pool: 'related', recommendation_identity: `music:youtube:${body.track.id}`,
          recommendation_source: 'auto_mode', route_kind: 'user', request_id: body.requested_queue_id,
        },
      ],
      degraded: false,
    }));
    const { actions, state } = await loadStore({ planDjQueue, placeDjTrack });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(5));

    await actions.placeAutoTrack({ id: 'wanted', title: 'Wanted', artist: 'Listener' });
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(7));
    const bridge = state.playback.queue.find((entry) => entry.id === 'bridge')!;
    const wanted = state.playback.queue.find((entry) => entry.id === 'wanted')!;
    expect(bridge.autoRoute).toMatchObject({ kind: 'bridge', ownerQueueId: wanted.queueId });

    // Grabbing the bridge is a request to move what it leads into: on its own
    // it connects nothing, and it used to be deleted out from under the drag.
    actions.moveAutoRoute(bridge.queueId);

    expect(state.playback.queue.map((entry) => entry.id).slice(-2)).toEqual(['bridge', 'wanted']);
    expect(state.playback.queue.filter((entry) => entry.id === 'bridge')).toHaveLength(1);
    expect(state.playback.queue.at(-1)!.autoRoute).toMatchObject({ kind: 'user', placement: 'fixed' });
    expect(state.playback.queue.at(-2)!.autoRoute).toMatchObject({ kind: 'bridge', ownerQueueId: wanted.queueId });
  });

  it('keeps a bridged request whole when another song is moved in front of it or the route is replanned', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1', 'route-2', 'route-3']));
    const placeDjTrack = vi.fn().mockImplementation(async (body: { track: Track; requested_queue_id: string }) => ({
      v: 1, insert_at: 1, before_queue_id: null, requested_queue_id: body.requested_queue_id, degraded: false,
      items: [
        { id: 'bridge', youtube_id: 'bridge', title: 'Bridge', artist: 'DJ', source: 'preview', source_pool: 'related',
          recommendation_identity: 'music:youtube:bridge', recommendation_source: 'auto_mode', route_kind: 'bridge' },
        { id: body.track.id, youtube_id: body.track.id, title: body.track.title, artist: body.track.artist, source: 'preview',
          source_pool: 'related', recommendation_identity: `music:youtube:${body.track.id}`, recommendation_source: 'auto_mode', route_kind: 'user' },
      ],
    }));
    const { actions, state } = await loadStore({ planDjQueue, placeDjTrack });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(5));
    await actions.placeAutoTrack({ id: 'wanted', title: 'Wanted', artist: 'Listener' });
    const wanted = state.playback.queue.find((entry) => entry.id === 'wanted')!;
    const last = state.playback.queue.at(-1)!;

    const before = state.playback.queue[1];
    const seams = [...state.autoMode.staleSeams];
    actions.moveAutoRoute(before.queueId, wanted.queueId);
    expect(state.playback.queue[1].autoRoute?.kind).toBe('generated');
    expect(state.autoMode.staleSeams).toEqual(seams);

    // Dropped on the request, the song lands in front of its bridge.
    actions.moveAutoRoute(last.queueId, wanted.queueId);
    const ids = () => state.playback.queue.map((entry) => entry.id);
    expect(ids().indexOf(last.id) + 1).toBe(ids().indexOf('bridge'));
    expect(ids().indexOf('bridge') + 1).toBe(ids().indexOf('wanted'));

    planDjQueue.mockResolvedValue(autoPlan(['next-0', 'next-1', 'next-2', 'next-3', 'next-4', 'next-5']));
    actions.addAutoSource([t2], 'Direction');
    await vi.waitFor(() => expect(ids()).toContain('next-0'));
    expect(ids().indexOf('bridge') + 1).toBe(ids().indexOf('wanted'));
    expect(ids()).not.toContain('route-0');
  });

  it('does not reuse a discarded candidate’s transition for the following song', async () => {
    const plan = autoPlan(['t1', 'after-duplicate', 'after-accepted']);
    const transition = { technique: 'long_blend', out_cue: 120 };
    const planDjQueue = vi.fn().mockResolvedValue({
      ...plan, items: plan.items.map(item => ({ ...item, transition })),
    });
    const { actions, state } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(3));

    const [, first, second] = state.playback.queue;
    expect(first.id).toBe('after-duplicate');
    expect(state.autoMode.plan[first.queueId].transition).toBeUndefined();
    expect(state.autoMode.plan[second.queueId].transition).toMatchObject(transition);
  });

  it('uses the requested destination when an in-flight placement loses its bridge', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 6 }, (_, index) => `route-${index}`)));
    const gate = deferred<unknown>();
    const placeDjTrack = vi.fn().mockImplementationOnce(async (body: { track: Track; requested_queue_id: string }) => ({
      insert_at: 3,
      items: [
        { ...autoPlan(['bridge']).items[0], route_kind: 'bridge' },
        { ...body.track, route_kind: 'user' },
      ],
    })).mockReturnValueOnce(gate.promise);
    const { actions, state } = await loadStore({ planDjQueue, placeDjTrack });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(7));
    await actions.placeAutoTrack({ id: 'wanted', title: 'Wanted', artist: 'Listener' });
    const wanted = state.playback.queue.find(row => row.id === 'wanted')!;
    const bridge = state.playback.queue.find(row => row.id === 'bridge')!;

    const pending = actions.placeAutoTrack(t2, wanted.queueId);
    expect(placeDjTrack.mock.calls[1][0].before_queue_id).toBe(bridge.queueId);
    actions.removeAutoRouteOccurrence(bridge.queueId);
    gate.resolve({});
    await pending;

    const ids = state.playback.queue.map(row => row.id);
    expect(ids.slice(1, 6)).toEqual(['route-0', 'route-1', 'route-2', t2.id, 'wanted']);
  });

  it('never moves a route entry in front of the song that is playing', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1', 'route-2']));
    const { actions, state } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(4));
    const last = state.playback.queue[3];

    actions.moveAutoRoute(last.queueId, state.playback.queue[0].queueId);

    expect(state.playback.queue[0].id).toBe('current');
    expect(state.playback.queue[1].queueId).toBe(last.queueId);
    expect(state.playback.index).toBe(0);
  });

  it('names the joins a move opens and offers the repair that closes them', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1', 'route-2', 'route-3']));
    const { actions, state, toastAction } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(5));
    const [, moved, closed, before] = state.playback.queue;

    actions.moveAutoRoute(moved.queueId, before.queueId);

    // The three joins that changed: into the moved song, into the one that
    // closed over the gap it left, and into the one it now sits in front of.
    expect([...state.autoMode.staleSeams].sort())
      .toEqual([moved.queueId, closed.queueId, before.queueId].sort());
    expect(state.playback.queue.map((entry) => entry.queueId))
      .toEqual([state.playback.queue[0].queueId, closed.queueId, moved.queueId, before.queueId, state.playback.queue[4].queueId]);
    expect(toastAction.mock.calls.at(-1)![1]).toBe('Fix mix');

    toastAction.mock.calls.at(-1)![2]();
    await vi.waitFor(() => expect(state.autoMode.staleSeams).toEqual([]));
  });

  it('composes source membership with an existing route occurrence independently', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0', 'route-1']));
    const { actions, state } = await loadStore({ planDjQueue });
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(3));
    const occurrence = state.playback.queue[1];

    actions.useAutoTrackAsSource(occurrence);
    expect(state.autoMode.sources.at(-1)?.tracks[0].id).toBe(occurrence.id);
    expect(state.playback.queue.some((entry) => entry.queueId === occurrence.queueId)).toBe(true);
    actions.removeAutoSource(state.autoMode.sources.at(-1)!.id);
    expect(state.playback.queue.some((entry) => entry.queueId === occurrence.queueId)).toBe(true);
  });

  it('distinguishes neutral removal from an exact session avoidance', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 8 }, (_, index) => `route-${index}`)));
    const { actions, state, toastAction } = await loadStore({ planDjQueue });
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    actions.removeAutoRouteOccurrence(state.playback.queue[1].queueId);
    expect(state.autoMode.avoidedIdentities).toEqual([]);
    const avoided = state.playback.queue[1];
    actions.avoidAutoTrackForSession(avoided.queueId);
    // Captured now: the removal above left a toast of its own behind, and that
    // one escalates rather than undoes.
    const undoAvoidance = toastAction.mock.calls.at(-1)![2];
    expect(state.autoMode.avoidedIdentities).toEqual([`music:youtube:${avoided.id}`]);
    expect(state.playback.queue.some((track) => track.queueId === avoided.queueId)).toBe(false);

    actions.playNow({ id: 'pivot', title: 'Pivot', artist: 'Other' });
    await vi.waitFor(() => expect(planDjQueue).toHaveBeenCalledTimes(2));
    expect(planDjQueue.mock.calls[1][0].exclude).toContain(`music:youtube:${avoided.id}`);

    undoAvoidance();
    expect(state.autoMode.avoidedIdentities).toEqual([]);
    actions.exitAutoMode();
    expect(state.autoMode.avoidedIdentities).toEqual([]);
  });

  it('lets a plain removal become an avoidance from its own toast', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 8 }, (_, index) => `route-${index}`)));
    const { actions, state, toastAction } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    const dropped = state.playback.queue[1];
    actions.removeAutoRouteOccurrence(dropped.queueId);
    expect(state.autoMode.avoidedIdentities).toEqual([]);
    expect(toastAction.mock.calls[0][1]).toBe('Avoid during this session');

    toastAction.mock.calls[0][2]();
    expect(state.autoMode.avoidedIdentities).toEqual([`music:youtube:${dropped.id}`]);
  });

  it('keeps every pinned song, in order, when the route is repaired', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 8 }, (_, index) => `route-${index}`)));
    const { actions, state, api } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    await actions.placeAutoTrack({ id: 'mine', title: 'Mine', artist: 'Listener', source: 'preview' });
    const pinned = state.playback.queue.find((entry) => entry.id === 'mine')!;
    await actions.repairAutoRoute();

    const posted = api.repairDjRoute.mock.calls[0][0];
    expect(posted.route.filter((ref: { route_kind: string }) => ref.route_kind === 'user'))
      .toEqual([expect.objectContaining({ queue_id: pinned.queueId })]);
    const kept = state.playback.queue.find((entry) => entry.queueId === pinned.queueId);
    expect(kept?.autoRoute).toMatchObject({ kind: 'user' });
    expect(state.autoMode.repairing).toBe(false);
  });

  it('keeps an explicitly queued song through a repair', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 8 }, (_, index) => `route-${index}`)));
    const { actions, state, api } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(9));

    actions.enqueue({ id: 'asked-for', title: 'Asked for', artist: 'Listener', source: 'preview' });
    await vi.waitFor(() => expect(state.playback.queue.some((entry) => entry.id === 'asked-for')).toBe(true));
    const manual = state.playback.queue.find((entry) => entry.id === 'asked-for')!;
    expect(manual.autoRoute).toMatchObject({ kind: 'user' });

    await actions.repairAutoRoute();

    // A song asked for by name becomes an explicit DJ-route occurrence, so the
    // planner may bridge around it but never replace it.
    const posted = api.repairDjRoute.mock.calls[0][0];
    expect(posted.route.find((ref: { queue_id: string }) => ref.queue_id === manual.queueId).route_kind).toBe('user');
    const survivor = state.playback.queue.find((entry) => entry.queueId === manual.queueId);
    expect(survivor?.autoRoute).toMatchObject({ kind: 'user' });
  });

  it('rebuilds the chain so every repaired entry names the track it mixes out of', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 4 }, (_, index) => `route-${index}`)));
    const { actions, state } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(5));

    await actions.repairAutoRoute();

    const upcoming = state.playback.queue.slice(1);
    let previous = 'yt-current';
    for (const entry of upcoming) {
      expect(state.autoMode.plan[entry.queueId]?.fromKey).toBe(previous);
      previous = entry.youtube_id ?? entry.id;
    }
  });

  it('leaves the route exactly as it was when a repair fails', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 4 }, (_, index) => `route-${index}`)));
    const repairDjRoute = vi.fn().mockRejectedValue(new Error('offline'));
    const { actions, state } = await loadStore({ planDjQueue, repairDjRoute });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(5));
    const before = state.playback.queue.map((entry) => entry.queueId);
    const plan = { ...state.autoMode.plan };

    await actions.repairAutoRoute();

    expect(state.playback.queue.map((entry) => entry.queueId)).toEqual(before);
    expect(state.autoMode.plan).toEqual(plan);
    expect(state.autoMode.activity?.status).toBe('error');
    expect(state.autoMode.repairing).toBe(false);
  });

  it('discards a repair that answers for a route the listener has already changed', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 6 }, (_, index) => `route-${index}`)));
    const gate = deferred<unknown>();
    const repairDjRoute = vi.fn().mockReturnValue(gate.promise);
    const { actions, state } = await loadStore({ planDjQueue, repairDjRoute });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(7));

    const pending = actions.repairAutoRoute();
    const posted = repairDjRoute.mock.calls[0][0];
    actions.removeAutoRouteOccurrence(state.playback.queue[2].queueId);
    const after = state.playback.queue.map((entry) => entry.queueId);

    gate.resolve({
      v: 1,
      items: posted.route.map((ref: { queue_id: string; route_kind: string }) => ({
        id: ref.queue_id, youtube_id: ref.queue_id, title: ref.queue_id, artist: 'Generated',
        source: 'preview', source_pool: 'related',
        recommendation_identity: `music:youtube:${ref.queue_id}`, recommendation_source: 'auto_mode',
        queue_id: ref.queue_id, route_kind: ref.route_kind,
      })),
      dropped: [], degraded: false,
    });
    await pending;

    expect(state.playback.queue.map((entry) => entry.queueId)).toEqual(after);
    expect(state.autoMode.activity?.key).toBe('autoMode.agent.repairSkipped');
  });

  it('refuses a repair that came back missing one of the listener’s songs', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 6 }, (_, index) => `route-${index}`)));
    const { actions, state, api } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(7));
    await actions.placeAutoTrack({ id: 'mine', title: 'Mine', artist: 'Listener', source: 'preview' });
    const before = state.playback.queue.map((entry) => entry.queueId);

    api.repairDjRoute.mockImplementationOnce(async (body: { route: Array<{ queue_id: string; route_kind: string }> }) => ({
      v: 1,
      items: body.route
        .filter((ref) => ref.route_kind !== 'user')
        .map((ref) => ({
          id: ref.queue_id, youtube_id: ref.queue_id, title: ref.queue_id, artist: 'Generated',
          source: 'preview', source_pool: 'related',
          recommendation_identity: `music:youtube:${ref.queue_id}`, recommendation_source: 'auto_mode',
          queue_id: ref.queue_id, route_kind: ref.route_kind,
        })),
      dropped: [], degraded: false,
    }));
    await actions.repairAutoRoute();

    expect(state.playback.queue.map((entry) => entry.queueId)).toEqual(before);
    expect(state.autoMode.activity?.key).toBe('autoMode.agent.repairSkipped');
  });

  it('never asks a repair to touch what is already playing', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 5 }, (_, index) => `route-${index}`)));
    const { actions, state, api } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(6));
    const playing = state.playback.queue[0];

    await actions.repairAutoRoute();

    const posted = api.repairDjRoute.mock.calls[0][0];
    expect(posted.seed.youtube_id ?? posted.seed.track_id).toBe('yt-current');
    expect(posted.route.some((ref: { queue_id: string }) => ref.queue_id === playing.queueId)).toBe(false);
    expect(state.playback.queue[0].queueId).toBe(playing.queueId);
  });

  it('ignores a second press while a repair is in flight', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 5 }, (_, index) => `route-${index}`)));
    const gate = deferred<unknown>();
    const repairDjRoute = vi.fn().mockReturnValue(gate.promise);
    const { actions, state } = await loadStore({ planDjQueue, repairDjRoute });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(6));

    const pending = actions.repairAutoRoute();
    expect(state.autoMode.repairing).toBe(true);
    await actions.repairAutoRoute();
    expect(repairDjRoute).toHaveBeenCalledTimes(1);

    gate.resolve({ v: 1, items: [], dropped: [], degraded: false });
    await pending;
    expect(state.autoMode.repairing).toBe(false);
  });

  it('keeps a new session’s repair busy when an older repair fails', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 5 }, (_, index) => `route-${index}`)));
    const old = deferred<unknown>();
    const next = deferred<unknown>();
    const repairDjRoute = vi.fn().mockReturnValueOnce(old.promise).mockReturnValueOnce(next.promise);
    const { actions, state } = await loadStore({ planDjQueue, repairDjRoute });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(6));

    const obsolete = actions.repairAutoRoute();
    actions.beginAutoSessionChange();
    const current = actions.repairAutoRoute();
    expect(repairDjRoute).toHaveBeenCalledTimes(2);

    old.reject(new Error('obsolete repair'));
    await obsolete;
    expect(state.autoMode.repairing).toBe(true);
    expect(state.autoMode.activity?.key).toBe('autoMode.agent.repairing');
    next.resolve({ v: 1, items: [], dropped: [], degraded: false });
    await current;
    expect(state.autoMode.repairing).toBe(false);
  });

  it('undoes a repair back to the route and plan it replaced', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(Array.from({ length: 5 }, (_, index) => `route-${index}`)));
    const { actions, state, toastAction } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(6));
    const before = state.playback.queue.map((entry) => entry.queueId);
    const plan = { ...state.autoMode.plan };

    await actions.repairAutoRoute();
    toastAction.mock.calls.at(-1)![2]();

    expect(state.playback.queue.map((entry) => entry.queueId)).toEqual(before);
    expect(state.autoMode.plan).toEqual(plan);
  });

  it('has nothing to re-seam when the route is a single song', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['route-0']));
    const { actions, state, api } = await loadStore({ planDjQueue });
    actions.playFrom([{ id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' }], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));

    await actions.repairAutoRoute();
    expect(api.repairDjRoute).not.toHaveBeenCalled();
  });

  it('does not enter Auto Mode for podcasts', async () => {
    const { actions, state } = await loadStore();
    const podcast: Track = { id: 'episode', title: 'Episode', artist: 'Show', media_kind: 'podcast_episode' };
    actions.playFrom([podcast], 0);
    actions.enterAutoMode();
    expect(state.autoMode.active).toBe(false);
  });
});

describe('Radio mode', () => {
  const seed: Track = { id: 'seed1', title: 'Seed Song', artist: 'Artist', youtube_id: 'yt111111111', source: 'preview' as const };

  it('stopping a fixed continuation leaves the current song and requests in place without changing the account default', async () => {
    const { actions, state } = await loadStore({ relatedYouTube: mockRelated('mix01') });
    const requested: Track = { id: 'request', title: 'Request', artist: 'Artist' };
    actions.playFrom([seed], 0);
    actions.enqueue(requested);
    const defaultEnabled = state.playback.autoplayEnabled;
    await actions.startRadio(seed);
    expect(state.playback.continuation).toMatchObject({ kind: 'fixed', seed: { id: seed.id } });
    actions.setContinuation({ kind: 'off' });
    expect(state.playback.continuation).toEqual({ kind: 'off' });
    expect(state.playback.queue.map(row => row.id)).toEqual([seed.id, requested.id]);
    expect(state.playback.autoplayEnabled).toBe(defaultEnabled);
    actions.playFrom([seed], 0);
    expect(state.playback.continuation).toBeNull();
  });

  it('replaces the collection but keeps requests, ends repeat-all and drops a stale answer once stopped', async () => {
    const pending = deferred<Array<{ id: string; title: string; channel: string }>>();
    const relatedYouTube = vi.fn().mockReturnValue(pending.promise);
    const { actions, state, audioService } = await loadStore({ relatedYouTube });
    await actions.setAutoplayEnabled(false);
    const context: Track = { id: 'album-next', title: 'Album track', artist: 'Artist' };
    const manual: Track = { id: 'manual-next', title: 'Request', artist: 'Artist' };
    actions.playFrom([seed, context], 0);
    actions.enqueue(manual);
    actions.cycleRepeat();
    expect(state.playback.repeat).toBe('all');
    audioService.load.mockClear();

    const starting = actions.startRadio(seed);
    expect(state.playback.continuation).toMatchObject({ kind: 'fixed', seed: { id: seed.id } });
    expect(state.playback.repeat).toBe('off');
    expect(state.playback.queue.map(row => row.id)).toEqual([seed.id, manual.id]);
    await vi.waitFor(() => expect(relatedYouTube).toHaveBeenCalled());

    actions.stopRadio();
    pending.resolve([{ id: 'stale-mix', title: 'Stale', channel: 'Radio' }]);
    await starting;

    expect(state.playback.continuation).toEqual({ kind: 'off' });
    expect(state.playback.queue.map(row => row.id)).toEqual([seed.id, manual.id]);
    expect(audioService.load).not.toHaveBeenCalled();
  });

  it('switches Autoplay for this session only, dropping its songs when turned off', async () => {
    const { actions, state, api } = await loadStore({ relatedYouTube: mockRelated('auto01') });
    await actions.setAutoplayEnabled(false);
    api.setAutoplayEnabled.mockClear();
    actions.playFrom([seed], 0);

    actions.setContinuation({ kind: 'follow' });
    expect(state.playback.autoplayEnabled).toBe(false);
    expect(api.setAutoplayEnabled).not.toHaveBeenCalled();
    await vi.waitFor(() => expect(state.playback.queue.map(row => row.id)).toEqual([seed.id, 'auto01']));

    actions.setContinuation({ kind: 'off' });
    expect(state.playback.queue.map(row => row.id)).toEqual([seed.id]);
  });

  function mockRelated(otherId: string) {
    return vi.fn().mockResolvedValue([
      { id: otherId, title: 'Other', channel: 'Chan', duration: 200, thumbnail: 'thumb' },
    ]);
  }

  it('startRadio does not reload audio when the seed is already playing (Bug 2)', async () => {
    const { actions, state, audioService, api } = await loadStore({
      searchYouTube: vi.fn(),
      relatedYouTube: mockRelated('mix01'),
      emitDiscoveryEvent: vi.fn().mockResolvedValue(undefined),
    });

    // Seed is currently playing some way in.
    actions.playFrom([seed], 0);
    audioService.load.mockClear();
    expect(state.playback.isPlaying).toBe(true);

    await actions.startRadio(seed);

    // No audio reload — A keeps playing from currentTime.
    expect(audioService.load).not.toHaveBeenCalled();
    expect(state.playback.continuation?.kind).toBe('fixed');
    expect(state.playback.continuationPlanning).toBe(false);
    expect(state.playback.continuation).toMatchObject({ seed: { id: seed.id } });
    expect(state.playback.queue.map((t) => t.id)).toEqual(['seed1', 'mix01']);
    expect(api.relatedYouTube).toHaveBeenCalledWith('yt111111111', expect.any(AbortSignal), false);
  });

  it('startRadio swaps audio immediately when the seed is not the current track', async () => {
    const t3: Track = { id: 'other', title: 'B', artist: 'X', youtube_id: 'yt222222222', source: 'preview' as const };
    const seed2: Track = { id: 'seed2', title: 'C', artist: 'Y', youtube_id: 'yt333333333', source: 'preview' as const };
    const { actions, state, audioService } = await loadStore({
      searchYouTube: vi.fn(),
      relatedYouTube: mockRelated('mix02'),
      emitDiscoveryEvent: vi.fn().mockResolvedValue(undefined),
    });

    actions.playFrom([t3], 0);
    audioService.load.mockClear();

    await actions.startRadio(seed2);

    expect(audioService.load).toHaveBeenCalledTimes(1);
    expect(audioService.load).toHaveBeenCalledWith('/preview/seed2', UNMEASURED_LEVEL);
    expect(state.playback.continuation?.kind).toBe('fixed');
    expect(state.playback.continuation).toMatchObject({ seed: { id: 'seed2' } });
    expect(state.playback.queue.map((t) => t.id)).toEqual(['seed2', 'mix02']);
  });

  it('refills Radio continuously as its generated runway is consumed', async () => {
    let batch = 0;
    const planMusicQueue = vi.fn(async (body: {
      intent: 'radio';
      profile: 'balanced';
    }) => {
      batch += 1;
      return {
        v: 1,
        plan_id: `radio-${batch}`,
        intent: body.intent,
        profile: body.profile,
        seed_identity: seed.id,
        degraded: false,
        generated_at: batch,
        pool_counts: { local: 0, related: 8, discovery: 0 },
        items: Array.from({ length: 8 }, (_, index) => ({
          id: `batch-${batch}-${index}`,
          youtube_id: `batch-${batch}-${index}`,
          title: `Batch ${batch} Track ${index}`,
          artist: `Artist ${index}`,
          source: 'preview',
          source_pool: 'related',
          recommendation_identity: `music:youtube:batch-${batch}-${index}`,
          recommendation_source: 'radio',
        })),
      };
    });
    const { actions, state } = await loadStore({ planMusicQueue });
    actions.playFrom([seed], 0);
    await actions.startRadio(seed);
    expect(planMusicQueue).toHaveBeenCalledTimes(1);

    actions.jumpTo(6);
    await vi.waitFor(() => expect(planMusicQueue).toHaveBeenCalledTimes(2));

    expect(state.playback.continuation?.kind).toBe('fixed');
    expect(state.playback.queue.filter((entry) => entry.queueSource === 'radio')).toHaveLength(17);
    actions.stopRadio();
  });

  it('exits radio mode, keeps current track, on mix generation failure', async () => {
    const { actions, state } = await loadStore({
      searchYouTube: vi.fn(),
      relatedYouTube: vi.fn().mockRejectedValue(new Error('boom')),
      emitDiscoveryEvent: vi.fn().mockResolvedValue(undefined),
    });

    actions.playFrom([seed], 0);
    await actions.startRadio(seed);

    expect(state.playback.continuation?.kind).not.toBe('fixed');
    expect(state.playback.continuationPlanning).toBe(false);
    // Queue truncated to current track (the seed).
    expect(state.playback.queue.map((t) => t.id)).toEqual(['seed1']);
  });

  it('playNow disables radio when a different track is requested', async () => {
    const t3: Track = { id: 't3', title: 'Three', artist: 'Artist', youtube_id: 'yt333333333' };
    const { actions, state } = await loadStore({ relatedYouTube: mockRelated('mix') });
    await actions.startRadio(seed);
    expect(state.playback.continuation?.kind).toBe('fixed');

    // playNow a different track cancels radio.
    actions.playNow(t3);
    expect(state.playback.continuation?.kind).not.toBe('fixed');
  });

  it('does not attach a stale radio mix after a new context is chosen', async () => {
    const pending = deferred<Array<{ id: string; title: string; channel: string }>>();
    const relatedYouTube = vi.fn().mockReturnValue(pending.promise);
    const { actions, state } = await loadStore({ relatedYouTube });
    await actions.setAutoplayEnabled(false);
    actions.playFrom([seed], 0);

    const starting = actions.startRadio(seed);
    await vi.waitFor(() => expect(relatedYouTube).toHaveBeenCalled());
    actions.playFrom(
      [
        { id: 'fresh', title: 'Fresh', artist: 'B' },
        { id: 'fresh-next', title: 'Fresh next', artist: 'B' },
      ],
      0,
    );
    pending.resolve([{ id: 'stale-mix', title: 'Stale', channel: 'Radio' }]);
    await starting;

    expect(state.playback.continuation?.kind).not.toBe('fixed');
    expect(state.playback.queue.map((track) => track.id)).toEqual(['fresh', 'fresh-next']);
  });

  it('next/jumpTo keep radio active (navigating within the radio queue)', async () => {
    const { actions, state } = await loadStore({ relatedYouTube: mockRelated('mix') });
    await actions.startRadio(seed);
    expect(state.playback.continuation?.kind).toBe('fixed');
    actions.jumpTo(1);
    expect(state.playback.continuation?.kind).toBe('fixed');
    actions.next();
    expect(state.playback.continuation?.kind).toBe('fixed');
  });

  it('stopRadio drops the rest of the mix but keeps the current track', async () => {
    const { actions, state } = await loadStore({ relatedYouTube: mockRelated('mixA') });
    await actions.startRadio(seed);
    expect(state.playback.continuation?.kind).toBe('fixed');
    actions.stopRadio();
    expect(state.playback.continuation?.kind).not.toBe('fixed');
    expect(state.playback.continuationPlanning).toBe(false);
    expect(state.playback.queue.map((t) => t.id)).toEqual(['seed1']);
  });
});

describe('Solid store playback identity', () => {
  /** The Deezer row, the preview it resolves to, and the file it downloads as —
   * three ids for one song, which is exactly what used to break the highlight. */
  const row = {
    id: 'deezer:track:12345',
    type: 'track' as const,
    source: 'deezer',
    title: 'Song A',
    artist: 'Artist A',
    external_ids: { deezer_id: '12345' },
  };
  const preview: Track = { id: 'vid123', title: 'Song A', artist: 'Artist A', source: 'preview' };
  const downloaded: Track = { id: 'sha256', title: 'Song A', artist: 'Artist A', youtube_id: 'vid123' };

  it('marks the search row that started playback, with no id in common', async () => {
    const { actions, isPlayingItem } = await loadStore();
    expect(isPlayingItem(row)).toBe(false);
    actions.playTrack({ ...preview, originKeys: ['cat:deezer:track:12345', 'deezer:12345'] });
    expect(isPlayingItem(row)).toBe(true);
  });

  it('adopts the library twin identity the moment a download lands mid-song', async () => {
    const owned: Track = { ...downloaded, isrc: 'USRC12345678' };
    const getLibrary = vi
      .fn()
      .mockResolvedValueOnce({ tracks: [], playlists: {}, settings: {}, podcast_subscriptions: [] })
      .mockResolvedValue({ tracks: [owned], playlists: {}, settings: {}, podcast_subscriptions: [] });
    const { actions, playingKeys, isPlayingItem } = await loadStore({ getLibrary });

    actions.playTrack(preview);
    await actions.syncLibrary();
    // Streaming, nothing owned: the song answers to its video id and no more.
    expect(playingKeys().has('lib:sha256')).toBe(false);
    expect(playingKeys().has('isrc:USRC12345678')).toBe(false);

    // The download completes. `downloader_update` already calls syncLibrary();
    // the new library invalidates the index, which invalidates the key set —
    // playback is not touched and no extra request is made.
    await actions.syncLibrary();
    expect(playingKeys().has('lib:sha256')).toBe(true);
    // The twin's other identities come along, so a catalog row that only knows
    // the recording code now matches too.
    const byIsrc = { ...row, id: 'mb:abc', source: 'musicbrainz', external_ids: { isrc: 'us-rc1-23-45678' } };
    expect(isPlayingItem(byIsrc)).toBe(true);
  });

  it('recognises the downloaded copy as owned once the resolution is linked', async () => {
    const { actions, ownedTrackForItem } = await loadStore({
      getLibrary: vi
        .fn()
        .mockResolvedValue({ tracks: [downloaded], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    });
    await actions.syncLibrary();
    // The row shares no id with the file it produced…
    expect(ownedTrackForItem(row)).toBeNull();
    // …until the catalog→video resolution is recorded.
    actions.linkCatalogItem(row.id, 'vid123');
    expect(ownedTrackForItem(row)?.id).toBe('sha256');
  });

  it('recognises the downloaded copy through the entry the row was saved as, with no link', async () => {
    // A reload keeps no catalog→video link. The entry saved from the row
    // learned the file's `lib:` key when the download landed, and that is
    // what carries the row to its file — on an album page as much as here.
    const { actions, ownedTrackForItem } = await loadStore({
      getLibrary: vi
        .fn()
        .mockResolvedValue({ tracks: [downloaded], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getSaved: vi.fn().mockResolvedValue([
        { keys: ['cat:deezer:track:12345', 'deezer:12345', 'lib:sha256'], title: 'Song A', artist: 'Artist A' },
      ]),
    });
    await actions.syncLibrary();
    expect(ownedTrackForItem(row)?.id).toBe('sha256');
    expect(ownedTrackForItem({ ...row, id: 'deezer:track:999', external_ids: { deezer_id: '999' } })).toBeNull();
  });

  it('stops marking rows when playback stops', async () => {
    const { actions, isPlayingResult } = await loadStore();
    actions.playTrack(preview);
    expect(isPlayingResult({ id: 'vid123', title: 'Song A' })).toBe(true);
    expect(isPlayingResult({ id: 'othervid', title: 'Song A' })).toBe(false);
  });
});

describe('Solid store favourites', () => {
  const preview = {
    id: 'dQw4w9WgXcQ',
    title: 'Weightless',
    artist: 'Marconi Union',
    duration: 490,
    source: 'preview' as const,
  };

  it('saves a song that is not downloaded, and lists it as playable', async () => {
    const { actions, state, favouriteTracks, api } = await loadStore({
      toggleFavourite: vi.fn().mockResolvedValue({ is_favourite: true }),
    });

    actions.toggleFavouriteTrack(preview);

    expect(state.saved[0].keys).toEqual(['yt:dQw4w9WgXcQ']);
    expect(api.toggleFavourite).toHaveBeenCalledWith(
      expect.objectContaining({ keys: ['yt:dQw4w9WgXcQ'], title: 'Weightless' }),
    );
    expect(favouriteTracks().map((t) => t.id)).toEqual(['dQw4w9WgXcQ']);
  });

  it('lights the heart for the same song under any of its ids', async () => {
    const { actions, isFavouriteTrack, isFavouriteResult } = await loadStore({
      toggleFavourite: vi.fn().mockResolvedValue({ is_favourite: true }),
    });

    actions.toggleFavouriteTrack(preview);

    // Saved as a preview; recognised as the downloaded file, which shares only
    // the video id, and as the search result it came from.
    expect(
      isFavouriteTrack({ id: 'hash9f2a', title: 'Weightless', artist: 'Marconi Union', youtube_id: 'dQw4w9WgXcQ' }),
    ).toBe(true);
    expect(isFavouriteResult({ id: 'dQw4w9WgXcQ', title: 'Weightless' })).toBe(true);
    expect(isFavouriteTrack({ id: 'other', title: 'Something else', artist: 'X' })).toBe(false);
  });

  it('turns a saved preview into the owned track once the library has it', async () => {
    const owned = {
      id: 'hash9f2a',
      title: 'Weightless',
      artist: 'Marconi Union',
      duration: 490,
      youtube_id: 'dQw4w9WgXcQ',
    };
    const { actions, favouriteTracks } = await loadStore({
      toggleFavourite: vi.fn().mockResolvedValue({ is_favourite: true }),
      getLibrary: vi
        .fn()
        .mockResolvedValueOnce({ tracks: [], playlists: {}, settings: {}, podcast_subscriptions: [] })
        .mockResolvedValueOnce({ tracks: [owned], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      // The engine stores the entry exactly as it was saved — it never learns
      // the library id, because it does not need to.
      getSaved: vi
        .fn()
        .mockResolvedValueOnce([])
        .mockResolvedValue([
          { keys: ['yt:dQw4w9WgXcQ'], title: 'Weightless', artist: 'Marconi Union', duration: 490, favourite: true },
        ]),
    });

    await actions.syncLibrary();
    actions.toggleFavouriteTrack(preview);
    expect(favouriteTracks()[0].source).toBe('preview');

    // The download lands; nothing about the favourite is rewritten.
    await actions.syncLibrary();
    expect(favouriteTracks()[0].id).toBe('hash9f2a');
    expect(favouriteTracks()[0].source).toBeUndefined();
  });

  it('saves a whole album in one act, in its order, without flipping a song already saved', async () => {
    const setSavedEntries = vi.fn().mockResolvedValue(undefined);
    const { actions, state } = await loadStore({
      setSavedEntries,
      toggleSaved: vi.fn().mockResolvedValue({ is_saved: true }),
    });
    actions.toggleSaved({ keys: ['deezer:2'], title: 'Song 2', artist: 'A' });
    const album = [1, 2, 3].map((n) => ({ keys: [`deezer:${n}`], title: `Song ${n}`, artist: 'A' }));

    expect(await actions.setSongsSaved(album, true)).toBe(true);

    expect(state.saved.map((entry) => entry.keys[0])).toEqual(['deezer:1', 'deezer:3', 'deezer:2']);
    expect(setSavedEntries).toHaveBeenCalledWith(album, true);
  });

  it('takes an album out but keeps its hearts and files, and restores it all if the engine refuses', async () => {
    let refuse!: (error: Error) => void;
    const setSavedEntries = vi.fn(() => new Promise<void>((_resolve, reject) => { refuse = reject; }));
    const { actions, state, toastError } = await loadStore({
      setSavedEntries,
      getSaved: vi.fn().mockResolvedValue([
        { keys: ['deezer:1'], title: 'Streamed', artist: 'A' },
        { keys: ['deezer:2'], title: 'Marked', artist: 'A', favourite: true },
        { keys: ['deezer:3', 'lib:file3'], title: 'Downloaded', artist: 'A' },
      ]),
    });
    await actions.syncLibrary();
    const album = [1, 2, 3].map((n) => ({ keys: [`deezer:${n}`] }));

    const done = actions.setSongsSaved(album, false);
    expect(state.saved.map((entry) => entry.keys[0])).toEqual(['deezer:2', 'deezer:3']);
    refuse(new Error('offline'));

    expect(await done).toBe(false);
    expect(state.saved.map((entry) => entry.keys[0])).toEqual(['deezer:1', 'deezer:2', 'deezer:3']);
    expect(toastError).toHaveBeenCalled();
  });

  it('unmarks by identity, not by the id the surface happens to hold', async () => {
    const { actions, state, isFavouriteTrack, isSavedTrack } = await loadStore({
      toggleFavourite: vi.fn().mockResolvedValue({ is_favourite: true }),
    });

    actions.toggleFavouriteTrack(preview);
    // Unmarked from the library row, which shares only the video id.
    actions.toggleFavouriteTrack({
      id: 'hash9f2a',
      title: 'Weightless',
      artist: 'Marconi Union',
      youtube_id: 'dQw4w9WgXcQ',
    });

    expect(isFavouriteTrack(preview)).toBe(false);
    // Taking the mark off is not taking the song away: it is still yours.
    expect(state.saved).toHaveLength(1);
    expect(isSavedTrack(preview)).toBe(true);
  });

  it('saves without marking, and marks what it saved', async () => {
    const { actions, state, isSavedTrack, isFavouriteTrack, api } = await loadStore();

    actions.toggleSavedTrack(preview);
    expect(api.toggleSaved).toHaveBeenCalledWith(
      expect.objectContaining({ keys: ['yt:dQw4w9WgXcQ'], title: 'Weightless' }),
    );
    expect(isSavedTrack(preview)).toBe(true);
    expect(isFavouriteTrack(preview)).toBe(false);

    actions.toggleFavouriteTrack(preview);
    expect(isFavouriteTrack(preview)).toBe(true);
    // One song, one entry — marking did not save a second copy of it.
    expect(state.saved).toHaveLength(1);
  });

  it('unsaving takes the mark with it — there is nothing left to mark', async () => {
    const { actions, state, isSavedTrack, isFavouriteTrack } = await loadStore();

    actions.toggleFavouriteTrack(preview);
    expect(isFavouriteTrack(preview)).toBe(true);

    actions.toggleSavedTrack(preview);
    expect(state.saved).toEqual([]);
    expect(isSavedTrack(preview)).toBe(false);
    expect(isFavouriteTrack(preview)).toBe(false);
  });

  it('counts a downloaded song as in the library without an entry of its own', async () => {
    const owned = { id: 'hash9f2a', title: 'Weightless', artist: 'Marconi Union', youtube_id: 'dQw4w9WgXcQ' };
    const { actions, isSavedTrack, isFavouriteTrack } = await loadStore({
      getLibrary: vi
        .fn()
        .mockResolvedValue({ tracks: [owned], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    });

    await actions.syncLibrary();

    // Having the file *is* having the song, so the heart is offered over it —
    // and the search result it came from answers the same way.
    expect(isSavedTrack(owned)).toBe(true);
    expect(isSavedTrack(preview)).toBe(true);
    expect(isFavouriteTrack(owned)).toBe(false);
  });

  it('shows songs held without a file in the library, and drops them once downloaded', async () => {
    const owned = { id: 'hash9f2a', title: 'Weightless', artist: 'Marconi Union', youtube_id: 'dQw4w9WgXcQ' };
    const other = { id: 't1', title: 'One', artist: 'Artist' };
    const { actions, musicLibrary } = await loadStore({
      getLibrary: vi
        .fn()
        .mockResolvedValueOnce({ tracks: [other], playlists: {}, settings: {}, podcast_subscriptions: [] })
        .mockResolvedValue({ tracks: [other, owned], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getSaved: vi
        .fn()
        .mockResolvedValue([{ keys: ['yt:dQw4w9WgXcQ'], title: 'Weightless', artist: 'Marconi Union' }]),
    });

    await actions.syncLibrary();
    // Browsable exactly like a file, which is the point of saving it. Undated
    // on both sides here, so the list keeps the order it was built in: files
    // newest-first, then the songs that only stream.
    expect(musicLibrary().map((t) => t.id)).toEqual(['t1', 'dQw4w9WgXcQ']);

    // The download lands: the same song, now as its file — listed once, not
    // twice.
    await actions.syncLibrary();
    expect(musicLibrary().map((t) => t.id)).toEqual(['hash9f2a', 't1']);
  });

  it('orders "recent" by the day each song joined, file or stream', async () => {
    // The bug this pins: with no dates, the library could only be ordered by
    // which list a song was in, so every file outranked every save. The station
    // this was found on had its newest download on 5 August and 137 songs saved
    // after it, and the songs tab opened on that download for twelve days.
    const older = { id: 'old-file', title: 'Downloaded in July', artist: 'A', added_at: '2026-07-02T10:00:00' };
    const newer = { id: 'new-file', title: 'Downloaded in August', artist: 'B', added_at: '2026-08-05T00:52:05' };
    const { actions, musicLibrary } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({
        // The engine appends, so the newest file is last.
        tracks: [older, newer],
        playlists: {},
        settings: {},
        podcast_subscriptions: [],
      }),
      getSaved: vi.fn().mockResolvedValue([
        { keys: ['yt:aaaaaaaaaaa'], title: 'Saved today', artist: 'C', added_at: '2026-08-17T10:06:52' },
        { keys: ['yt:bbbbbbbbbbb'], title: 'Saved in June', artist: 'D', added_at: '2026-06-01T09:00:00' },
      ]),
    });

    await actions.syncLibrary();

    const { sortTracks } = await import('../lib/libraryView');
    const shown = sortTracks(musicLibrary(), 'recent', new Set()).map((t) => t.id);

    // A song saved today opens the library; a song saved in June sits below a
    // file downloaded in July. Neither could happen before.
    expect(shown).toEqual(['aaaaaaaaaaa', 'new-file', 'old-file', 'bbbbbbbbbbb']);
  });

  it('reverts the optimistic save when the engine rejects it', async () => {
    const { actions, state } = await loadStore({
      toggleFavourite: vi.fn().mockRejectedValue(new Error('offline')),
    });

    actions.toggleFavouriteTrack(preview);
    expect(state.saved).toHaveLength(1);

    await flush();
    expect(state.saved).toEqual([]);
  });

  it('keeps a favourite when its file is deleted — that frees disk, it does not unsave', async () => {
    const owned = { id: 't1', title: 'One', artist: 'Artist', duration: 180, youtube_id: 'dQw4w9WgXcQ' };
    const { actions, state, favouriteTracks } = await loadStore({
      toggleFavourite: vi.fn().mockResolvedValue({ is_favourite: true }),
      getLibrary: vi
        .fn()
        .mockResolvedValueOnce({ tracks: [owned], playlists: {}, settings: {}, podcast_subscriptions: [] })
        .mockResolvedValue({ tracks: [], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getSaved: vi
        .fn()
        .mockResolvedValueOnce([])
        .mockResolvedValue(state_favourite_after_delete()),
    });

    await actions.syncLibrary();
    actions.toggleFavouriteTrack(owned);
    expect(favouriteTracks()[0].id).toBe('t1');

    await actions.deleteTrack('t1');

    expect(state.library).toEqual([]);
    // Still saved, now as a stream rather than a file.
    expect(state.saved).toHaveLength(1);
    expect(favouriteTracks()[0].source).toBe('preview');
    expect(favouriteTracks()[0].id).toBe('dQw4w9WgXcQ');
  });
});

describe('library dates', () => {
  // A song's library date is decided by the engine (`shared/library_dates.py`)
  // and never moves. The player's part is to hand the engine what it needs to
  // decide — the identity of the song a download is for — and not to show a
  // date of its own making in the meantime.

  it('downloads a saved song as that song, carrying every key the entry has', async () => {
    const { actions, api } = await loadStore();
    const entry = { keys: ['deezer:42', 'yt:dQw4w9WgXcQ'], title: 'Weightless', artist: 'Marconi Union' };

    await actions.downloadSaved(entry);

    const [item] = (api.enqueueDownload as ReturnType<typeof vi.fn>).mock.calls[0][0];
    expect(item.video_id).toBe('dQw4w9WgXcQ');
    expect(item.identity_keys).toEqual(expect.arrayContaining(['deezer:42', 'yt:dQw4w9WgXcQ']));
  });

  it('keeps a saved catalog row\'s identity even when the player had to find its video', async () => {
    const { actions, api } = await loadStore({
      resolveCatalogItem: vi.fn().mockResolvedValue({ video_id: 'abcdefghijk' }),
    });

    await actions.downloadSaved({ keys: ['cat:deezer:track:42', 'deezer:42'], title: 'Weightless', artist: 'Marconi Union' });

    const [item] = (api.enqueueDownload as ReturnType<typeof vi.fn>).mock.calls[0][0];
    expect(item.identity_keys).toEqual(
      expect.arrayContaining(['yt:abcdefghijk', 'cat:deezer:track:42', 'deezer:42']),
    );
  });

  it('dates a song saved just now as now, so it opens the library before the engine answers', async () => {
    const older = { id: 'old-file', title: 'Old', artist: 'A', added_at: '2026-01-01T00:00:00' };
    const { actions, state, musicLibrary } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [older], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    });
    await actions.syncLibrary();

    actions.toggleSavedTrack({ id: 'dQw4w9WgXcQ', title: 'Weightless', artist: 'Marconi Union', source: 'preview' });

    expect(state.saved[0].added_at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?$/);
    expect(musicLibrary().map((t) => t.id)).toEqual(['dQw4w9WgXcQ', 'old-file']);
  });

  it('dates the entry a heart creates for a downloaded song from the file, not from the heart', async () => {
    const owned = { id: 'hash9f2a', title: 'Weightless', artist: 'Marconi Union', youtube_id: 'dQw4w9WgXcQ', added_at: '2026-01-01T00:00:00' };
    const { actions, state } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [owned], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    });
    await actions.syncLibrary();

    actions.toggleFavouriteTrack(owned);

    expect(state.saved[0].added_at).toBe('2026-01-01T00:00:00');
  });
});

/** What the engine returns after the track behind a favourite is deleted: the
 * entry is untouched, it simply no longer resolves to anything local. */
function state_favourite_after_delete() {
  return [
    {
      keys: ['lib:t1', 'yt:dQw4w9WgXcQ'],
      title: 'One',
      artist: 'Artist',
      duration: 180,
      favourite: true,
    },
  ];
}

describe('Solid store playlists', () => {
  const preview = {
    id: 'dQw4w9WgXcQ',
    title: 'Weightless',
    artist: 'Marconi Union',
    duration: 490,
    source: 'preview' as const,
  };

  /** A fake engine that actually remembers what was created/added, mirroring
   * the real `_playlist_mutation_response` shape (the full map, every call). */
  function playlistApi() {
    const playlists: Record<string, string[]> = {};
    return {
      playlists,
      createPlaylist: vi.fn(async (name: string) => {
        playlists[name] = [];
        return { playlists: { ...playlists }, settings: {} };
      }),
      addTrackToPlaylist: vi.fn(async (name: string, trackId: string) => {
        playlists[name] = [...(playlists[name] ?? []), trackId];
        return { playlists: { ...playlists }, settings: {} };
      }),
    };
  }

  it('saves a track that is only a preview when it becomes a playlist member, so the playlist can render it', async () => {
    const { createPlaylist, addTrackToPlaylist } = playlistApi();
    const { actions, state, musicLibrary, api } = await loadStore({ createPlaylist, addTrackToPlaylist });

    await actions.createPlaylist('Arma Reforger');
    await actions.addToPlaylist('Arma Reforger', preview);

    // The backend association exists...
    expect(state.playlists['Arma Reforger']).toEqual([preview.id]);
    // ...and, unlike before, so does something that can resolve it: the track
    // was captured into the saved collection, exactly as favouriting would.
    expect(api.toggleSaved).toHaveBeenCalledWith(
      expect.objectContaining({ keys: ['yt:dQw4w9WgXcQ'], title: 'Weightless' }),
    );
    expect(musicLibrary().map((t) => t.id)).toContain(preview.id);
  });

  it('does not re-save a track that is already owned when adding it to a playlist', async () => {
    const owned = { id: 'hash9f2a', title: 'Weightless', artist: 'Marconi Union', youtube_id: 'dQw4w9WgXcQ' };
    const { createPlaylist, addTrackToPlaylist } = playlistApi();
    const { actions, api } = await loadStore({
      createPlaylist,
      addTrackToPlaylist,
      getLibrary: vi.fn().mockResolvedValue({ tracks: [owned], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    });

    await actions.syncLibrary();
    await actions.createPlaylist('Favs');
    await actions.addToPlaylist('Favs', owned);

    expect(api.toggleSaved).not.toHaveBeenCalled();
  });
});

describe('the end of a track', () => {
  /** A store with the media listeners bound, one track playing, and the deck
   * reporting whatever the test needs it to. */
  async function playing(queue = [t1, t2]) {
    const store = await loadStore();
    store.initStore();
    store.actions.playFrom(queue, 0);
    return { ...store, deck: store.deck as unknown as { duration: number; currentTime: number } };
  }

  it('cues the next track even in shuffle', async () => {
    // The old guard here read an arrangement the player stopped using: shuffle
    // is written into the queue order itself, so `next` is knowable. Refusing to
    // cue it sent every track change back to the network — and a locked iPhone
    // freezes the page the moment nothing is sounding, so that request never
    // returns.
    const { actions, state, audioService, deck, fireDeckEvent } = await playing();
    actions.toggleShuffle();
    expect(state.playback.shuffle).toBe(true);
    audioService.stage.mockClear();
    audioService.clearStaged.mockClear();

    actions.playFrom([t1, t2], 0);
    (deck as unknown as { currentTime: number }).currentTime = 130;
    fireDeckEvent('timeupdate');
    await flush();

    expect(audioService.clearStaged).not.toHaveBeenCalled();
    expect(audioService.stage).toHaveBeenCalledWith(
      `/stream/${state.playback.queue[1].id}`,
      expect.any(Number),
    );
  });

  it('cues the first entry when repeat-all is about to wrap', async () => {
    const { actions, state, audioService, deck, fireDeckEvent } = await playing([t1, t2]);
    actions.cycleRepeat();
    while (state.playback.repeat !== 'all') actions.cycleRepeat();
    actions.next();
    expect(state.playback.index).toBe(1);
    audioService.stage.mockClear();

    deck.currentTime = 130;
    fireDeckEvent('timeupdate');
    await flush();

    // Whatever is cued has to be what `next` will actually play at the wrap.
    expect(audioService.stage).toHaveBeenCalledWith('/stream/t1', expect.any(Number));
  });

  it('tells the OS the programme is playing as soon as the new output really starts', async () => {
    // CarPlay showed each new track sitting paused while it was audibly
    // playing, and stayed wrong until the phone was unlocked. `playbackState`
    // was published only from the decks' `play` event, which is filtered to
    // whichever deck owns playback — and a DJ blend starts the incoming deck
    // before handing it ownership, so that event was discarded.
    const controls = stubMediaSession();
    const { actions, deck, initStore, fireDeckEvent } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    expect(controls.mediaSession.playbackState).toBe('playing');

    actions.pausePlayback();
    (deck as unknown as { paused: boolean }).paused = true;
    fireDeckEvent('pause');
    expect(controls.mediaSession.playbackState).toBe('paused');

    // Metadata alone must not fabricate playback. The programme event covers
    // both a normal start and an incoming DJ deck becoming audible, without
    // depending on whichever source deck happens to be considered active.
    actions.next();
    expect(controls.mediaSession.playbackState).toBe('paused');
    (deck as unknown as { paused: boolean }).paused = false;
    fireDeckEvent('playing');
    expect(controls.mediaSession.playbackState).toBe('playing');
  });

  it('answers the OS play button with play, never a toggle', async () => {
    // After a spell frozen in a pocket the store's `isPlaying` is whatever it
    // was when the page stopped running. A lock screen or a steering wheel says
    // which action it wants; answering `play` with a toggle pauses the music the
    // listener just asked to hear.
    const controls = stubMediaSession();
    const { actions, state, audioService } = await playing();
    audioService.resume.mockClear();
    actions.pausePlayback();
    expect(state.playback.isPlaying).toBe(false);
    // Stale, the way a frozen page leaves it.
    state.playback.isPlaying = true;

    controls.press('play');
    expect(audioService.resume).toHaveBeenCalledWith('media_session');
    expect(audioService.pause).not.toHaveBeenCalledTimes(2);
  });

  it('reconciles settled sources while hidden without issuing a transport command', async () => {
    const controls = stubMediaSession();
    const { audioService, deck, fireDeckEvent } = await playing();
    Object.defineProperty(document, 'visibilityState', { configurable: true, value: 'hidden' });
    try {
      audioService.resume.mockClear();
      audioService.pause.mockClear();
      controls.mediaSession.playbackState = 'paused';
      fireDeckEvent('sourcesettled');
      expect(controls.mediaSession.playbackState).toBe('playing');
      (deck as unknown as { paused: boolean }).paused = true;
      fireDeckEvent('sourcesettled');
      expect(controls.mediaSession.playbackState).toBe('paused');
      expect(audioService.resume).not.toHaveBeenCalled();
      expect(audioService.pause).not.toHaveBeenCalled();
    } finally {
      Object.defineProperty(document, 'visibilityState', { configurable: true, value: 'visible' });
    }
  });

  it('marks car controls as whole-program transport and republishes after an orphaned deck', async () => {
    const controls = stubMediaSession();
    const { actions, api, audioService, fireDeckEvent, fireProgramTransport, initStore } = await loadStore();
    initStore();
    actions.playFrom([t1, t2], 0);
    fireDeckEvent('playing');
    audioService.pause.mockClear();
    api.sendPlayTiming.mockClear();

    controls.press('pause');
    expect(audioService.pause).toHaveBeenCalledWith('media_session');

    fireProgramTransport({
      kind: 'inactive_deck_play',
      origin: 'media_session',
      mixPhase: 'idle',
      activeIndex: 1,
      deck0Playing: false,
      deck1Playing: true,
    });

    expect(api.sendPlayTiming).toHaveBeenCalledWith(expect.objectContaining({
      phase: 'ui_inactive_deck_play',
      transport_action: 'inactive_deck_play',
      transport_origin: 'media_session',
      mix_phase: 'idle',
      segments: expect.objectContaining({
        active_deck: 1,
        deck_0_playing: false,
        deck_1_playing: true,
      }),
    }));
    expect((controls.mediaSession.metadata as unknown as { title: string }).title).toBe('One');
    expect(controls.mediaSession.playbackState).toBe('playing');
  });

  it('recovers a stream that was cut instead of skipping the rest of the song', async () => {
    const { state, deck, fireDeckEvent, audioService } = await playing();

    // The proxied stream ended at 1:12 of a 3:00 track: that is a cut
    // connection, not a song that finished.
    deck.currentTime = 72;
    fireDeckEvent('ended');

    expect(audioService.recover).toHaveBeenCalledWith('/stream/t1', 72, UNMEASURED_LEVEL);
    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(state.playback.phase).toBe('recovering');
  });

  it('leaves the transport reading complete, never frozen half way', async () => {
    const { state, deck, fireDeckEvent } = await playing([t1]);

    // The page was frozen with the screen off, so the store's own clock stopped
    // at 1:30 while the music played on to the end.
    state.playback.currentTime = 90;
    deck.currentTime = 180;
    fireDeckEvent('ended');

    expect(state.playback.currentTime).toBe(180);
  });

  it('runs out of music as starved, not paused, so something can resume it', async () => {
    const { state, deck, fireDeckEvent } = await playing([t1]);

    deck.currentTime = 180;
    fireDeckEvent('ended');
    await Promise.resolve();

    // `paused` is a decision the listener made and nothing looks at it again.
    // This is a promise still owed to them.
    expect(state.playback.phase).toBe('starved');
    expect(state.playback.isPlaying).toBe(false);
  });

  it('advances immediately when the queue still has a successor', async () => {
    const { state, deck, fireDeckEvent } = await playing();

    deck.currentTime = 180;
    fireDeckEvent('ended');

    expect(state.playback.currentTrack?.id).toBe('t2');
    expect(state.playback.index).toBe(1);
  });
});

describe('library refresh coalescing', () => {
  // Downloads finish one per track, and each completion used to refetch the
  // whole library — replacing `state.library` and rebuilding every derived
  // list — on the device that is also decoding audio.

  it('collapses a burst of background requests into one refresh', async () => {
    vi.useFakeTimers();
    try {
      const { actions, api } = await loadStore();
      await actions.syncLibrary();
      const before = api.getLibrary.mock.calls.length;

      for (let i = 0; i < 12; i += 1) actions.syncLibrarySoon();
      await vi.advanceTimersByTimeAsync(2000);

      expect(api.getLibrary.mock.calls.length).toBe(before + 1);
    } finally {
      vi.useRealTimers();
    }
  });

  it('still refreshes directly when the user asked for it', async () => {
    const { actions, api } = await loadStore();
    const before = api.getLibrary.mock.calls.length;

    await actions.syncLibrary();

    expect(api.getLibrary.mock.calls.length).toBe(before + 1);
  });
});

describe('library folder scan', () => {
  it('polls until completion and then reloads the canonical library', async () => {
    vi.useFakeTimers();
    try {
      const running = {
        scan_id: 'scan', state: 'scanning', discovered: 2, processed: 1,
        added: 0, updated: 0, unchanged: 0, failed: 0,
        started_at: null, finished_at: null, error: null,
      };
      const completed = { ...running, state: 'completed', processed: 2, added: 1, unchanged: 1 };
      const { actions, api } = await loadStore({
        startLibraryScan: vi.fn().mockResolvedValue(running),
        getLibraryScan: vi.fn().mockResolvedValue(completed),
      });

      const pending = actions.rescanLibrary();
      await vi.advanceTimersByTimeAsync(750);
      await expect(pending).resolves.toEqual(completed);

      expect(api.getLibraryScan).toHaveBeenCalledOnce();
      expect(api.getLibrary).toHaveBeenCalledOnce();
    } finally {
      vi.useRealTimers();
    }
  });

  it('surfaces a failed scan without pretending a reload succeeded', async () => {
    const failed = {
      scan_id: 'scan', state: 'failed', discovered: 1, processed: 1,
      added: 0, updated: 0, unchanged: 0, failed: 1,
      started_at: null, finished_at: null, error: 'Scan failed',
    };
    const { actions, api } = await loadStore({ startLibraryScan: vi.fn().mockResolvedValue(failed) });

    await expect(actions.rescanLibrary()).rejects.toThrow('Scan failed');
    expect(api.getLibrary).not.toHaveBeenCalled();
  });
});

describe('download queue writes', () => {
  it('keeps an acknowledged item when an older empty queue read arrives late', async () => {
    const empty = Promise.withResolvers<{ queue: unknown[] }>();
    const { actions, downloadForKeys } = await loadStore({
      getDownloadQueue: vi.fn().mockReturnValueOnce(empty.promise).mockResolvedValue({
        queue: [{ id: 'song', status: 'pending', video_id: 'vid' }],
        is_processing: true,
      }),
    });
    const earlier = actions.loadDownloads();
    await actions.loadDownloads();
    empty.resolve({ queue: [] });
    await earlier;
    expect(downloadForKeys(['yt:vid'])?.status).toBe('pending');
  });

  it('keeps a finished song downloading until the library lists its file', async () => {
    vi.useFakeTimers();
    try {
      const { actions, state, applyDownloadEvent, downloadForKeys, ownedTrackForKeys, api } = await loadStore({
        getDownloadQueue: vi.fn().mockResolvedValue({
          queue: [{ id: 'job', status: 'downloading', video_id: 'vid', progress_percent: 80 }],
          is_processing: true,
        }),
      });
      await actions.syncLibrary();
      await actions.loadDownloads();
      expect(downloadForKeys(['yt:vid'])?.progress_percent).toBe(80);

      api.getLibrary.mockResolvedValue({
        tracks: [{ id: 'sha', title: 'Song', artist: 'Artist', youtube_id: 'vid' }],
        playlists: {}, settings: {}, podcast_subscriptions: [],
      });
      applyDownloadEvent({ id: 'job', status: 'completed', track: { id: 'sha', title: 'Song', artist: 'Artist' } } as never);

      // The engine has the file; this tab has not listed it yet. Neither the
      // queue nor the library holds the song, and it must not offer ⬇ again.
      expect(state.downloads.queue).toEqual([]);
      expect(ownedTrackForKeys(['yt:vid'])).toBeNull();
      expect(downloadForKeys(['yt:vid'])?.status).toBe('completed');

      api.getLibrary.mockRejectedValueOnce(new Error('offline'));
      await vi.advanceTimersByTimeAsync(2000);

      expect(downloadForKeys(['yt:vid'])?.status).toBe('completed');
      await actions.syncLibrary();
      expect(ownedTrackForKeys(['yt:vid'])?.id).toBe('sha');
      expect(downloadForKeys(['yt:vid'])).toBeNull();
      expect(state.downloads.landing).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('uses the keys from a completion that beat the first queue snapshot', async () => {
    const { applyDownloadEvent, downloadForKeys, downloadForEpisode } = await loadStore();
    const song = 'cat:deezer:track:42';
    const episode = 'https://example.test/episode.mp3';
    applyDownloadEvent({ id: 'song', status: 'completed', identity_keys: [song] });
    applyDownloadEvent({ id: 'episode', status: 'completed', song_str: episode });
    expect(downloadForKeys([song])?.status).toBe('completed');
    expect(downloadForEpisode(episode)?.status).toBe('completed');
  });

  it('keeps a row the socket updated while a queue snapshot was in flight', async () => {
    let respond: (value: unknown) => void = () => {};
    const { actions, state, applyDownloadEvent, api } = await loadStore({
      getDownloadQueue: vi.fn().mockResolvedValue({ queue: [], is_processing: false }),
    });
    api.getDownloadQueue.mockReturnValueOnce(new Promise((resolve) => { respond = resolve; }));

    // The reload an enqueue starts; the engine answers it before the job fails.
    const reload = actions.loadDownloads();
    applyDownloadEvent({ id: 'episode', status: 'failed', error: 'HTTP 503' });
    applyDownloadEvent({ id: 'song', status: 'completed', track: { title: 'Song', artist: 'Artist' } } as never);
    applyDownloadEvent({ id: 'late', status: 'pending' });
    respond({ queue: [
      { id: 'episode', status: 'pending' },
      { id: 'song', status: 'downloading', progress_percent: 90 },
      { id: 'other', status: 'downloading', progress_percent: 10 },
    ], is_processing: true });
    await reload;

    expect(state.downloads.queue.map((item) => [item.id, item.status])).toEqual([
      ['episode', 'failed'],
      ['other', 'downloading'],
      ['late', 'pending'],
    ]);
    expect(state.downloads.queue[0].error).toBe('HTTP 503');

    // The next snapshot is not filtered by events that came before it.
    api.getDownloadQueue.mockResolvedValueOnce({ queue: [{ id: 'other', status: 'failed' }], is_processing: false });
    await actions.loadDownloads();
    expect(state.downloads.queue.map((item) => [item.id, item.status])).toEqual([['other', 'failed']]);
  });

  it('patches the retried row without disturbing its neighbours', async () => {
    const { actions, state, api } = await loadStore({
      getDownloadQueue: vi.fn().mockResolvedValue({
        queue: [
          { id: 'a', status: 'failed', error: 'boom' },
          { id: 'b', status: 'downloading', progress_percent: 40 },
        ],
        is_processing: true,
      }),
      retryDownload: vi.fn().mockResolvedValue({ status: 'ok' }),
    });
    await actions.loadDownloads();

    api.getDownloadQueue.mockResolvedValueOnce({ queue: [
      { id: 'a', status: 'pending' },
      { id: 'b', status: 'downloading', progress_percent: 40 },
    ], is_processing: true });
    const retried = actions.retryDownload('a');
    expect(state.downloads.queue[0].status).toBe('failed');
    await retried;

    expect(state.downloads.queue[0].status).toBe('pending');
    expect(state.downloads.queue[0].error).toBeUndefined();
    expect(state.downloads.queue[1].progress_percent).toBe(40);
    expect(api.retryDownload).toHaveBeenCalledWith('a');
  });
});

describe('cross-device sessions', () => {
  const current: Track = { id: 'current', title: 'Current', artist: 'Artist', youtube_id: 'yt-current' };
  const seed: Track = { id: 'seed', title: 'Seed', artist: 'Björk' };
  const related = Array.from({ length: 10 }, (_, i) => ({
    id: `auto-${i}`,
    title: `Auto ${i}`,
    channel: `Artist ${i}`,
  }));

  /** Everything one device publishes about an Auto session it is running. */
  async function publishedAutoSession() {
    const { actions, state, api } = await loadStore({
      relatedYouTube: vi.fn().mockResolvedValue(related),
      searchYouTube: vi.fn().mockResolvedValue([{ id: 'yt-current' }]),
    });
    actions.playFrom([current], 0);
    actions.enterAutoMode();
    actions.addAutoSource([seed], 'Björk');
    await vi.waitFor(() => expect(state.playback.queue.length).toBeGreaterThan(1));

    actions.seek(42);
    await flush();
    const body = api.putPlaybackState.mock.calls.at(-1)![0] as Record<string, any>;
    return { body, queue: state.playback.queue.map((entry) => entry.id) };
  }

  /** The same state as it reaches a second device: another device, seen now. */
  const asRemote = (body: Record<string, any>) => ({
    ...body,
    device_id: 'dev2',
    device_name: 'Phone',
    updated_at: Date.now() / 1000,
  });

  it('publishes the whole Auto workspace alongside the song', async () => {
    const { body } = await publishedAutoSession();

    expect(body.session.mode).toBe('auto');
    expect(body.session.auto.sources.map((source: { label: string }) => source.label)).toEqual(['Björk', 'Current']);
    expect(body.session.auto).not.toHaveProperty('direction');
    expect(body.session.auto).not.toHaveProperty('djProfile');
    expect(body.session.queue.length).toBeGreaterThan(1);
    expect(body.session.queue[body.session.index].id).toBe('current');
  });

  it('leaves the session out of a ping that only carries a new position', async () => {
    const { actions, api, state } = await loadStore();
    actions.playFrom([t1, t2], 0);
    actions.seek(10);
    await flush();

    actions.seek(20);
    await flush();

    const [first, second] = api.putPlaybackState.mock.calls.slice(-2).map(([body]: [any]) => body);
    expect(first.session ?? second.session).toBeDefined();
    expect('session' in second).toBe(false);
    // …until the session itself changes.
    actions.enqueue(t2);
    actions.seek(30);
    await flush();
    expect(api.putPlaybackState.mock.calls.at(-1)![0].session.queue).toHaveLength(3);
    expect(state.playback.queue).toHaveLength(3);
  });

  it('says the session is over rather than resumable once nothing is playing', async () => {
    const { actions, api } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      deleteTrack: vi.fn().mockResolvedValue({ status: 'ok' }),
    });
    await actions.syncLibrary();
    actions.playFrom([t1], 0);

    await actions.deleteTrack('t1');

    expect(api.putPlaybackState).toHaveBeenCalledWith(
      expect.objectContaining({ track_id: null, session: null }),
      expect.anything(),
    );
  });

  it('resumes an Auto session as an Auto session, route and sources included', async () => {
    const { body, queue } = await publishedAutoSession();
    const { actions, state, resumeState, audioService, nowPlayingOpen } = await loadStore({
      getPlaybackState: vi.fn().mockResolvedValue(asRemote(body)),
      relatedYouTube: vi.fn().mockResolvedValue(related),
    });

    await actions.syncLibrary();
    await actions.checkResume();
    expect(resumeState()?.device_name).toBe('Phone');

    actions.resumeHere();

    expect(state.autoMode.active).toBe(true);
    expect(state.autoMode.sources.map((source) => source.label)).toEqual(['Björk', 'Current']);
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(queue);
    expect(state.playback.currentTrack?.id).toBe('current');
    expect(state.playback.index).toBe(0);
    expect(state.playback.isPlaying).toBe(true);
    await vi.waitFor(() => expect(audioService.seek).toHaveBeenCalledWith(42));
    // Picking a session up is not asking to watch it: the workspace is rebuilt
    // behind the collapsed shell, wherever the listener happens to be.
    expect(nowPlayingOpen()).toBe(false);
  });

  it('puts this device\'s own session back paused, queue and all, after a reload', async () => {
    const { body, queue } = await publishedAutoSession();
    const { actions, state, resumeState, audioService, nowPlayingOpen } = await loadStore({
      getPlaybackState: vi.fn().mockResolvedValue({ ...body, updated_at: Date.now() / 1000 }),
    });

    await actions.syncLibrary();
    await actions.checkResume();

    expect(resumeState()).toBeNull();
    expect(state.autoMode.active).toBe(true);
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(queue);
    expect(state.playback.isPlaying).toBe(false);
    expect(state.playback.currentTime).toBe(42);
    expect(audioService.prime).toHaveBeenCalledWith('/stream/current', 42, UNMEASURED_LEVEL);
    // Reopening the app lands where the listener left the app, not on the
    // player: the session is back in the shell, waiting, not on screen.
    expect(nowPlayingOpen()).toBe(false);
  });

  it('raises the player only when Auto is the listener\'s own request', async () => {
    const { actions, nowPlayingOpen } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
    });
    await actions.syncLibrary();
    actions.playFrom([t1], 0);
    expect(nowPlayingOpen()).toBe(false);

    actions.enterAutoMode();

    expect(nowPlayingOpen()).toBe(true);
  });

  it('resumes the single song a session-less state names, as it always did', async () => {
    const { actions, state, resumeState } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getPlaybackState: vi.fn().mockResolvedValue({
        device_id: 'dev2',
        device_name: 'Phone',
        track_id: 't1',
        track: t1,
        position_sec: 12,
        is_playing: true,
        updated_at: Date.now() / 1000,
      }),
    });

    await actions.syncLibrary();
    await actions.checkResume();
    expect(resumeState()?.track_id).toBe('t1');

    actions.resumeHere();

    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t1']);
    expect(state.autoMode.active).toBe(false);
  });

  it('ignores a session that has moved on from the song the state names', async () => {
    const { body } = await publishedAutoSession();
    const { actions, state } = await loadStore({
      getLibrary: vi.fn().mockResolvedValue({ tracks: [t1], playlists: {}, settings: {}, podcast_subscriptions: [] }),
      getPlaybackState: vi.fn().mockResolvedValue(asRemote({ ...body, track_id: 't1', track: t1 })),
    });

    await actions.syncLibrary();
    await actions.checkResume();
    actions.resumeHere();

    expect(state.autoMode.active).toBe(false);
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(['t1']);
  });

  it('takes the whole session over when another device transfers playback here', async () => {
    const { body, queue } = await publishedAutoSession();
    const { initStore, state, fireSocketEvent, fireDeckEvent } = await loadStore({
      relatedYouTube: vi.fn().mockResolvedValue(related),
      putPlaybackState: vi.fn().mockResolvedValue({ status: 'ok', rev: 9 }),
    });
    initStore();
    await flush();

    const ack = vi.fn();
    fireSocketEvent('device_command', {
      name: 'session.import',
      args: { state: { ...body, device_id: 'dev1', position_sec: 42, is_playing: true } },
    }, ack);
    await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('current'));
    expect(ack).not.toHaveBeenCalled();
    fireDeckEvent('playing');
    await vi.waitFor(() => expect(ack).toHaveBeenCalledWith({ status: 'applied', rev: 9 }));

    expect(state.autoMode.active).toBe(true);
    expect(state.playback.queue.map((entry) => entry.id)).toEqual(queue);
    expect(state.playback.currentTrack?.id).toBe('current');
    expect(state.playback.isPlaying).toBe(true);
  });

  it('sends a session too big for a keepalive request as an ordinary one', async () => {
    const { initStore, actions, api } = await loadStore();
    initStore();
    await flush();

    actions.playFrom([t1, t2], 0);
    await flush();
    api.putPlaybackState.mockClear();
    window.dispatchEvent(new Event('pagehide'));
    expect(api.putPlaybackState.mock.calls.at(-1)![1]).toEqual({ keepalive: true });

    // A route long enough to pass the 64 KB a keepalive request may weigh: the
    // position report has to survive even when the session cannot ride with it.
    actions.playFrom(
      Array.from({ length: 40 }, (_, i) => ({ id: `fat-${i}`, title: 'x'.repeat(1500), artist: 'Artist' })),
      0,
    );
    await flush();
    api.putPlaybackState.mockClear();
    window.dispatchEvent(new Event('pagehide'));

    const [body, opts] = api.putPlaybackState.mock.calls.at(-1)!;
    expect(opts).toEqual({ keepalive: false });
    expect(body.session.queue.length).toBeGreaterThan(1);
  });

  it('keeps asking for a session while a handoff is still publishing one', async () => {
    vi.useFakeTimers();
    try {
      window.location.hash = '#/live?handoff=live';
      const getPlaybackState = vi.fn()
        .mockResolvedValueOnce(undefined)
        .mockResolvedValueOnce(undefined)
        .mockResolvedValue({
          device_id: 'dev2',
          device_name: 'Phone',
          track_id: 't1',
          track: t1,
          position_sec: 5,
          is_playing: true,
          updated_at: Date.now() / 1000,
        });
      const { initStore, resumeState } = await loadStore({ getPlaybackState });

      initStore();
      await vi.advanceTimersByTimeAsync(6000);

      expect(getPlaybackState.mock.calls.length).toBeGreaterThanOrEqual(3);
      expect(resumeState()?.device_name).toBe('Phone');
    } finally {
      window.location.hash = '';
      vi.useRealTimers();
    }
  });

  it('stops asking after a handful of tries on an ordinary boot', async () => {
    vi.useFakeTimers();
    try {
      const getPlaybackState = vi.fn().mockResolvedValue(undefined);
      const { initStore } = await loadStore({ getPlaybackState });

      initStore();
      await vi.advanceTimersByTimeAsync(14000);

      expect(getPlaybackState).toHaveBeenCalledTimes(3);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('playback delivery telemetry', () => {
  /** Every play-timing row of one phase, newest last. */
  const rowsFor = (api: Record<string, any>, phase: string) =>
    (api.sendPlayTiming.mock.calls as unknown[][])
      .map(([row]) => row as { phase: string; segments: Record<string, number> })
      .filter((row) => row.phase === phase);

  it('does not report the opening buffer as a stall', async () => {
    // It was reported as one, on `ui_click_to_playing`, which fires at the instant
    // of first sound — so the only spell it could ever contain was the wait the
    // listener had just sat through, and `click_to_playing_ms` beside it already
    // described that. It read 1 on 56 of 58 plays before the delivery change and 8
    // of 9 after: a metric that cannot move measures nothing.
    const { actions, api, initStore, fireDeckEvent } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    fireDeckEvent('waiting');
    fireDeckEvent('loadedmetadata');
    fireDeckEvent('canplay');
    fireDeckEvent('playing');
    await flush();

    const [start] = rowsFor(api, 'ui_click_to_playing');
    expect(start.segments.click_to_playing_ms).toBeGreaterThanOrEqual(0);
    expect(start.segments).not.toHaveProperty('stall_count');
    expect(start.segments).toHaveProperty('startup_stall_ms');
    expect(start.segments).toHaveProperty('loadedmetadata_ms');
    expect(start.segments).toHaveProperty('canplay_ms');
    expect(start.segments.ready_state).toBe(4);
    expect(start.segments.network_state).toBe(1);
    expect(start.segments).toHaveProperty('buffered_ahead_ms');
  });

  it('counts audio that stopped after it started, once the play is over', async () => {
    const { actions, api, initStore, fireDeckEvent } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    fireDeckEvent('playing');
    // The stream died mid-song and came back. This is the event the old counter
    // was supposed to be catching and never could.
    fireDeckEvent('waiting');
    fireDeckEvent('playing');
    fireDeckEvent('ended');
    await flush();

    const [delivery] = rowsFor(api, 'ui_play_delivery');
    expect(delivery.segments.rebuffer_count).toBe(1);
    expect(delivery.segments.seek_rebuffer_count).toBe(0);
  });

  it('does not blame delivery for audio that stopped because the listener seeked', async () => {
    // Dragging the scrubber into un-buffered audio stops the sound, and the
    // element reports it exactly as it reports a stream that died. Summed
    // together, a day of heavy scrubbing reads as a delivery regression.
    const { actions, api, initStore, fireDeckEvent } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    fireDeckEvent('playing');
    fireDeckEvent('seeking');
    fireDeckEvent('waiting');
    fireDeckEvent('playing');
    fireDeckEvent('ended');
    await flush();

    const [delivery] = rowsFor(api, 'ui_play_delivery');
    expect(delivery.segments.rebuffer_count).toBe(0);
    expect(delivery.segments.seek_rebuffer_count).toBe(1);
  });

  it('waits on a cold start that is still fetching instead of reloading it', async () => {
    // Recovery reloads the element, which drops everything it has fetched. On a
    // phone reaching the station over a relay, a start that needed twenty
    // seconds was reloaded at twelve and had to begin again — the reload was
    // most of the wait it was meant to cure.
    vi.useFakeTimers();
    try {
      let buffered = 0;
      const { actions, audioService, initStore, fireDeckEvent } = await loadStore({}, {
        bufferedEnd: vi.fn(() => buffered),
      });
      initStore();

      actions.playFrom([t1, t2], 0);
      fireDeckEvent('waiting');
      buffered = 3; // the deck is filling, just slowly
      await vi.advanceTimersByTimeAsync(12_000);
      expect(audioService.recover).not.toHaveBeenCalled();

      // Still nothing new by the next deadline: the load really is dead.
      await vi.advanceTimersByTimeAsync(12_000);
      expect(audioService.recover).toHaveBeenCalledTimes(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it('keeps waiting while the server spool makes measured progress', async () => {
    vi.useFakeTimers();
    try {
      let downloaded = 100;
      const never = new Promise<void>(() => {});
      const longPreview: Track = {
        id: 'long0000001', title: 'Long work', artist: 'Artist', source: 'preview',
      };
      const { actions, audioService, initStore } = await loadStore({
        __previewPreparation: () => ({ state: 'pending', downloaded_bytes: downloaded }),
      }, {
        load: vi.fn(() => never),
      });
      initStore();

      actions.playTrack(longPreview);
      await vi.advanceTimersByTimeAsync(12_000);
      expect(audioService.recover).not.toHaveBeenCalled();

      downloaded = 200;
      await vi.advanceTimersByTimeAsync(12_000);
      expect(audioService.recover).not.toHaveBeenCalled();

      // No byte moved during the next interval: now recovery is justified.
      await vi.advanceTimersByTimeAsync(12_000);
      expect(audioService.recover).toHaveBeenCalledOnce();
    } finally {
      vi.useRealTimers();
    }
  });

  it('recovers a load whose play promise never settles even without waiting events', async () => {
    vi.useFakeTimers();
    try {
      const never = new Promise<void>(() => {});
      const { actions, audioService, initStore } = await loadStore({}, {
        load: vi.fn(() => never),
      });
      initStore();

      actions.playTrack(t1);
      await vi.advanceTimersByTimeAsync(12_000);

      expect(audioService.recover).toHaveBeenCalledOnce();
    } finally {
      vi.useRealTimers();
    }
  });

  it('reports a play that never made a sound as an attempt, not as a delivery', async () => {
    // `ui_play_delivery` answers "did the music keep playing". A track that never
    // played has no answer to give, and `ui_attempt_cancelled` already covers it.
    const { actions, api, initStore } = await loadStore();
    initStore();

    actions.playFrom([t1, t2], 0);
    await flush();
    actions.next();
    await flush();

    expect(rowsFor(api, 'ui_play_delivery')).toHaveLength(0);
    expect(rowsFor(api, 'ui_attempt_cancelled').length).toBeGreaterThan(0);
  });
});

describe('dismiss playback', () => {
  it('empties the session and ignores a late load failure', async () => {
    let reject!: (error: Error) => void;
    const pending = new Promise<void>((_resolve, fail) => { reject = fail; });
    const { actions, state, audioService, api } = await loadStore({}, { load: vi.fn(() => pending) });
    actions.playTrack(t1);
    actions.playNext(t2);
    actions.dismissPlayback();
    reject(new Error('late failure'));
    await flush();
    expect(audioService.stop).toHaveBeenCalledOnce();
    expect(state.playback).toMatchObject({ currentTrack: null, queue: [], index: -1, phase: 'idle', currentTime: 0, duration: 0, isPlaying: false, isLoading: false, needsGesture: false, previewPreparation: null });
    expect(api.putPlaybackState).toHaveBeenLastCalledWith(expect.objectContaining({ track: null, track_id: null, is_playing: false, position_sec: 0 }), expect.anything());
    audioService.load.mockResolvedValue(undefined);
    actions.playTrack(t2);
    expect(state.playback.currentTrack?.id).toBe('t2');
  });

  it('cancels an outstanding DJ plan so it cannot refill the deck', async () => {
    const pending = deferred<ReturnType<typeof autoPlan>>();
    const { actions, state } = await loadStore({ planDjQueue: vi.fn(() => pending.promise) });
    actions.playTrack(t1);
    actions.enterAutoMode();
    actions.dismissPlayback();
    pending.resolve(autoPlan(['next']));
    await flush();
    expect(state.playback.currentTrack).toBeNull();
    expect(state.playback.queue).toEqual([]);
    expect(state.autoMode).toMatchObject({ active: false, phase: 'idle', sources: [], transition: { status: 'idle' } });
  });

  it('dismissal retires callbacks from a DJ handoff already in flight', async () => {
    let callbacks!: { onDominant: () => void; onComplete: (position: number) => void };
    const { actions, state } = await loadStore({}, {
      armTransition: vi.fn((_url: string, _plan: unknown, next: typeof callbacks) => { callbacks = next; }),
    });
    actions.playTrack(t1);
    actions.enterAutoMode();
    actions.playNow(t2);
    expect(callbacks).toBeDefined();
    actions.dismissPlayback();
    callbacks.onDominant();
    callbacks.onComplete(15);
    expect(state.playback).toMatchObject({ currentTrack: null, queue: [], phase: 'idle', currentTime: 0 });
  });
});

describe('DJ sources: one piece of music, chosen at once', () => {
  const oliver: Track = { id: 'oliver', title: 'Gecko', artist: 'Oliver Heldens' };
  const collection: Track[] = [
    { id: 'fav-1', title: 'Fav One', artist: 'Electronic' },
    { id: 'fav-2', title: 'Fav Two', artist: 'Electronic' },
    { id: 'fav-3', title: 'Fav Three', artist: 'Electronic' },
  ];

  it('moves the session onto a new source at once, keeping only songs requested one at a time', async () => {
    // The drive: favourites added "to the session" as a whole collection rode
    // through three changes of session and filled a Willie Colón route with
    // electronic music.
    const gate = deferred<ReturnType<typeof autoPlan>>();
    const planDjQueue = vi.fn().mockResolvedValueOnce(autoPlan(['old-1', 'old-2'])).mockReturnValue(gate.promise);
    const { actions, state, audioService } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(3));
    await actions.placeAutoTracks(collection);
    await actions.placeAutoTrack({ id: 'request', title: 'Single request', artist: 'Extremoduro' });
    const request = state.playback.queue.find((row) => row.id === 'request')!;
    const revision = state.autoMode.directionRevision ?? 0;
    audioService.load.mockClear();
    audioService.resume.mockClear();
    const position = state.playback.currentTime;

    expect(await actions.changeAutoSession([{ ...t2, id: 'willie' }], 'Willie Colón')).toBe(true);

    // Nothing is waited on: the source, the direction and the route change now.
    expect(state.autoMode.sources.map((source) => source.label)).toEqual(['Willie Colón']);
    expect(state.autoMode.directionRevision).toBe(revision + 1);
    expect(state.autoMode.exploration).toEqual([]);
    expect(state.playback.queue.map((row) => row.id)).toEqual(['t1', 'request']);
    expect(state.playback.queue[1].queueId).toBe(request.queueId);
    expect(planDjQueue.mock.calls.at(-1)![0]).toMatchObject({
      sources: [{ label: 'Willie Colón' }], exploration: [], direction_revision: revision + 1,
      seed: expect.objectContaining({ id: 'request' }),
    });
    gate.resolve(autoPlan(['new-1', 'new-2']));
    await vi.waitFor(() => expect(state.playback.queue.map((row) => row.id)).toEqual(['t1', 'request', 'new-1', 'new-2']));
    // The song that was playing simply carries on.
    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(state.playback.currentTime).toBe(position);
    expect(audioService.load).not.toHaveBeenCalled();
    expect(audioService.resume).not.toHaveBeenCalled();
    actions.exitAutoMode();
  });

  it('starts the session from a chosen song: it is next, reached by an ordinary DJ transition', async () => {
    const refineDjTransition = vi.fn().mockResolvedValue({ measured: false });
    const planDjQueue = vi.fn().mockResolvedValueOnce(autoPlan(['old-1', 'old-2'])).mockResolvedValue(autoPlan(['new-1']));
    const { actions, state, audioService } = await loadStore({ planDjQueue, refineDjTransition });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(3));
    audioService.load.mockClear();

    expect(await actions.startDjFromTrack(oliver)).toBe(true);

    expect(state.autoMode.sources[0].tracks).toEqual([oliver]);
    expect(state.playback.queue[1].id).toBe('oliver');
    expect(state.autoMode.plan[state.playback.queue[1].queueId]).toMatchObject({ fromKey: expect.any(String), transition: undefined });
    // The DJ measures the seam into it now; when to leave the current song is
    // still the DJ's call.
    expect(refineDjTransition).toHaveBeenCalledWith(expect.objectContaining({
      from: expect.objectContaining({ id: 't1' }), to: expect.objectContaining({ id: 'oliver' }),
    }), expect.any(AbortSignal));
    expect(audioService.load).not.toHaveBeenCalled();
    expect(planDjQueue.mock.calls.at(-1)![0].seed).toMatchObject({ id: 'oliver' });
    await vi.waitFor(() => expect(state.playback.queue.map((row) => row.id)).toEqual(['t1', 'oliver', 'new-1']));
    actions.exitAutoMode();
  });

  it('starts from the song that is playing without queueing it again', async () => {
    const planDjQueue = vi.fn().mockResolvedValueOnce(autoPlan(['old-1'])).mockResolvedValue(autoPlan(['new-1']));
    const { actions, state } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));

    expect(await actions.startDjFromTrack(t1)).toBe(true);

    expect(state.autoMode.sources[0].tracks).toEqual([expect.objectContaining({ id: 't1' })]);
    await vi.waitFor(() => expect(state.playback.queue.map((row) => row.id)).toEqual(['t1', 'new-1']));
    actions.exitAutoMode();
  });

  it('starts DJ from a song chosen during NORMAL playback without planning from the playing song first', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['new']));
    const { actions, state, audioService } = await loadStore({ planDjQueue, refineDjTransition: vi.fn().mockResolvedValue({ measured: false }) });
    actions.playFrom([t1, t2], 0);
    actions.enqueue({ id: 'request', title: 'Request', artist: 'A' });
    const requestId = state.playback.queue.find((row) => row.id === 'request')!.queueId;
    const position = state.playback.currentTime;
    const playing = state.playback.isPlaying;
    audioService.load.mockClear(); audioService.resume.mockClear();

    expect(await actions.startDjFromTrack(oliver)).toBe(true);

    expect(planDjQueue).toHaveBeenCalledTimes(1);
    expect(planDjQueue.mock.calls[0][0]).toMatchObject({ sources: [{ tracks: [oliver] }] });
    expect(state.autoMode.active).toBe(true);
    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(state.playback.currentTime).toBe(position);
    expect(state.playback.isPlaying).toBe(playing);
    expect(state.playback.queue.slice(0, 3).map((row) => row.id)).toEqual(['t1', 'oliver', 'request']);
    expect(state.playback.queue.find((row) => row.id === 'request')?.queueId).toBe(requestId);
    expect(audioService.load).not.toHaveBeenCalled(); expect(audioService.resume).not.toHaveBeenCalled();
    actions.exitAutoMode();
  });

  it('cancels a prepared but silent handoff, and lets one that is already sounding finish', async () => {
    let phase = 'armed';
    const cancelMix = vi.fn(() => { phase = 'idle'; });
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['old']));
    const { actions, state } = await loadStore({ planDjQueue }, { mixPhase: () => phase, cancelMix });
    actions.playFrom([t1], 0); actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));

    phase = 'armed'; cancelMix.mockClear();
    actions.changeAutoSession([t2], 'New direction');
    expect(cancelMix).toHaveBeenCalledWith('superseded');

    phase = 'crossfading'; cancelMix.mockClear();
    actions.changeAutoSession([oliver], 'Another');
    expect(cancelMix).not.toHaveBeenCalled();
    actions.exitAutoMode();
  });

  it('keeps retrying a source whose neighbourhood is still being read, with the song playing on', async () => {
    const cold = { ...autoPlan([]), warming: true, degraded: true, empty_reason: 'temporary_failure' };
    const planDjQueue = vi.fn().mockResolvedValueOnce(autoPlan(['old'])).mockResolvedValueOnce(cold).mockResolvedValue(autoPlan(['new']));
    const { actions, state, audioService } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0); actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(2));
    vi.useFakeTimers();
    try {
      audioService.load.mockClear();
      actions.changeAutoSession([oliver], 'Oliver');
      await vi.advanceTimersByTimeAsync(0);
      expect(state.playback.queue.map((row) => row.id)).toEqual(['t1']);
      expect(state.autoMode.sources[0].label).toBe('Oliver');
      await vi.advanceTimersByTimeAsync(2_000);
      expect(state.playback.queue.map((row) => row.id)).toEqual(['t1', 'new']);
      expect(audioService.load).not.toHaveBeenCalled();
    } finally { actions.exitAutoMode(); vi.useRealTimers(); }
  });

  it('never lets an answer for the previous source land after a change', async () => {
    const old = deferred<ReturnType<typeof autoPlan>>();
    const planDjQueue = vi.fn().mockReturnValueOnce(old.promise).mockResolvedValue(autoPlan(['new']));
    const { actions, state } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0); actions.enterAutoMode();
    await vi.waitFor(() => expect(planDjQueue).toHaveBeenCalledTimes(1));
    actions.changeAutoSession([t2], 'House');
    old.resolve(autoPlan(['old']));
    await flush();
    await vi.waitFor(() => expect(state.playback.queue.map((row) => row.id)).toEqual(['t1', 'new']));
    actions.exitAutoMode();
  });

  it('does not change anything for podcasts or outside DJ', async () => {
    const planDjQueue = vi.fn();
    const { actions, state } = await loadStore({ planDjQueue });
    expect(await actions.changeAutoSession([oliver], 'Oliver')).toBe(false);
    const episode = { ...t1, media_kind: 'podcast_episode' as const };
    expect(await actions.startDjFromTrack(episode)).toBe(false);
    actions.playTrack(episode);
    expect(await actions.startDjFromTrack(oliver)).toBe(false);
    expect(state.autoMode.active).toBe(false);
    expect(planDjQueue).not.toHaveBeenCalled();
  });

  it('uses the selected song as the opening when starting DJ without playback', async () => {
    const planDjQueue = vi.fn().mockResolvedValue({ ...autoPlan(Array.from({ length: 8 }, (_, i) => `new-${i}`)), opening: { ...oliver, source_pool: 'local' } });
    const { actions, state } = await loadStore({ planDjQueue });
    expect(await actions.startDjFromTrack(oliver)).toBe(true);
    await vi.waitFor(() => expect(state.playback.currentTrack?.id).toBe('oliver'));
    expect(planDjQueue).toHaveBeenCalledTimes(1);
    expect(planDjQueue.mock.calls[0][0].seed).toBeUndefined();
    actions.exitAutoMode();
  });
});

describe('DJ handoffs that cannot blend', () => {
  type Callbacks = { onDominant: () => void; onComplete: (position: number) => void; onStaged?: () => void; onError: () => void };

  async function armedStore(audio: Record<string, unknown> = {}) {
    let callbacks: Callbacks | null = null;
    let phase = 'idle';
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['next-1', 'next-2', 'next-3']));
    const store = await loadStore(
      { planDjQueue, refineDjTransition: vi.fn().mockResolvedValue({ measured: false }), __previewPreparationState: () => 'ready' },
      {
        armTransition: vi.fn((_url: string, _plan: unknown, next: Callbacks) => { callbacks = next; phase = 'armed'; }),
        mixPhase: () => phase,
        cancelMix: vi.fn(() => { phase = 'idle'; }),
        takeStaged: vi.fn(() => Promise.resolve()),
        ...audio,
      },
    );
    const current: Track = { id: 'current', title: 'Current', artist: 'Artist', duration: 180 };
    store.initStore();
    store.actions.playFrom([current], 0);
    store.fireDeckEvent('playing');
    store.actions.enterAutoMode();
    await vi.waitFor(() => expect(store.state.playback.queue.length).toBe(4));
    (store.deck as unknown as { currentTime: number }).currentTime = 150;
    store.fireDeckEvent('timeupdate');
    store.fireDeckEvent('timeupdate');
    expect(callbacks).not.toBeNull();
    return { ...store, callbacks: () => callbacks!, setPhase: (value: string) => { phase = value; } };
  }

  it('hands the next song over the ordinary way when its blend is given up at the boundary', async () => {
    // The drive: the outgoing song ended with the next one stalled, and the
    // set sat on a finished song until Play started it again from 0:00.
    const { actions, state, audioService, deck, fireDeckEvent, callbacks, setPhase } = await armedStore();
    setPhase('idle');
    callbacks().onStaged!();
    expect(state.autoMode.transition.status).toBe('idle');

    Object.assign(deck, { ended: true, paused: true, currentTime: 180 });
    fireDeckEvent('ended');

    expect(audioService.takeStaged).toHaveBeenCalledWith('/preview/next-1', expect.any(Number));
    expect(state.playback.currentTrack?.id).toBe('next-1');
    expect(state.playback.phase).toBe('loading');
    actions.exitAutoMode();
  });

  it('supervises a song the DJ blended in like one that was loaded', async () => {
    const { actions, state, audioService, fireDeckEvent, callbacks, api } = await armedStore();
    vi.useFakeTimers();
    try {
      callbacks().onDominant();
      expect(state.playback.currentTrack?.id).toBe('next-1');
      fireDeckEvent('waiting');
      await vi.advanceTimersByTimeAsync(3_500);
      expect(audioService.recover).toHaveBeenCalledWith('/preview/next-1', expect.any(Number), expect.any(Number));
      expect(api.sendPlayTiming).toHaveBeenCalledWith(expect.objectContaining({ phase: 'ui_recovery_started', trigger: 'handoff' }));
    } finally { actions.exitAutoMode(); vi.useRealTimers(); }
  });

  it('never ignores Next: a handoff that cannot blend yet becomes an ordinary skip', async () => {
    const startMixNow = vi.fn();
    const { actions, state, audioService, callbacks, setPhase } = await armedStore({ startMixNow });
    startMixNow.mockImplementation(() => { setPhase('idle'); callbacks().onStaged!(); return 'staged'; });

    await actions.autoSkip();

    expect(audioService.takeStaged).toHaveBeenCalledWith('/preview/next-1', expect.any(Number));
    expect(state.playback.currentTrack?.id).toBe('next-1');
    actions.exitAutoMode();
  });

  it('skips the song now heard when Next lands on a blend that had already handed over', async () => {
    const startMixNow = vi.fn();
    const mixIsDominant = vi.fn(() => true);
    const { actions, state, audioService, callbacks, setPhase } = await armedStore({ startMixNow, mixIsDominant });
    callbacks().onDominant();
    setPhase('crossfading');
    startMixNow.mockImplementation(() => { setPhase('idle'); callbacks().onComplete(3); return 'finished'; });
    (audioService.armTransition as ReturnType<typeof vi.fn>).mockClear();

    await actions.autoSkip();

    expect(audioService.armTransition).toHaveBeenCalledWith('/preview/next-2', expect.anything(), expect.anything(), expect.objectContaining({ manual: true }));
    expect(state.playback.currentTrack?.id).toBe('next-1');
    actions.exitAutoMode();
  });

  it('carries on to the next song when Play is pressed on a finished one', async () => {
    const { actions, state, deck, audioService, setPhase } = await armedStore();
    setPhase('idle');
    (deck as unknown as { ended: boolean; paused: boolean }).ended = true;
    (deck as unknown as { paused: boolean }).paused = true;
    state.playback.isPlaying && actions.pausePlayback();
    audioService.load.mockClear();

    actions.resumePlayback();

    expect(state.playback.currentTrack?.id).toBe('next-1');
    expect(audioService.resume).not.toHaveBeenCalledWith('ui');
    actions.exitAutoMode();
  });
});

describe('DJ exploration provenance', () => {
  it('only explores automatic tracks once sounding, and resets exploration on Change', async () => {
    const planDjQueue = vi.fn().mockResolvedValue(autoPlan(['auto-1', 'auto-2', 'auto-3', 'auto-4']));
    const store = await loadStore({ planDjQueue });
    const { actions, state, fireDeckEvent } = store;
    store.initStore();
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    await vi.waitFor(() => expect(state.playback.queue.length).toBe(5));
    expect(state.autoMode.exploration).toEqual([]);
    actions.next();
    expect(state.autoMode.exploration).toEqual([]);
    fireDeckEvent('playing');
    expect(state.autoMode.exploration?.map((track) => track.id)).toEqual(['auto-1']);
    await actions.placeAutoTrack({ id: 'request', title: 'Unrelated request', artist: 'Other' });
    while (state.playback.currentTrack?.id !== 'request') actions.next();
    fireDeckEvent('playing');
    expect(state.autoMode.exploration?.some((track) => track.id === 'request')).toBe(false);
    const revision = state.autoMode.directionRevision;
    const exploration = state.autoMode.exploration?.map((track) => track.id);
    actions.addAutoSource([t2], 'Additional influence');
    expect(state.autoMode.exploration?.map((track) => track.id)).toEqual(exploration);
    expect(state.autoMode.directionRevision).toBe(revision);
    planDjQueue.mockResolvedValue(autoPlan(['new-1', 'new-2']));
    expect(await actions.changeAutoSession([t2], 'New direction')).toBe(true);
    expect(state.autoMode.exploration).toEqual([]);
    expect(state.autoMode.directionRevision).toBe(revision! + 1);
    expect(planDjQueue.mock.calls.some(([body]) => body.direction_revision === revision! + 1 && body.exploration.length === 0)).toBe(true);
    fireDeckEvent('playing');
    expect(state.autoMode.exploration).toEqual([]);
    actions.next();
    fireDeckEvent('playing');
    expect(state.autoMode.exploration?.map((track) => track.id)).toEqual(['new-1']);
    actions.exitAutoMode();
  });
});

describe('output recovery state', () => {
  it('shows a recoverable pause without resuming from an unrelated page gesture', async () => {
    let health = 'recovering';
    const { initStore, actions, state, audioService, fireDeckEvent } = await loadStore({}, {
      outputHealth: () => health,
    });
    initStore();
    actions.playFrom([t1], 0);
    fireDeckEvent('playing');
    fireDeckEvent('outputhealth');
    expect(state.playback.phase).toBe('recovering');
    expect(state.playback.isPlaying).toBe(false);
    health = 'needs_play';
    fireDeckEvent('outputhealth');
    expect(state.playback.phase).toBe('paused');
    expect(state.playback.needsGesture).toBe(true);
    window.dispatchEvent(new Event('pointerdown'));
    expect(audioService.resume).not.toHaveBeenCalled();
    actions.resumePlayback('media_session');
    expect(audioService.resume).toHaveBeenCalledWith('media_session');
    expect(state.playback.needsGesture).toBe(false);
  });

  it('retires pending load failures when the system pauses the programme', async () => {
    let reject!: (error: Error) => void;
    const pending = new Promise<void>((_, fail) => { reject = fail; });
    const { initStore, actions, state, audioService, fireDeckEvent } = await loadStore({}, {
      load: vi.fn(() => pending),
    });
    initStore();
    actions.playFrom([t1, t2], 0);
    fireDeckEvent('pause');
    reject(new Error('late load failure'));
    await flush();
    expect(state.playback.phase).toBe('paused');
    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(audioService.recover).not.toHaveBeenCalled();
    expect(audioService.load).toHaveBeenCalledTimes(1);
  });
});

describe('preview preparation ownership', () => {
  const previews: Track[] = Array.from({ length: 7 }, (_, n) => ({
    id: String(n).padStart(11, '0'), title: String(n), artist: 'Artist', source: 'preview',
  }));

  it('owns the selection immediately and only acquires its three successors once audible', async () => {
    const { actions, initStore, fireDeckEvent, firePreviewStatus, preparationOwners, prefetchPreviews, audioService } = await loadStore();
    initStore();
    actions.playFrom(previews, 0);
    expect(preparationOwners[0].ids).toEqual([previews[0].id]);
    expect(preparationOwners[1].ids).toEqual([]);
    firePreviewStatus(previews[0].id, { state: 'pending' });
    expect(audioService.stage).not.toHaveBeenCalled();
    expect(preparationOwners[1].ids).toEqual([]);
    fireDeckEvent('playing');
    expect(preparationOwners[1].ids).toEqual(previews.slice(1, 4).map(t => t.id));
    expect(prefetchPreviews).not.toHaveBeenCalled();

    actions.playFrom(previews.slice(5), 0);
    expect(preparationOwners[0].ids).toEqual([previews[5].id]);
    expect(preparationOwners[1].ids).toEqual([]);
    actions.dismissPlayback();
    expect(preparationOwners.map(o => o.ids)).toEqual([[], []]);
  });

  it('updates interest on queue removal and ignores obsolete verdicts', async () => {
    const { actions, state, initStore, fireDeckEvent, firePreviewStatus, preparationOwners } = await loadStore();
    initStore();
    actions.playFrom(previews, 0);
    fireDeckEvent('playing');
    actions.removeFromQueue(1);
    expect(preparationOwners[1].ids).toEqual(previews.slice(2, 5).map(t => t.id));
    const before = state.playback.queue.slice();
    firePreviewStatus(previews[1].id, { state: 'unavailable' });
    expect(state.playback.queue).toEqual(before);
    actions.dismissPlayback();
    firePreviewStatus(previews[0].id, { state: 'pending' });
    expect(state.playback.previewPreparation).toBeNull();
  });

  it('keeps the normal playback order when a later preview becomes ready first', async () => {
    const s = await loadStore({
      __previewPreparationState: (id: string) => id === previews[2].id ? 'ready' : 'streamable',
    });
    s.initStore();
    s.actions.playFrom(previews, 0);
    s.fireDeckEvent('playing');
    s.firePreviewStatus(previews[2].id, { state: 'ready' });

    expect(s.state.autoMode.active).toBe(false);
    expect(s.state.playback.queue.map(row => row.id)).toEqual(previews.map(track => track.id));
  });

  it('revalidates owned IDs on reconnect and resume without discarding a staged deck', async () => {
    const readiness: Record<string, 'ready' | 'cold'> = {};
    const { actions, initStore, fireSocketEvent, fireDeckEvent, firePreviewStatus, preparationOwners, audioService } = await loadStore({
      __previewPreparationState: (id: string) => readiness[id] ?? 'ready',
      registerDevice: vi.fn().mockResolvedValue({}),
    });
    initStore();
    actions.playFrom(previews, 0);
    fireDeckEvent('playing');
    expect(audioService.stage).toHaveBeenCalled();
    audioService.clearStaged.mockClear();
    fireSocketEvent('connect');
    document.dispatchEvent(new Event('resume'));
    for (const owner of preparationOwners) expect(owner.revalidate).toHaveBeenCalledTimes(2);
    readiness[previews[1].id] = 'cold';
    firePreviewStatus(previews[1].id, { state: 'cold' });
    expect(audioService.clearStaged).not.toHaveBeenCalled();
  });

  it('releases preview owners when starting a podcast', async () => {
    const { actions, initStore, fireDeckEvent, preparationOwners } = await loadStore({
      podcastPeek: vi.fn().mockResolvedValue({ stream_token: 'token' }),
    });
    initStore();
    actions.playFrom(previews, 0);
    fireDeckEvent('playing');
    await actions.playEpisode({ guid: 'episode', title: 'Episode', enclosure_url: 'https://example.org/audio.mp3' });
    expect(preparationOwners.map(o => o.ids)).toEqual([[], []]);
  });
});

describe('preparation ownership after generated queue cleanup', () => {
  it('drops subscriptions for the Auto route when leaving Auto', async () => {
    const { actions, initStore, fireDeckEvent, preparationOwners } = await loadStore({
      planDjQueue: vi.fn().mockResolvedValue(autoPlan(['route-00001', 'route-00002'])),
    });
    initStore();
    actions.playTrack(t1);
    fireDeckEvent('playing');
    actions.enterAutoMode();
    // Planning owns asynchronous work beyond one timer turn. Wait for its
    // observable ownership before testing that leaving Auto releases it.
    await vi.waitFor(() => expect(preparationOwners[1].ids).toContain('route-00001'));
    actions.exitAutoMode();
    expect(preparationOwners[1].ids).toEqual([]);
  });

  it('releases generated Autoplay interest when Autoplay is disabled', async () => {
    const upcoming: Track = { id: 'future00001', title: 'Future', artist: 'A', source: 'preview' };
    const { actions, state, initStore, fireDeckEvent, preparationOwners } = await loadStore({
      setAutoplayEnabled: vi.fn().mockResolvedValue({}),
    });
    initStore();
    actions.playFrom([t1, upcoming], 0);
    fireDeckEvent('playing');
    const { setState } = await import('./core');
    setState('playback', 'autoplayEnabled', true);
    setState('playback', 'queue', 1, { queueLane: 'generated', queueSource: 'autoplay' });
    expect(preparationOwners[1].ids).toEqual([upcoming.id]);
    await actions.setAutoplayEnabled(false);
    expect(state.playback.queue).toHaveLength(1);
    expect(preparationOwners[1].ids).toEqual([]);
  });
});

it('carries catalog navigation and provenance from a DJ plan into its queue', async () => {
  const response = autoPlan(['43S_qfT6vpo']);
  Object.assign(response.items[0], { artist: 'Extremoduro', artist_is_channel: false,
    deezer_artist_id: '4163', deezer_album_id: '89128', source_artist: 'Extremoduro (Oficial)' });
  const { actions, state } = await loadStore({ planDjQueue: vi.fn().mockResolvedValue(response) });
  actions.playFrom([t1], 0);
  actions.enterAutoMode();
  await vi.waitFor(() => expect(state.playback.queue).toHaveLength(2));
  expect(state.playback.queue[1]).toMatchObject({ artist: 'Extremoduro', artist_is_channel: false,
    deezer_artist_id: '4163', deezer_album_id: '89128', source_artist: 'Extremoduro (Oficial)' });
  actions.exitAutoMode();
});


describe('podcast progress and time jumps', () => {
  const episode = (guid: string) => ({ guid, title: guid, enclosure_url: `https://example.com/${guid}.mp3`, duration_sec: 180 });

  it('stacks rapid jumps from the live media clock and clamps at both ends', async () => {
    const { actions, audioService, deck, state } = await loadStore();
    actions.playFrom([t1, t2], 0);
    deck.currentTime = 40; // The store clock can be stale after background playback.
    audioService.seek.mockImplementation((position: number) => { deck.currentTime = position; });
    actions.seekBy(15);
    actions.seekBy(15);
    expect(state.playback.currentTime).toBe(70);
    actions.seekBy(-100);
    expect(deck.currentTime).toBe(0);
    actions.seekBy(500);
    expect(deck.currentTime).toBe(180);
    expect(state.playback.currentTrack?.id).toBe(t1.id);
  });

  it('saves each episode before a show switch and restores streaming and downloaded copies', async () => {
    const { actions, audioService, deck, fireDeckEvent, initStore } = await loadStore({ podcastPeek: vi.fn().mockResolvedValue({ stream_token: 'token' }) });
    initStore();
    await actions.playEpisode(episode('a'), 'Show A');
    fireDeckEvent('playing');
    deck.currentTime = 87;
    await actions.playEpisode(episode('b'), 'Show B');
    deck.currentTime = 0;
    fireDeckEvent('playing');
    deck.currentTime = 31;
    await actions.playEpisode(episode('a'), 'Show A');
    expect(audioService.load).toHaveBeenLastCalledWith('/podcast/token', 1, 87);
    // Metadata for the restored source is still pending: it cannot erase 87.
    deck.currentTime = 0;
    actions.playFrom([{ id: 'download-a', title: 'A', artist: 'Show A', media_kind: 'podcast_episode', podcast_enclosure_url: episode('a').enclosure_url }], 0);
    expect(audioService.load).toHaveBeenLastCalledWith('/stream/download-a', UNMEASURED_LEVEL, 87);
  });

  it('does not let a late token replace the newly selected episode', async () => {
    const pending = deferred<{ stream_token: string }>();
    const { actions, audioService } = await loadStore({ podcastPeek: vi.fn().mockReturnValueOnce(pending.promise).mockResolvedValue({ stream_token: 'b' }) });
    const first = actions.playEpisode(episode('a'));
    await actions.playEpisode(episode('b'));
    pending.resolve({ stream_token: 'a' });
    await first;
    expect(audioService.load).toHaveBeenCalledTimes(1);
    expect(audioService.load).toHaveBeenLastCalledWith('/podcast/b', 1, 0);
  });

  it('reloads the selected episode when paused before its token arrives', async () => {
    const pending = deferred<{ stream_token: string }>();
    const { actions, audioService, deck } = await loadStore({ podcastPeek: vi.fn().mockReturnValueOnce(pending.promise).mockResolvedValue({ stream_token: 'resumed' }) });
    deck.currentTime = 90; // Still the outgoing source's clock.
    const first = actions.playEpisode(episode('a'));
    actions.pausePlayback();
    pending.resolve({ stream_token: 'old' });
    await first;
    expect(audioService.load).not.toHaveBeenCalled();
    actions.resumePlayback();
    await vi.waitFor(() => expect(audioService.load).toHaveBeenLastCalledWith('/podcast/resumed', 1, 0));
  });

  it('reloads queued streamed episodes through a podcast token', async () => {
    const { actions, audioService, api } = await loadStore({ podcastPeek: vi.fn().mockResolvedValue({ stream_token: 'queued' }) });
    actions.playFrom([{ id: 'episode', title: 'Episode', artist: 'Show', source: 'preview', media_kind: 'podcast_episode', podcast_enclosure_url: episode('a').enclosure_url }], 0);
    await vi.waitFor(() => expect(audioService.load).toHaveBeenCalledWith('/podcast/queued', 1, 0));
    expect(api.podcastPeek).toHaveBeenCalledWith(episode('a').enclosure_url);
  });
});


it('authenticated runtime starts once, closes once, and starts a fresh socket for the next account', async () => {
  const store = await loadStore();
  store.initStore();
  store.initStore();
  expect(store.createSocket).toHaveBeenCalledTimes(1);
  store.disposeStore();
  store.disposeStore();
  expect(store.disconnect).toHaveBeenCalledTimes(1);
  store.fireSocketEvent('device_command', { name: 'play.tracks', args: { tracks: [{ id: 'old-account', title: 'Old', artist: 'A' }], index: 0 } });
  await flush();
  expect(store.state.playback.queue).toEqual([]);
  store.initStore();
  expect(store.createSocket).toHaveBeenCalledTimes(2);
  store.disposeStore();
  expect(store.disconnect).toHaveBeenCalledTimes(2);
});


describe('desktop paused queue navigation', () => {
  it('selects the next paused track without loading or sounding it, then loads it on play', async () => {
    const { actions, state, audioService, initStore, fireDeckEvent } = await loadStore();
    initStore();
    actions.playFrom([t1, t2], 0);
    fireDeckEvent('playing');
    actions.pausePlayback();
    fireDeckEvent('pause');
    audioService.load.mockClear();
    actions.next('next', true);
    expect(state.playback.currentTrack?.id).toBe('t2');
    expect(state.playback.isPlaying).toBe(false);
    expect(state.playback.phase).toBe('paused');
    expect(audioService.load).not.toHaveBeenCalled();
    actions.resumePlayback('media_session');
    expect(audioService.load).toHaveBeenCalled();
  });
  it('selects the previous paused track without starting audio', async () => {
    const { actions, state, audioService, initStore, fireDeckEvent } = await loadStore();
    initStore();
    actions.playFrom([t1, t2], 1);
    fireDeckEvent('playing');
    actions.pausePlayback();
    fireDeckEvent('pause');
    audioService.load.mockClear();
    actions.prev(true);
    expect(state.playback.currentTrack?.id).toBe('t1');
    expect(state.playback.isPlaying).toBe(false);
    expect(audioService.load).not.toHaveBeenCalled();
  });
});

describe('external music selections in DJ', () => {
  it.each(['track', 'context', 'shuffle', 'collection'] as const)('starts a fresh session for a %s selection and rejects the old plan', async kind => {
    const oldPlan = deferred<ReturnType<typeof autoPlan>>();
    const planDjQueue = vi.fn().mockReturnValueOnce(oldPlan.promise).mockResolvedValue(autoPlan(['new-runway']));
    const { actions, state, audioService } = await loadStore({ planDjQueue });
    actions.playFrom([t1], 0);
    actions.enterAutoMode();
    actions.playNext({ ...t1, id: 'old-request' });
    actions.addAutoSource([{ ...t1, id: 'old-source' }], 'Old');
    if (kind === 'track') actions.playTrack(t2);
    if (kind === 'context') actions.playFrom([t1, t2], 1);
    if (kind === 'shuffle') actions.playShuffled([t2]);
    if (kind === 'collection') actions.startDjSelection([t2, { ...t1, id: 'collection-other' }], 'Collection');
    expect(state.playback.currentTrack?.id).toBe(t2.id);
    expect(state.playback.currentTime).toBe(0);
    expect(state.autoMode.active).toBe(true);
    expect(state.autoMode.sources).toHaveLength(1);
    expect(state.autoMode.sources[0].tracks.map(track => track.id)).toEqual(kind === 'collection' ? ['t2', 'collection-other'] : ['t2']);
    expect(state.autoMode.heard.map(track => track.id)).toEqual(['t2']);
    expect(audioService.load).toHaveBeenLastCalledWith('/stream/t2', expect.any(Number));
    oldPlan.resolve(autoPlan(['old-runway']));
    await flush();
    expect(state.playback.queue.map(track => track.id)).toEqual(['t2', 'new-runway']);
    expect(planDjQueue.mock.calls[0][0].session_id).not.toBe(planDjQueue.mock.calls.at(-1)![0].session_id);
    expect(planDjQueue.mock.calls.at(-1)![0].seed.id).toBe('t2');
    actions.exitAutoMode();
  });
  it('starts again even when the selected song is the one playing', async () => {
    const { actions, state, audioService } = await loadStore();
    actions.playTrack(t1); actions.enterAutoMode();
    actions.seek(60);
    audioService.load.mockClear();
    actions.playTrack(t1);
    expect(state.playback.currentTime).toBe(0);
    expect(audioService.load).toHaveBeenCalledOnce();
    actions.exitAutoMode();
  });
  it('retires callbacks from an interrupted blend when selecting externally', async () => {
    let callbacks!: { onDominant: () => void; onComplete: (position: number) => void };
    const { actions, state } = await loadStore({}, {
      armTransition: vi.fn((_url: string, _plan: unknown, next: typeof callbacks) => { callbacks = next; }),
    });
    actions.playTrack(t1); actions.enterAutoMode(); actions.playNow(t2);
    expect(callbacks).toBeDefined();
    actions.playTrack({ ...t1, id: 'selection' });
    callbacks.onDominant(); callbacks.onComplete(15);
    expect(state.playback.currentTrack?.id).toBe('selection');
    expect(state.playback.currentTime).toBe(0);
    actions.exitAutoMode();
  });
});

it('reconnects once when the station drops the socket, and leaves transport losses to the client', async () => {
  const store = await loadStore();
  store.initStore();
  store.connect.mockClear();
  // A lost network: Socket.IO's own backoff brings it back.
  store.fireSocketEvent('disconnect', 'transport close');
  expect(store.connect).not.toHaveBeenCalled();
  // The station dropped it — a lapsed credential, or the one a password
  // change replaced — and the client would never retry that by itself.
  store.fireSocketEvent('disconnect', 'io server disconnect');
  expect(store.connect).toHaveBeenCalledTimes(1);
  store.disposeStore();
});
