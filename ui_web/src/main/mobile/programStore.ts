import { batch, createEffect, createMemo, createSignal, type Accessor } from 'solid-js';
import { reconcile } from 'solid-js/store';
import { randomId } from '../../lib/randomId';
import { readContinuation } from '../../lib/continuation';
import { vibrate } from '../../lib/haptics';
import { isPodcastTrack, podcastEpisodeToTrack } from '../../lib/track';
import { mixedProgram, programTrack, queueTrack } from '../lib/program/tracks';
import type { ProgramCommand, ProgramContext, ProgramState } from '../lib/program/runtime';
import { defaultContext, type PlaybackContextDescriptor, type PlaybackQueueEntry } from '../../lib/playbackQueue';
import { setNowPlayingOpen, setState, state, type PlaybackPhase } from '../../stores/core';
import type { PlayerActions } from '../../stores/contracts';
import type { Track } from '../../types/music';

function phase(program: ProgramState): PlaybackPhase {
  if (program.error) return 'failed';
  if (!program.items[program.index]) return 'idle';
  if (program.playing) return 'playing';
  if (program.state === 2 || program.preview?.retryPending) return 'buffering';
  return 'paused';
}

function nativeContext(context?: PlaybackContextDescriptor): ProgramContext | undefined {
  if (context?.kind === 'album' || context?.kind === 'artist' || context?.kind === 'playlist') {
    return { kind: context.kind, id: context.id };
  }
}

