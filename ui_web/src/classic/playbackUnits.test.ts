import { describe, expect, it, vi } from 'vitest';
import { createQueueEntry, groupPlaybackUnits, shufflePlaybackUnits, type ContextTrack } from '../lib/playbackQueue';
import { buildClassicUnitTracks, formatClassicWorkLine, formatMovementTitle, splitMovementLabel } from './playback';
import type { ClassicRecording, ClassicResolution, ClassicWork } from './types';

const makeMovement = (unitId: string, pos: number, total = 4): ContextTrack => ({
  id: `${unitId}-m${pos}`,
  title: `Movement ${pos}`,
  artist: 'Kleiber',
  duration: 300,
  unitId,
  unitIndex: pos - 1,
  unitTotal: total,
  unitLabel: `Work ${unitId}`,
  attaccaNext: pos === 3,
});

describe('C1 atomic playback unit grouping and shuffling', () => {
  it('keeps movements of a work contiguous when grouping and shuffling units', () => {
    const sym5 = [1, 2, 3, 4].map((p) => makeMovement('u-sym5', p));
    const concerto = [1, 2, 3].map((p) => makeMovement('u-conc', p, 3));
    const single: ContextTrack = { id: 'encore', title: 'Encore', artist: 'Pianist', duration: 180 };
    const all = [...sym5, single, ...concerto];

    const grouped = groupPlaybackUnits(all);
    expect(grouped.map((g) => g.length)).toEqual([4, 1, 3]);

    // Deterministic RNG exercising Fisher-Yates across multiple calls.
    let step = 0;
    const mixed = shufflePlaybackUnits(all, () => {
      step += 1;
      return (step * 0.37) % 1;
    });
    expect(mixed).toHaveLength(all.length);
    const afterGroups = groupPlaybackUnits(mixed);
    expect(afterGroups.some((g) => g.length === 4 && g.every((m, idx) => m.id === `u-sym5-m${idx + 1}`))).toBe(true);
    expect(afterGroups.some((g) => g.length === 3 && g.every((m, idx) => m.id === `u-conc-m${idx + 1}`))).toBe(true);
  });
});

