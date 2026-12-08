import { createSignal } from 'solid-js';
import type { ContextTrack, PlaybackContextDescriptor } from '../lib/playbackQueue';
import { toast } from '../lib/toast';
import { actions } from '../stores';
import { classicApi, type ClassicInterpretationsPayload } from './api';
import { ct } from './i18n';
import { workTitle } from './labels';
import type { ClassicPlaylist, ClassicRecording, ClassicResolution, ClassicWork } from './types';
import { buildClassicUnitTracks, isPlayableResolution } from './units';

/**
 * Classic's player commands. Everything that plays goes through here, so a
 * work, a recording, a playlist and a radio programme are played the same way:
 *
 * - a recording is resolved once per session (`resolutionFor`) and becomes one
 *   playback unit (`units.ts`);
 * - a work plays its best recording: the first one whose audio resolves,
 *   complete recordings before partial ones, never an excerpt unless it is all
 *   there is (`playWork`);
 * - a programme is a list of works: the first starts at once and the others
 *   join the queue as they resolve (`playProgramme`).
 */

export type UnitAction = 'play' | 'next' | 'queue';

const [resolutions, setResolutions] = createSignal<Record<string, ClassicResolution>>({});
const [pending, setPending] = createSignal<ReadonlySet<string>>(new Set());

/** True while the work or recording with this id is being found to play it. */
export function isPending(id: string): boolean {
  return pending().has(id);
}

async function whilePending<T>(id: string, run: () => Promise<T>): Promise<T> {
  setPending((prev) => new Set(prev).add(id));
  try {
    return await run();
  } finally {
    setPending((prev) => { const next = new Set(prev); next.delete(id); return next; });
  }
}
const interpretationRequests = new Map<string, Promise<ClassicInterpretationsPayload>>();

/** The resolution this session already has for a recording. */
export function knownResolution(recordingId: string): ClassicResolution | undefined {
  return resolutions()[recordingId];
}

export function rememberResolution(resolution: ClassicResolution): void {
  setResolutions((prev) => ({ ...prev, [resolution.recording_id]: resolution }));
}

/** Interpretations of a work, fetched once per session unless `refresh`. */
export function interpretationsFor(workId: string, refresh = false): Promise<ClassicInterpretationsPayload> {
  const cached = interpretationRequests.get(workId);
  if (cached && !refresh) return cached;
  const request = classicApi.interpretations(workId, refresh);
  interpretationRequests.set(workId, request);
  request.catch(() => interpretationRequests.delete(workId));
  return request;
}

export async function resolutionFor(work: ClassicWork, recording: ClassicRecording): Promise<ClassicResolution> {
  const known = knownResolution(recording.id);
  if (isPlayableResolution(known)) return known!;
  const resolution = await classicApi.resolveRecording(recording.id, { workId: work.id });
  rememberResolution(resolution);
  return resolution;
}

/** Recordings in the order a listener would want to try them. */
export function rankRecordings(recordings: readonly ClassicRecording[]): ClassicRecording[] {
  const rank = (rec: ClassicRecording) => {
    const status = knownResolution(rec.id)?.status ?? rec.audio_status?.status;
    const playable = status === 'resolved' || status === 'playable' ? 0 : status === 'unavailable' || status === 'unresolved' ? 2 : 1;
    const whole = rec.completeness === 'complete' ? 0 : rec.completeness === 'partial' ? 1 : 2;
    return playable * 10 + whole * 3 + (rec.is_compilation ? 1 : 0);
  };
  return recordings
    .map((rec, index) => ({ rec, index, score: rank(rec) }))
    .sort((a, b) => a.score - b.score || a.index - b.index)
    .map((item) => item.rec);
}

function workContext(work: ClassicWork, recording: ClassicRecording): PlaybackContextDescriptor {
  const composerName = work.composer?.short_name || work.composer?.name || '';
  const title = workTitle(work);
  return {
    id: `work:${work.id}:${recording.id}`,
    kind: 'work',
    label: composerName ? `${composerName} — ${title}` : title,
    cover: recording.cover ?? work.composer?.portrait_url ?? undefined,
    destination: `/work/${encodeURIComponent(work.id)}`,
  };
}