export function createNativeProgramStore(options: {
  program: Accessor<ProgramState | null>;
  execute(command: ProgramCommand): Promise<void>;
  available(tracks: Track[], index: number): { tracks: Track[]; index: number };
}) {
  const program = options.program;
  const localTracks = createMemo(() => new Map(state.library.map(track => [track.id, track])));
  const [context, setContext] = createSignal<{ token?: string; descriptor?: PlaybackContextDescriptor }>();
  let requestSequence = 0;
  let autoSession = 0;
  let activity = 0;
  let queueShape = '';
  let lastQueueKey = '';
  let lastLocalMap: Map<string, Track> | undefined;
  let lastContextDescriptor: PlaybackContextDescriptor | undefined;
  let lastItems: ProgramState['items'] = [];
  let lastIndex = -1;
  let lastDurationMs = 0;
  let lastDjActive = false;
  let lastCurrentId = '';
  let lastCurrentTitle = '';
  let lastCurrentArtist = '';
  let lastDjSourcesKey = '';
  let autoTransitionToken = 0;
  let pendingAuto: { active: boolean; token: number } | null = null;

  const mapDjPhase = (dj: ProgramState['dj']) => {
    const active = Boolean(dj?.active || dj?.phase === 'planning' || dj?.phase === 'warming');
    const phase = dj?.phase === 'planning' || dj?.phase === 'warming'
      ? dj.phase
      : dj?.phase === 'exhausted' || dj?.phase === 'unavailable'
        ? 'exhausted'
        : dj?.phase === 'error' || dj?.phase === 'degraded'
          ? 'degraded'
          : active ? 'ready' : 'idle';
    return { active, phase } as const;
  };

  createEffect(() => {
    const current = program();
    if (!current) {
      pendingAuto = null;
      setState('playback', {
        phase: 'idle', isPlaying: false, isLoading: false, loadError: false,
        currentTrack: null, queue: [], index: -1, currentTime: 0, duration: 0,
        continuation: null, continuationPlanning: false,
      });
      setState('autoMode', { active: false, phase: 'idle', transition: { status: 'idle' } });
      queueShape = '';
      lastQueueKey = '';
      lastLocalMap = undefined;
      lastContextDescriptor = undefined;
      lastItems = [];
      lastIndex = -1;
      lastDurationMs = 0;
      lastDjActive = false;
      lastCurrentId = '';
      lastCurrentTitle = '';
      lastCurrentArtist = '';
      lastDjSourcesKey = '';
      return;
    }
    const value = phase(current);
    const heldContext = context();
    const localMap = localTracks();
    const djActive = Boolean(current.dj?.active);
    const currentId = current.id ?? '';
    const currentTitle = current.title ?? '';
    const currentArtist = current.artist ?? '';
    const queueKey = `${current.generation}|${current.queueToken}|${current.programToken ?? ''}`;
    const queueUnchanged =
      queueKey === lastQueueKey &&
      localMap === lastLocalMap &&
      heldContext?.descriptor === lastContextDescriptor &&
      djActive === lastDjActive &&
      current.index === lastIndex &&
      current.durationMs === lastDurationMs &&
      currentId === lastCurrentId &&
      currentTitle === lastCurrentTitle &&
      currentArtist === lastCurrentArtist &&
      current.items.length === lastItems.length &&
      current.items.every((item, idx) => {
        const prev = lastItems[idx];
        return item.key === prev.key && item.id === prev.id && item.source === prev.source &&
          item.title === prev.title && item.artist === prev.artist && item.album === prev.album &&
          item.cover === prev.cover && item.lane === prev.lane && item.routeOwnerKey === prev.routeOwnerKey &&
          item.generatedSource === prev.generatedSource && item.duration === prev.duration &&
          item.pendingResolve?.catalogItemId === prev.pendingResolve?.catalogItemId;
      });
    batch(() => {
      setState('playback', {
        phase: value, isPlaying: current.playing, loadError: value === 'failed',
        isLoading: value === 'loading' || value === 'buffering',
        currentTime: current.positionMs / 1000, duration: current.durationMs / 1000,
        previewPreparation: current.preview?.preparation ?? null,
        index: current.items[current.index] ? current.index : -1,
        volume: current.volume ?? 1, muted: current.muted ?? false,
        shuffle: current.shuffle, repeat: current.repeat === 2 ? 'all' : current.repeat === 1 ? 'one' : 'off',
        continuation: readContinuation(current.continuation),
        autoplayEnabled: current.autoplay?.enabled ?? state.playback.autoplayEnabled,
        continuationPlanning: current.radio?.phase === 'planning' || current.autoplay?.phase === 'planning',
        volumeLeveling: current.leveling?.enabled ?? state.playback.volumeLeveling,
        djMixing: current.mixing?.enabled ?? state.playback.djMixing,
      });
      if (!queueUnchanged) {
        lastQueueKey = queueKey;
        lastLocalMap = localMap;
        lastContextDescriptor = heldContext?.descriptor;
        lastItems = current.items;
        lastIndex = current.index;
        lastDurationMs = current.durationMs;
        lastDjActive = djActive;
        lastCurrentId = currentId;
        lastCurrentTitle = currentTitle;
        lastCurrentArtist = currentArtist;
        const laneOf = (item: ProgramState['items'][number]) => item.lane ?? (item.generated ? 'generated' : 'context');
        // A programme started elsewhere (the notification, Android Auto, another
        // device, a previous run) still continues a context, as on the web.
        const descriptor = (heldContext?.token === current.programToken ? heldContext?.descriptor : undefined)
          ?? defaultContext(current.items.filter(item => laneOf(item) === 'context'));
        const queue: PlaybackQueueEntry[] = current.items.map((item, index) => {
          const held = item.source === 'local' ? localMap.get(item.id) : undefined;
          const lane = laneOf(item);
          const base = queueTrack(item, held);
          const liveLabels = index === current.index && (!held || held.source === 'preview')
            ? {
                ...(currentTitle && !base.title ? { title: currentTitle } : {}),
                ...(currentArtist && !base.artist ? { artist: currentArtist } : {}),
              }
            : {};
          return {
            ...base,
            ...liveLabels,
            // A stream learns its length only once Media3 opens it; lyrics and the
            // seek bar need it as the web's catalogue rows carry it.
            ...(index === current.index && !(held?.duration ?? item.duration) && current.durationMs > 0 ? { duration: current.durationMs / 1000 } : {}),
            // The native queue does not keep how a stream was matched, so its timed
            // lyrics are not trusted to line up: the engine answers with the words.
            ...(item.source === 'preview' && !held ? { playback_source_kind: 'unverified' as const } : {}),
            queueId: item.key, queueLane: lane,
            queueSource: lane === 'generated' ? item.generatedSource ?? 'auto_mode' : lane === 'manual' ? 'add_to_queue' : descriptor.kind,
            queueContext: lane === 'context' ? descriptor : undefined,
            queueContextIndex: lane === 'context' ? index : undefined,
            autoRoute: djActive ? {
              kind: item.routeOwnerKey ? 'bridge' : lane === 'manual' ? 'user' : 'generated',
              ownerQueueId: item.routeOwnerKey ?? undefined,
            } : undefined,
          };
        });
        setState('playback', 'queue', reconcile(queue, { key: 'queueId' }));
        // reconcile edits the array in place; the player's queue views compare
        // its reference, as the web always stores a new array when entries change.
        const shape = queue.map(entry => `${entry.queueId}:${entry.queueLane}`).join('|');
        if (shape !== queueShape) { queueShape = shape; setState('playback', 'queue', [...state.playback.queue]); }
        const activeEntry = queue[current.index];
        setState('playback', 'currentTrack', reconcile(activeEntry ? { ...activeEntry } : null));
      }
      const dj = current.dj;
      const mapped = mapDjPhase(dj);
      if (pendingAuto && mapped.active === pendingAuto.active) {
        pendingAuto = null;
      }
      if (!pendingAuto) {
        setState('autoMode', {
          active: mapped.active,
          phase: mapped.phase,
          repairing: dj?.editOutcome === 'working',
        });
      }
      const sources = dj?.sources ?? [];
      const djSourcesKey = sources.length ? JSON.stringify(sources) : '';
      if (djSourcesKey !== lastDjSourcesKey) {
        lastDjSourcesKey = djSourcesKey;
        setState('autoMode', 'sources', reconcile(sources));
      }
      // The service has loaded the next song's blend: nothing goes in front of
      // it, and the route marks it as cued, as the web does for its armed mix.
      const cued = mapped.active && (dj?.editableFrom ?? 0) > current.index + 1 ? current.items[current.index + 1] : undefined;
      setState('autoMode', 'transition', cued ? { status: 'armed', nextTrackId: cued.key } : { status: 'idle' });
    });
  });

  const send = async (command: ProgramCommand): Promise<boolean> => {
    try { await options.execute(command); return true; }
    catch { return false; }
  };
  const run = (command: ProgramCommand) => { void send(command); };
  function entry(action: 'select' | 'remove' | 'retry', index: number) {
    const current = program();
    const item = current?.items[index];
    if (current && item) run({ action, index, key: item.key, queueToken: current.queueToken });
  }
  function indexOf(key: string) { return program()?.items.findIndex(item => item.key === key) ?? -1; }
  function replace(tracks: Track[], index: number, descriptor?: PlaybackContextDescriptor, shuffle?: boolean, positionSec?: number, similar?: boolean) {
    const available = options.available(tracks, index);
    const queue = mixedProgram(available.tracks, available.index);
    if (queue.index < 0) return Promise.resolve(false);
    const sequence = ++requestSequence;
    return send({ action: 'queue', tracks: queue.tracks, index: queue.index, context: nativeContext(descriptor),
      shuffle, positionMs: positionSec === undefined ? undefined : Math.round(positionSec * 1000),
      ...(similar && { similar }),
    }).then(accepted => {
      if (accepted && sequence === requestSequence) {
        setContext({ descriptor, token: program()?.programToken });
      }
      return accepted;
    });
  }
  async function startRadio(seed: Track) {
    const current = program();
    const item = current?.items[current.index];
    if (current && item?.id === seed.id && item.source === programTrack(seed)?.source && !current.dj?.active) {
      await send({ action: 'radio', enabled: true, profile: 'balanced', queueToken: current.queueToken, key: item.key, similar: true });
      return;
    }
    await replace([seed], 0, undefined, undefined, undefined, true);
  }
  function reconcileAutoTransition(token: number, accepted: boolean) {
    if (pendingAuto?.token !== token) return;
    if (!accepted) {
      pendingAuto = null;
      const latest = program();
      const mapped = mapDjPhase(latest?.dj);
      setState('autoMode', {
        active: mapped.active,
        phase: mapped.phase,
        repairing: latest?.dj?.editOutcome === 'working',
      });
      return;
    }
    const mapped = mapDjPhase(program()?.dj);
    if (mapped.active === pendingAuto.active) pendingAuto = null;
  }
  function beginAutoTransition(active: boolean, phase: 'planning' | 'idle'): number {
    const token = ++autoTransitionToken;
    pendingAuto = { active, token };
    setState('autoMode', {
      active,
      phase,
      repairing: false,
      transition: { status: 'idle' },
    });
    return token;
  }
  function startDj(tracks: Track[], label: string) {
    const current = program();
    const requested = tracks.filter(track => !isPodcastTrack(track)).map(programTrack).filter(track => track !== null);
    if (!current?.ready || !requested.length) return Promise.resolve(false);
    const token = beginAutoTransition(true, 'planning');
    return send({ action: 'djSelection', tracks: requested, label, queueToken: current.queueToken, programToken: current.programToken })
      .then(accepted => { reconcileAutoTransition(token, accepted); return accepted; });
  }
  function settings(sources: NonNullable<NonNullable<ProgramState['dj']>['sources']>, resetRequestGroups = false) {
    const current = program();
    return current?.programToken ? send({ action: 'djSettings', programToken: current.programToken, sources, resetRequestGroups }) : Promise.resolve(false);
  }
  function source(tracks: Track[], label: string) {
    const previous = program()?.dj?.sources ?? [];
    return { id: randomId(), label, tracks, activation: Math.max(0, ...previous.map(item => item.activation)) + 1 };
  }
  function repair() {
    const current = program();
    if (current?.programToken) return send({ action: 'djRepair', queueToken: current.queueToken, programToken: current.programToken });
    return Promise.resolve(false);
  }
  async function place(tracks: Track[], beforeKey?: string) {
    const current = program();
    const requested = tracks.filter(track => !isPodcastTrack(track)).map(programTrack).filter(track => track !== null);
    if (current?.programToken && requested.length) await send({ action: 'djRequest', queueToken: current.queueToken, programToken: current.programToken, tracks: requested, beforeKey });
  }
  function move(index: number, toIndex: number) {
    const current = program();
    const item = current?.items[index];
    if (current && item && toIndex >= 0 && toIndex < current.items.length && index !== toIndex) {
      run({ action: 'move', index, toIndex, key: item.key, queueToken: current.queueToken });
    }
  }
  function add(track: Track, next: boolean) {
    const current = program();
    const item = programTrack(track);
    if (!current || !item) return;
    if (current.dj?.active) { void place([track], next ? current.items[current.index + 1]?.key : undefined); return; }
    if (next) run({ action: 'insertAfter', tracks: [item], queueToken: current.queueToken,
      index: current.index, key: current.items[current.index]?.key ?? '' });
    else run({ action: 'append', tracks: [item], queueToken: current.queueToken });
  }
  function stop() {
    const current = program();
    if (current?.items.length) run({ action: 'stop', queueToken: current.queueToken, programToken: current.programToken });
  }
  function seek(position: number) { run({ action: 'seek', positionMs: Math.max(0, Math.round(position * 1000)) }); }
  const controller = {
    playFrom(tracks, index, opts) {
      void replace(tracks, index, opts?.context, opts?.shuffled, opts?.positionSec);
    },
    playTrack: track => { void replace([track], 0); },
    playNow: track => { void replace([track], 0); },
    playShuffled: (tracks, descriptor) => { void replace(tracks, Math.floor(Math.random() * tracks.length), descriptor, true); },
    async playEpisode(ep, title, feedId, image) { await replace([podcastEpisodeToTrack(ep, title, feedId, image)], 0); },
    // Transport presses pulse as they do on the web.
    togglePlay() {
      const current = program();
      if (!current) return;
      vibrate();
      if (current.error) entry('retry', current.index);
      else run({ action: current.playWhenReady ? 'pause' : 'play' });
    },
    pausePlayback: () => { vibrate(); run({ action: 'pause' }); },
    resumePlayback: () => { vibrate(); run({ action: 'play' }); },
    dismissPlayback: () => { stop(); setNowPlayingOpen(false); },
    clearQueue: stop,
    retryCurrent: () => entry('retry', program()?.index ?? -1),
    next: () => run({ action: 'next' }),
    prev: () => run({ action: 'previous' }),
    seek,
    seekBy: delta => seek((program()?.positionMs ?? 0) / 1000 + delta),
    jumpTo: index => entry('select', index),
    playQueueEntry: key => entry('select', indexOf(key)),
    removeFromQueue: index => entry('remove', index),
    removeQueueEntry: key => entry('remove', indexOf(key)),
    moveInQueue: move,
    enqueue: track => add(track, false),
    playNext: track => add(track, true),
    clearManualQueue() {
      const current = program();
      if (current) run({ action: 'clearManual', queueToken: current.queueToken });
    },
    removeContext() {
      const current = program();
      if (current) run({ action: 'clearContext', queueToken: current.queueToken });
    },
    startRadio,
    stopRadio() {
      const current = program();
      if (current) run({ action: 'radio', enabled: false, profile: current.radio?.profile ?? 'balanced', queueToken: current.queueToken });
    },
    setContinuation(selection) {
      const current = program();
      if (current?.programToken) run({ action: 'continuation', programToken: current.programToken, ...selection });
    },
    toggleShuffle: () => run({ action: 'shuffle', enabled: !program()?.shuffle }),
    cycleRepeat: () => run({ action: 'repeat', mode: program()?.repeat === 0 ? 2 : program()?.repeat === 2 ? 1 : 0 }),
    setVolume: level => run({ action: 'volume', level }),
    toggleMute: () => run({ action: 'mute', on: !program()?.muted }),
    enterAutoMode(opts?: { source: Track; deferPlanning: boolean }) {
      if (opts?.source) {
        if (!isPodcastTrack(opts.source) && !opts.deferPlanning) void startDj([opts.source], opts.source.title);
        return;
      }
      const current = program();
      if (!current) return;
      const currentTrack = current.items[current.index];
      if (currentTrack?.mediaKind === 'podcast_episode') return;
      const key = currentTrack?.key;
      const token = beginAutoTransition(true, key ? 'planning' : 'idle');
      void send({ action: 'dj', fromCurrent: Boolean(key), queueToken: current.queueToken, key })
        .then(accepted => reconcileAutoTransition(token, accepted));
    },
    exitAutoMode() {
      const token = beginAutoTransition(false, 'idle');
      void send({ action: 'djStop' }).then(accepted => reconcileAutoTransition(token, accepted));
    },
    startDjSelection(tracks, label) { void startDj(tracks, label); return Boolean(program()?.ready && tracks.length); },
    startDjFromTrack: track => startDj([track], track.title),
    changeAutoSession: (tracks, label) => settings([source(tracks, label)], true),
    addAutoSource(tracks, label) { void settings([...(program()?.dj?.sources ?? []), source(tracks, label)]); },
    useAutoTrackAsSource(track) { void settings([...(program()?.dj?.sources ?? []), source([track], track.title)]); },
    removeAutoSource(id) { void settings(program()?.dj?.sources?.filter(item => item.id !== id) ?? []); },
    beginAutoSessionChange: () => ++autoSession,
    autoSessionToken: () => autoSession,
    retryAutoRoute: () => { void repair(); },
    repairAutoRoute: async () => { await repair(); },
    reportAutoActivity: (key, status, values) => setState('autoMode', 'activity', { id: ++activity, key, status, values }),
    autoSkip: async () => { await send({ action: 'next' }); },
    removeAutoRouteOccurrence: key => entry('remove', indexOf(key)),
    avoidAutoTrackForSession: key => entry('remove', indexOf(key)),
    placeAutoTracks: place,
    placeAutoTrack: (track, before) => place([track], before),
    promoteInAutoRoute: key => move(indexOf(key), (program()?.index ?? -1) + 1),
    moveAutoRoute(key, before) {
      const current = program();
      if (!current) return;
      const from = indexOf(key);
      const target = before ? indexOf(before) : current.items.length;
      move(from, target > from ? target - 1 : target);
    },
  } satisfies Partial<PlayerActions>;
  return controller;
}