describe('C1 & C2 store actions: enqueueUnit, playUnitNext, removeUnit, moveInQueue, gapless stage & handover', () => {
  it('manages work units atomically and stages consecutive movements gaplessly', async () => {
    vi.resetModules();
    localStorage.clear();
    localStorage.setItem('device_id', 'classic-test-dev');

    let gaplessHandler: (() => void) | null = null;
    const setGapless = vi.fn((fn: (() => void) | null) => {
      gaplessHandler = fn;
      return () => {
        if (gaplessHandler === fn) gaplessHandler = null;
      };
    });
    const deckEvents = new Map<string, Array<(snapshot: Record<string, unknown>) => void>>();
    const stage = vi.fn();
    const clearStaged = vi.fn();
    const takeStaged = vi.fn().mockReturnValue(Promise.resolve());
    const load = vi.fn().mockReturnValue(Promise.resolve());
    const stop = vi.fn();

    vi.doMock('../lib/audio', () => ({
      audioService: {
        load,
        recover: vi.fn().mockReturnValue(Promise.resolve()),
        prime: vi.fn(),
        resume: vi.fn().mockReturnValue(Promise.resolve()),
        pause: vi.fn(),
        stop,
        seek: vi.fn(),
        bufferedEnd: vi.fn().mockReturnValue(0),
        setVolume: vi.fn(),
        getVolume: vi.fn().mockReturnValue(1),
        setMuted: vi.fn(),
        setLevels: vi.fn(),
        setLevelingEnabled: vi.fn(),
        levelingEnabled: vi.fn().mockReturnValue(true),
        unlockAudio: vi.fn(),
        graphReady: vi.fn().mockReturnValue(false),
        snapshot: vi.fn().mockReturnValue({ position: 0, duration: 300, playing: true, hasSource: true, readyState: 4, networkState: 1, mediaErrorCode: 0, bufferedEnd: 300, ended: false }),
        outputHealth: vi.fn().mockReturnValue('healthy'),
        stage,
        clearStaged,
        takeStaged,
        setGaplessBoundaryHandler: setGapless,
        mixPhase: vi.fn().mockReturnValue('idle'),
        mixIsDominant: vi.fn().mockReturnValue(false),
        cancelMix: vi.fn(),
        startMixNow: vi.fn(),
        armTransition: vi.fn(),
      },
      onProgramEvent: vi.fn((type: string, fn: (snap: Record<string, unknown>) => void) => {
        const list = deckEvents.get(type) ?? [];
        list.push(fn);
        deckEvents.set(type, list);
        return () => {};
      }),
      setProgramTransportReporter: vi.fn(),
      disposeAudio: vi.fn(),
    }));

    vi.doMock('../lib/socket', () => ({
      createSocket: () => ({
        connected: false,
        on: vi.fn(),
        off: vi.fn(),
        emit: vi.fn(),
        connect: vi.fn(),
        disconnect: vi.fn(),
      }),
    }));

    vi.doMock('../lib/api', () => ({
      api: {
        getDiscoverySettings: vi.fn().mockResolvedValue({ autoplay_enabled: true, volume_leveling: true }),
        getSaved: vi.fn().mockResolvedValue([]),
        getPlaybackState: vi.fn().mockResolvedValue(undefined),
        putPlaybackState: vi.fn().mockResolvedValue({ status: 'ok' }),
        registerDevice: vi.fn().mockResolvedValue({ status: 'ok' }),
        sendPlayTiming: vi.fn().mockResolvedValue(undefined),
        sendPlaybackTrace: vi.fn().mockResolvedValue({ id: '1', enabled: true }),
        emitDiscoveryEvent: vi.fn().mockResolvedValue(undefined),
        prefetchPreviews: vi.fn().mockResolvedValue({ preparation: {} }),
        previewStatuses: vi.fn().mockResolvedValue({ preparation: {} }),
        previewInterest: vi.fn().mockResolvedValue(undefined),
        requestLoudness: vi.fn().mockResolvedValue(undefined),
      },
    }));

    vi.doMock('../lib/session', () => ({
      user: () => ({ id: 'u1', username: 'u1', display_name: 'U1', role: 'admin', has_password: true }),
      isAdmin: () => true,
      refreshSession: vi.fn(),
      userKey: (k: string) => `u:u1:${k}`,
    }));

    const { actions, initStore, disposeStore, state } = await import('../stores');
    initStore({ skipLibrarySync: true, skipDiscoverWarmup: true, disableAutoplay: true });

    expect(state.playback.autoplayEnabled).toBe(false);

    const workA = [1, 2, 3].map((p) => makeMovement('workA', p, 3));
    const workB = [1, 2].map((p) => makeMovement('workB', p, 2));

    actions.playFrom(workA, 0, { context: { id: 'workA', kind: 'work', label: 'Work A' } });
    // Fire 'playing' so stageNext() stages workA movement 2 with { gapless: true }.
    for (const fn of deckEvents.get('playing') ?? []) {
      fn({ position: 0, duration: 300, playing: true, hasSource: true, readyState: 4, networkState: 1, mediaErrorCode: 0, bufferedEnd: 300, ended: false });
    }
    expect(stage).toHaveBeenCalledWith(expect.stringContaining('/stream/workA-m2'), expect.any(Number), { gapless: true });

    // Pre-EOF gapless handover advances cleanly to movement 2 using takeStaged.
    const fireGapless = gaplessHandler as (() => void) | null;
    expect(fireGapless).not.toBeNull();
    fireGapless?.();
    expect(state.playback.index).toBe(1);
    expect(takeStaged).toHaveBeenCalledWith(expect.stringContaining('/stream/workA-m2'), expect.any(Number));

    // Enqueue workB atomically; playUnitNext / moveInQueue cannot split workA!
    actions.enqueueUnit(workB);
    expect(state.playback.queue.map((e) => e.id)).toEqual([
      'workA-m1',
      'workA-m2',
      'workA-m3',
      'workB-m1',
      'workB-m2',
    ]);

    const workC = [1, 2].map((p) => makeMovement('workC', p, 2));
    actions.playUnitNext(workC);
    // Notice workA still owns active position 1 and its remaining movement (index 2) BEFORE workC!
    expect(state.playback.queue.map((e) => e.id)).toEqual([
      'workA-m1',
      'workA-m2',
      'workA-m3',
      'workC-m1',
      'workC-m2',
      'workB-m1',
      'workB-m2',
    ]);

    // Guard: moveInQueue refuses dropping workB-m2 between workC-m1 and workC-m2.
    actions.moveInQueue(6, 4);
    expect(state.playback.queue.map((e) => e.id)).toEqual([
      'workA-m1',
      'workA-m2',
      'workA-m3',
      'workC-m1',
      'workC-m2',
      'workB-m1',
      'workB-m2',
    ]);

    // Remove workC as a single unit
    actions.removeUnit('workC');
    expect(state.playback.queue.map((e) => e.id)).toEqual([
      'workA-m1',
      'workA-m2',
      'workA-m3',
      'workB-m1',
      'workB-m2',
    ]);

    disposeStore();
    vi.doUnmock('../lib/audio');
    vi.doUnmock('../lib/socket');
    vi.doUnmock('../lib/api');
    vi.doUnmock('../lib/session');
  });
});

