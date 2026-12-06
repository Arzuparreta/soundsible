import { describe, expect, it } from 'vitest';
import {
  buildPlaybackSession,
  readPlaybackSession,
  sessionPolicy,
  PLAYBACK_SESSION_VERSION,
  type PlaybackSessionInput,
} from './playbackSession';
import { createRadioProgram } from './queueProgram';
import type { AutoModeState } from './generatedQueue';
import type { PlaybackQueueEntry } from './playbackQueue';
import type { Track } from '../types/music';

function track(id: string): Track {
  return { id, title: id.toUpperCase(), artist: 'Artist', duration: 180 };
}

function entry(id: string, over: Partial<PlaybackQueueEntry> = {}): PlaybackQueueEntry {
  return {
    ...track(id),
    queueId: `q-${id}`,
    queueLane: 'generated',
    queueSource: 'auto_mode',
    ...over,
  };
}

const idleAuto: AutoModeState = {
  active: false,
  profile: 'balanced',
  sources: [],
  heard: [],
  avoidedIdentities: [],
  transition: { status: 'idle' },
  pendingDirection: false,
  repairing: false,
  phase: 'idle',
  activity: null,
  plan: {},
  staleSeams: [],
};

function input(over: Partial<PlaybackSessionInput> = {}): PlaybackSessionInput {
  return {
    queue: [entry('a'), entry('b'), entry('c')],
    index: 1,
    shuffle: false,
    repeat: 'off',

    auto: idleAuto,
    ...over,
  };
}

const autoSession = (over: Partial<AutoModeState> = {}): AutoModeState => ({
  ...idleAuto,
  active: true,
  profile: 'explore',
  sources: [{ id: 's1', label: 'Björk', tracks: [track('x')], activation: 1 }],
  heard: [track('a')],
  avoidedIdentities: ['music:youtube:zzz'],
  plan: {
    'q-b': { trackId: 'b', source: 'related', reasonKey: 'autoMode.reason.library', fromKey: 'a' },
  },
  staleSeams: ['q-c'],
  ...over,
});