function recordHistory(work: ClassicWork, recording: ClassicRecording): void {
  void classicApi.recordHistory({
    work_id: work.id,
    recording_id: recording.id,
    title: workTitle(work),
    composer_name: work.composer?.name,
    performers_summary: recording.performers_summary,
    cover: recording.cover ?? work.composer?.portrait_url ?? null,
  }).catch(() => {});
}

const performed = new Map<string, { work: ClassicWork; recording: ClassicRecording }>();
const recordingLookups = new Map<string, Promise<{ work: ClassicWork; recording: ClassicRecording } | null>>();

/**
 * The work and recording behind a track in the player, for the commands the
 * player offers on it (keep it, add it to a playlist, open its pages). What
 * this session put in the player is known at once; a queue restored from an
 * earlier session asks the engine once per recording.
 */
export function playedRecording(
  recordingId: string,
  workId?: string,
): Promise<{ work: ClassicWork; recording: ClassicRecording } | null> {
  const known = performed.get(recordingId);
  if (known) return Promise.resolve(known);
  let lookup = recordingLookups.get(recordingId);
  if (!lookup) {
    lookup = classicApi.recording(recordingId, workId)
      .then(({ work, recording }) => {
        const found = { work, recording };
        performed.set(recordingId, found);
        return found;
      })
      .catch(() => { recordingLookups.delete(recordingId); return null; });
    recordingLookups.set(recordingId, lookup);
  }
  return lookup;
}

/** The work and recording behind a player track, when this session already knows them. */
export function knownPlayedRecording(recordingId: string): { work: ClassicWork; recording: ClassicRecording } | undefined {
  return performed.get(recordingId);
}

/** Puts a resolved recording into the player. Returns the tracks it queued. */
export function performResolved(
  work: ClassicWork,
  recording: ClassicRecording,
  resolution: ClassicResolution,
  action: UnitAction = 'play',
  startIndex = 0,
): ContextTrack[] {
  const unique = action === 'play' ? undefined : Date.now().toString(36);
  const tracks = buildClassicUnitTracks(work, recording, resolution, unique);
  if (tracks.length === 0) return [];
  performed.set(recording.id, { work, recording });
  if (action === 'play') {
    actions.playFrom(tracks, Math.max(0, Math.min(startIndex, tracks.length - 1)), {
      context: workContext(work, recording),
      preserveManual: false,
    });
    recordHistory(work, recording);
  } else if (action === 'next') {
    actions.playUnitNext(tracks);
  } else {
    actions.enqueueUnit(tracks);
  }
  return tracks;
}

/**
 * Resolves and performs one recording. Returns the resolution, which the
 * caller shows when it is not playable (the listener's choices, Q2).
 */
export async function performRecording(
  work: ClassicWork,
  recording: ClassicRecording,
  action: UnitAction = 'play',
  startIndex = 0,
): Promise<ClassicResolution | null> {
  return whilePending(recording.id, async () => {
    try {
      const resolution = await resolutionFor(work, recording);
      if (isPlayableResolution(resolution)) performResolved(work, recording, resolution, action, startIndex);
      else toast.info(ct('recording.needsChoiceToast'));
      return resolution;
    } catch {
      toast.error(ct('app.actionFailed'));
      return null;
    }
  });
}

async function firstPlayable(
  work: ClassicWork,
  preferred?: ClassicRecording | null,
): Promise<{ recording: ClassicRecording; resolution: ClassicResolution; work: ClassicWork } | null> {
  const payload = await interpretationsFor(work.id);
  const resolvedWork = payload.movements?.length ? { ...work, movements: payload.movements } : work;
  const candidates = rankRecordings(payload.recordings || []);
  const ordered = preferred ? [preferred, ...candidates.filter((r) => r.id !== preferred.id)] : candidates;
  for (const recording of ordered.slice(0, 4)) {
    try {
      const resolution = await resolutionFor(resolvedWork, recording);
      if (isPlayableResolution(resolution)) return { recording, resolution, work: resolvedWork };
    } catch {
      /* try the next recording */
    }
  }
  return null;
}