describe('Classic work line deduplication & Roman movement formatting', () => {
  it('avoids repeating catalogue numbers when normalized work title already contains them', () => {
    expect(
      formatClassicWorkLine('Ludwig van Beethoven', 'Symphony No. 5 in C minor, Op. 67', 'Op. 67'),
    ).toBe('Ludwig van Beethoven · Symphony No. 5 in C minor, Op. 67');

    expect(
      formatClassicWorkLine('Ludwig van Beethoven', 'Symphonie Nr. 5 c-Moll op.67', 'Op. 67'),
    ).toBe('Ludwig van Beethoven · Symphonie Nr. 5 c-Moll op.67');

    expect(
      formatClassicWorkLine('Johann Sebastian Bach', 'Cello Suite No. 1 in G major', 'BWV 1007'),
    ).toBe('Johann Sebastian Bach · Cello Suite No. 1 in G major · BWV 1007');

    // Does not falsely match Op. 1 inside Op. 10
    expect(
      formatClassicWorkLine('Ludwig van Beethoven', 'Sonata No. 6 in F major, Op. 10 No. 2', 'Op. 1'),
    ).toBe('Ludwig van Beethoven · Sonata No. 6 in F major, Op. 10 No. 2 · Op. 1');
  });

  it('splits leading Roman and Arabic prefixes cleanly into index and title', () => {
    expect(splitMovementLabel('I. Allegro con brio', 1)).toEqual({ index: 'I', title: 'Allegro con brio' });
    expect(splitMovementLabel('IV. Allegro', 4)).toEqual({ index: 'IV', title: 'Allegro' });
    expect(splitMovementLabel('2. Allemande', 2)).toEqual({ index: '2', title: 'Allemande' });
    expect(splitMovementLabel('Prélude', 1)).toEqual({ index: '1', title: 'Prélude' });
    expect(splitMovementLabel('In C major', 3)).toEqual({ index: '3', title: 'In C major' });
  });

  it('does not prepend a numeric index when movement title already begins with a Roman numeral', () => {
    expect(formatMovementTitle('IV. Allegro', 4, 4)).toBe('IV. Allegro');
    expect(formatMovementTitle('I. Allegro con brio', 1, 4)).toBe('I. Allegro con brio');
    expect(formatMovementTitle('III Scherzo', 3, 4)).toBe('III Scherzo');
    expect(formatMovementTitle('1. Prélude', 1, 6)).toBe('1. Prélude');
    expect(formatMovementTitle('Prélude', 1, 6)).toBe('1. Prélude');
    expect(formatMovementTitle('Allemande', 2, 6)).toBe('2. Allemande');
  });

  it('builds Beethoven 5 playback unit tracks and queue rows without double numbering', async () => {
    const work: ClassicWork = {
      id: 'work:beethoven-symphony-5',
      composer_id: 'composer:beethoven',
      composer: {
        id: 'composer:beethoven',
        name: 'Ludwig van Beethoven',
        short_name: 'Beethoven',
        epoch: 'Classical',
      },
      title: 'Symphony No. 5 in C minor, Op. 67',
      display_title: 'Symphony No. 5 in C minor, Op. 67',
      catalogue_number: 'Op. 67',
      movements: [
        { position: 1, title: 'I. Allegro con brio', duration: 439 },
        { position: 4, title: 'IV. Allegro', duration: 660 },
      ],
    };
    const recording: ClassicRecording = {
      id: 'rec:kleiber-5',
      work_id: work.id,
      performers: [],
      performers_summary: 'Carlos Kleiber · VPO',
      completeness: 'complete',
    };
    const resolution: ClassicResolution = {
      recording_id: recording.id,
      work_id: work.id,
      status: 'playable',
      movements: [
        { position: 1, title: 'I. Allegro con brio', duration: 439, video_id: 'yt1', verified: true },
        { position: 4, title: 'IV. Allegro', duration: 660, video_id: 'yt4', verified: true },
      ],
    };

    const tracks = buildClassicUnitTracks(work, recording, resolution);
    expect(tracks.map((track) => track.movementLabel)).toEqual(['I. Allegro con brio', 'IV. Allegro']);

    const bachWork: ClassicWork = {
      id: 'work:bach-1007',
      composer_id: 'composer:bach',
      composer: {
        id: 'composer:bach',
        name: 'Johann Sebastian Bach',
        short_name: 'Bach',
        epoch: 'Baroque',
      },
      title: 'Cello Suite No. 1 in G major, BWV 1007',
      display_title: 'Cello Suite No. 1 in G major, BWV 1007',
      catalogue_number: 'BWV 1007',
      movements: [{ position: 1, title: 'I. Prélude', duration: 165 }],
    };
    const bachTracks = buildClassicUnitTracks(
      bachWork,
      { ...recording, id: 'rec:fournier-1007', work_id: bachWork.id, performers_summary: 'Pierre Fournier' },
      { recording_id: 'rec:fournier-1007', work_id: bachWork.id, status: 'playable', movements: [{ position: 1, title: 'I. Prélude', duration: 165, video_id: 'ytBach1', verified: true }] },
    );

    const { setState } = await import('../stores/core');
    const { classicPlayerExtensions } = await import('./classicPlayer');

    setState('playback', {
      queue: [...tracks, ...bachTracks].map((track, idx) =>
        createQueueEntry(track, 'context', 'work', undefined, idx),
      ),
      index: 0,
      currentTrack: tracks[0],
    });

    const sections = classicPlayerExtensions.buildQueueSections!();
    expect(sections.map((s) => s.label)).toEqual([
      'Beethoven — Symphony No. 5 in C minor, Op. 67',
      'Bach — Cello Suite No. 1 in G major, BWV 1007',
    ]);
    const currentWorkSection = sections[0];
    expect(currentWorkSection?.entries).toHaveLength(2);
    expect(currentWorkSection?.entries[1]).toMatchObject({
      title: 'IV. Allegro',
      artist: '11:00',
    });
    expect(currentWorkSection?.entries[1]?.position).toBeUndefined();
    expect(sections[1]?.cards).toBeUndefined();
    expect(sections[1]?.entries).toHaveLength(1);
    expect(sections[1]?.action?.label).toBe('Remove work');

    // Single-movement work with no upcoming works delegates to Soundsible's shared empty state.
    setState('playback', {
      queue: bachTracks.map((track, idx) => createQueueEntry(track, 'context', 'work', undefined, idx)),
      index: 0,
      currentTrack: bachTracks[0],
    });
    expect(classicPlayerExtensions.buildQueueSections!()).toEqual([]);
  });
});