describe('playback session snapshots', () => {
  it('carries a fixed reference outside the queue window and reads legacy stations', () => {
    const seed = { ...track('seed-outside-window'), source: 'preview' as const, discovery_youtube_id: 'aBcdef12345' };
    const snapshot = buildPlaybackSession(input({
      policy: { radio: createRadioProgram(seed), autoplay: null },
    }));
    expect(sessionPolicy(readPlaybackSession(snapshot))).toEqual({ radio: { seed }, autoplay: null });
    expect(snapshot?.radio).toMatchObject({ active: true, seedId: seed.id });
    const legacy = { ...buildPlaybackSession(input()), radio: { active: true, seedId: 'a' } };
    expect(sessionPolicy(readPlaybackSession(legacy))).toEqual({ radio: { seed: track('a') }, autoplay: null });
    const olderWindow = { ...legacy, radio: { active: true, seedId: 'anOldVideo1' } };
    expect(sessionPolicy(readPlaybackSession(olderWindow))).toMatchObject({
      radio: { seed: { id: 'anOldVideo1', source: 'preview' } },
      autoplay: null,
    });
    const stopped = { ...legacy, continuation: { kind: 'off' as const } };
    const readStopped = readPlaybackSession(stopped);
    expect(sessionPolicy(readStopped)).toEqual({ radio: null, autoplay: false });
    expect(readStopped?.radio).toEqual({ active: false, seedId: null });
  });

  it.each([true, false])('round trips a session with autoplay override %s', autoplay => {
    const snapshot = buildPlaybackSession(input({ policy: { radio: null, autoplay } }));
    expect(sessionPolicy(readPlaybackSession(snapshot))).toEqual({ radio: null, autoplay });
  });

  it('carries the queue, the place in it and the transport the session owns', () => {
    const snapshot = buildPlaybackSession(input({ shuffle: true, repeat: 'all' }))!;

    expect(snapshot.v).toBe(PLAYBACK_SESSION_VERSION);
    expect(snapshot.mode).toBe('now_playing');
    expect(snapshot.queue.map((item) => item.id)).toEqual(['a', 'b', 'c']);
    expect(snapshot.index).toBe(1);
    expect(snapshot.shuffle).toBe(true);
    expect(snapshot.repeat).toBe('all');
    expect(snapshot.auto).toBeNull();
  });

  it('has nothing to describe without a queue', () => {
    expect(buildPlaybackSession(input({ queue: [], index: -1 }))).toBeNull();
  });

  it('carries the whole Auto workspace when Auto is the one driving', () => {
    const auto = autoSession();
    const snapshot = buildPlaybackSession(input({ auto }))!;

    expect(snapshot.mode).toBe('auto');
    expect(snapshot.auto).toEqual({
      sourcePolicy: 'explicit',
      exploration: [],
      directionRevision: 0,
      profile: 'explore',
      sources: auto.sources,
      heard: auto.heard,
      avoidedIdentities: auto.avoidedIdentities,
      plan: auto.plan,
      staleSeams: ['q-c'],
    });
  });

  it('drops route entries about occurrences that did not travel', () => {
    const auto = autoSession({
      plan: {
        'q-b': { trackId: 'b', source: 'related', reasonKey: 'r', fromKey: 'a' },
        'q-gone': { trackId: 'gone', source: 'local', reasonKey: 'r', fromKey: 'b' },
      },
      staleSeams: ['q-c', 'q-gone'],
    });

    const snapshot = buildPlaybackSession(input({ auto }))!;

    expect(Object.keys(snapshot.auto!.plan)).toEqual(['q-b']);
    expect(snapshot.auto!.staleSeams).toEqual(['q-c']);
  });

  it('keeps a window around the current entry rather than a whole history', () => {
    const queue = Array.from({ length: 120 }, (_, i) => entry(`t${i}`));
    const snapshot = buildPlaybackSession(input({ queue, index: 100 }))!;

    // A few behind, the current one, and a runway deeper than the planner keeps.
    expect(snapshot.queue[0].id).toBe('t95');
    expect(snapshot.queue.at(-1)!.id).toBe('t119');
    expect(snapshot.queue[snapshot.index].id).toBe('t100');
  });

  it('keeps the direction most recently steered towards when the tray overflows', () => {
    const sources = Array.from({ length: 12 }, (_, i) => ({
      id: `s${i}`,
      label: `Source ${i}`,
      tracks: Array.from({ length: 40 }, (_, n) => track(`s${i}-t${n}`)),
      activation: i,
    }));

    const snapshot = buildPlaybackSession(input({ auto: autoSession({ sources }) }))!;

    expect(snapshot.auto!.sources).toHaveLength(6);
    expect(snapshot.auto!.sources[0].id).toBe('s11');
    expect(snapshot.auto!.sources[0].tracks).toHaveLength(15);
  });

  it('survives the round trip through the engine', () => {
    const snapshot = buildPlaybackSession(input({ auto: autoSession(), repeat: 'one' }))!;

    expect(readPlaybackSession(JSON.parse(JSON.stringify(snapshot)))).toEqual(snapshot);
  });

  it('refuses anything that is not a session it knows how to rebuild', () => {
    const snapshot = buildPlaybackSession(input())!;

    expect(readPlaybackSession(null)).toBeNull();
    expect(readPlaybackSession('resume me')).toBeNull();
    expect(readPlaybackSession({ ...snapshot, v: 99 })).toBeNull();
    expect(readPlaybackSession({ ...snapshot, queue: [] })).toBeNull();
    expect(readPlaybackSession({ ...snapshot, queue: [{ title: 'no id' }] })).toBeNull();
  });

  it('reads an out-of-range index as the head of what did arrive', () => {
    const snapshot = buildPlaybackSession(input())!;

    expect(readPlaybackSession({ ...snapshot, index: 9 })?.index).toBe(0);
    expect(readPlaybackSession({ ...snapshot, index: -3 })?.index).toBe(0);
  });

  it('is Now Playing when a snapshot claims Auto without a workspace', () => {
    const snapshot = buildPlaybackSession(input())!;

    const restored = readPlaybackSession({ ...snapshot, mode: 'auto', auto: null })!;

    expect(restored.mode).toBe('now_playing');
    expect(restored.auto).toBeNull();
  });

  it('repairs a workspace that arrived with unusable pieces', () => {
    const snapshot = buildPlaybackSession(input({ auto: autoSession() }))!;

    const restored = readPlaybackSession({
      ...snapshot,
      auto: {
        ...snapshot.auto,
        profile: 'wildcard',
        // An older client's DJ style and direction no longer exist.
        djProfile: 'freestyle',
        direction: { energy: 2 },
        sources: [{ id: 's-empty', label: 'Empty', tracks: [], activation: 1 }],
        heard: 'not a list',
        plan: { 'q-b': { fromKey: 'a' } },
        staleSeams: ['q-c', 'q-missing'],
      },
    })!;

    expect(restored.auto).toEqual({
      sourcePolicy: 'explicit',
      exploration: [],
      directionRevision: 0,
      profile: 'balanced',
      sources: [{ id: 'initial:b', label: 'B', tracks: [restored.queue[restored.index]], activation: 1 }],
      heard: [],
      avoidedIdentities: ['music:youtube:zzz'],
      plan: {},
      staleSeams: ['q-c'],
    });
  });
});