/** Plays (or queues) a work in its best playable recording. */
export async function playWork(
  work: ClassicWork,
  opts: { action?: UnitAction; startIndex?: number; recording?: ClassicRecording | null } = {},
): Promise<boolean> {
  return whilePending(work.id, async () => {
    try {
      const found = await firstPlayable(work, opts.recording);
      if (!found) {
        toast.info(ct('work.noPlayableRecording'));
        return false;
      }
      performResolved(found.work, found.recording, found.resolution, opts.action ?? 'play', opts.startIndex ?? 0);
      return true;
    } catch {
      toast.error(ct('app.actionFailed'));
      return false;
    }
  });
}

export interface ProgrammeItem {
  /** The work, or its id when the caller does not hold it yet. */
  work: ClassicWork | string;
  recording?: ClassicRecording | null;
}

let programmeToken = 0;

/**
 * Plays a list of works in order: the first playable one starts at once, the
 * rest join the queue one by one as their recordings resolve. Starting another
 * programme stops filling this one.
 */
export function playProgramme(
  items: readonly ProgrammeItem[],
  context: { id: string; label: string; kind?: 'classic_playlist' | 'classic_radio'; destination?: string },
): Promise<boolean> {
  const token = ++programmeToken;
  return whilePending(context.id, async () => {
    let started = false;
    for (const item of items) {
      if (token !== programmeToken) return started;
      let found: Awaited<ReturnType<typeof firstPlayable>> = null;
      try {
        const work = typeof item.work === 'string' ? await classicApi.work(item.work) : item.work;
        found = await firstPlayable(work, item.recording);
      } catch {
        found = null;
      }
      if (!found || token !== programmeToken) continue;
      const tracks = buildClassicUnitTracks(found.work, found.recording, found.resolution, started ? `${context.id}:${found.work.id}` : undefined);
      if (!started) {
        actions.playFrom(tracks, 0, {
          context: { id: context.id, kind: context.kind ?? 'classic_playlist', label: context.label, destination: context.destination },
          preserveManual: false,
        });
        recordHistory(found.work, found.recording);
        started = true;
        // The listener hears music now; the rest of the programme joins quietly.
        setPending((prev) => { const next = new Set(prev); next.delete(context.id); return next; });
      } else {
        actions.enqueueUnit(tracks, { quiet: true });
      }
    }
    if (!started) toast.info(ct('work.noPlayableRecording'));
    return started;
  });
}

/** A playlist, in its order, each work in the recording it was added with. */
export function playPlaylist(playlist: ClassicPlaylist, startAt = 0): Promise<boolean> {
  return playProgramme(
    playlist.items.slice(startAt).map((item) => ({ work: item.work ?? item.work_id, recording: item.recording ?? null })),
    { id: `classic-playlist:${playlist.id}`, label: playlist.name, destination: `/playlist/${encodeURIComponent(playlist.id)}` },
  );
}

export function radioId(seed: { composerId?: string; epoch?: string }): string {
  return `classic-radio:${seed.composerId || seed.epoch || 'all'}`;
}

/** Radio by composer or period: a shuffled programme of essential works. */
export function startClassicRadio(opts: { composerId?: string; epoch?: string; label: string }): Promise<boolean> {
  const id = radioId(opts);
  return whilePending(id, async () => {
    try {
      const program = await classicApi.radio({ composerId: opts.composerId, epoch: opts.epoch });
      return await playProgramme((program.works || []).map((work) => ({ work })), { id, label: opts.label, kind: 'classic_radio' });
    } catch {
      toast.error(ct('app.actionFailed'));
      return false;
    }
  });
}