describe('session direction persistence', () => {
  it('restores the chosen direction without resurrecting heard requests as influences', () => {
    const chosen = { id: 'house', label: 'Oliver Heldens', tracks: [track('house')], activation: 1 };
    const snapshot = buildPlaybackSession(input({ auto: autoSession({
      sources: [chosen], heard: [track('rock'), track('requested-rock')],
    }) }))!;
    const restored = readPlaybackSession(JSON.parse(JSON.stringify(snapshot)))!;
    expect(restored.auto?.sourcePolicy).toBe('explicit');
    expect(restored.auto?.sources).toEqual([chosen]);
    expect(restored.auto?.heard.map((row) => row.id)).toEqual(['rock', 'requested-rock']);
  });
});

it('persists the direction and exploration without promoting legacy heard requests', () => {
  const snapshot = buildPlaybackSession(input({ auto: autoSession({ exploration: [track('automatic')], directionRevision: 7 }) }))!;
  const restored = readPlaybackSession(JSON.parse(JSON.stringify(snapshot)))!;
  expect(restored.auto?.exploration?.map((row) => row.id)).toEqual(['automatic']);
  expect(restored.auto?.directionRevision).toBe(7);
  const legacy = JSON.parse(JSON.stringify(snapshot));
  delete legacy.auto.exploration;
  delete legacy.auto.directionRevision;
  const migrated = readPlaybackSession(legacy)!;
  expect(migrated.auto?.exploration).toEqual([]);
  expect(migrated.auto?.heard).toEqual(snapshot.auto?.heard);
  expect(migrated.queue).toEqual(snapshot.queue);
});

describe('context continuation in a session', () => {
  it('carries the context card and the songs still waiting on a match, and reads older sessions alike', () => {
    const album = {
      id: 'album:record', kind: 'album' as const, label: 'Record',
      cover: '/cover/a', destination: '/album/Record?artist=Band&view=discover',
    };
    const queue = [
      entry('a', { queueLane: 'context', queueSource: 'album', queueContext: album, queueContextIndex: 0 }),
      entry('b', { queueLane: 'manual', queueSource: 'add_to_queue' }),
      entry('pending:c', {
        queueLane: 'context', queueSource: 'album', queueContext: album, queueContextIndex: 1,
        source: 'preview',
        pendingResolve: { catalogItemId: 'deezer:c', artist: 'Band', title: 'C' },
      }),
    ];
    const snapshot = buildPlaybackSession(input({ queue, index: 0 }))!;
    const restored = readPlaybackSession(JSON.parse(JSON.stringify(snapshot)))!;
    expect(restored.queue[2].queueContext).toEqual(album);
    expect(restored.queue[2].pendingResolve).toEqual({ catalogItemId: 'deezer:c', artist: 'Band', title: 'C' });
    expect(restored.index).toBe(0);

    // A session from before contexts had cards still reads: the card works its
    // page out from what the context does carry.
    const legacy = JSON.parse(JSON.stringify(snapshot));
    for (const row of legacy.queue) {
      if (row.queueContext) row.queueContext = { id: 'album:record', kind: 'album', label: 'Record' };
    }
    expect(readPlaybackSession(legacy)?.queue.map((row) => row.queueContext?.label))
      .toEqual(['Record', undefined, 'Record']);
  });
});

it('restores provider navigation and original channel without re-resolving the track', () => {
  const song = entry('43S_qfT6vpo', { artist: 'Extremoduro', artist_is_channel: false,
    deezer_artist_id: '4163', deezer_album_id: '89128', source_artist: 'Extremoduro (Oficial)' });
  const snapshot = buildPlaybackSession(input({ queue: [song], index: 0 }))!;
  const restored = readPlaybackSession(JSON.parse(JSON.stringify(snapshot)))!;
  expect(restored.queue[0]).toMatchObject(song);
});
