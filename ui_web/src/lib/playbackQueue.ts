import type { Track } from '../types/music';
import { shuffled } from './shuffle';

export type QueueLane = 'manual' | 'context' | 'generated';
export type QueueSource =
  | 'play_next'
  | 'add_to_queue'
  | 'library'
  | 'favourites'
  | 'playlist'
  | 'album'
  | 'artist'
  | 'search'
  | 'single'
  | 'podcast'
  | 'autoplay'
  | 'radio'
  | 'auto_mode';

export type PlaybackContextKind =
  | 'library'
  | 'favourites'
  | 'playlist'
  | 'album'
  | 'artist'
  | 'search'
  | 'single'
  | 'podcast';

export interface PlaybackContextDescriptor {
  id: string;
  kind: PlaybackContextKind;
  label: string;
  /** Artwork for the card that stands in for this context in the queue. */
  cover?: string;
  /** The page this context was played from. Absent for a collection with no
   * page of its own — a set of search results — which the card names without
   * offering somewhere to go. */
  destination?: string;
}

/**
 * A catalog song a context holds before it has been matched to a video.
 *
 * Matching costs the engine a search, so a record played from Deezer cannot
 * match every song up front — and dropping the ones that were not matched yet
 * is how an album used to lose half its tracks. The context keeps the song in
 * its place instead, and the store matches it shortly before it is needed.
 */
export type PendingCatalogReference = import('./api').CatalogRecordingQuery & {
  catalogItemId: string;
};

/** A song a context can be built from: playable, or waiting to be matched. */
export type ContextTrack = Track & { pendingResolve?: PendingCatalogReference };

/**
 * One occurrence in the active play order.
 *
 * It deliberately extends Track so existing playback/rendering code can keep
 * reading `id`, `title`, `source`, etc. `queueId` identifies the occurrence:
 * the same song may legitimately be requested more than once.
 */
export interface PlaybackQueueEntry extends Track {
  queueId: string;
  queueLane: QueueLane;
  queueSource: QueueSource;
  queueContext?: PlaybackContextDescriptor;
  queueContextIndex?: number;
  /** Auto Mode owns placement, not musical identity. A song may independently
   * be present in the source tray and as one or more route occurrences. */
  autoRoute?: {
    kind: 'generated' | 'user' | 'bridge';
    directionRevision?: number;
    placement?: 'dj' | 'fixed';
    /** queueId of the user occurrence this bridge exists for. */
    ownerQueueId?: string;
    /**
     * Shared by the songs of one whole-collection request. A collection is
     * material for a session, not a set of separate requests: these leave with
     * the session when its source changes, where a song requested on its own
     * stays.
     */
    requestGroup?: string;
  };
  /** Set until this occurrence has been matched to something playable. Its
   * `id` is a placeholder meanwhile, never a stream. */
  pendingResolve?: PendingCatalogReference;
}

export function isPendingEntry(track: ContextTrack | null | undefined): boolean {
  return Boolean(track?.pendingResolve);
}

let occurrenceSequence = 0;

export function createQueueEntry(
  track: ContextTrack,
  lane: QueueLane,
  source: QueueSource,
  context?: PlaybackContextDescriptor,
  contextIndex?: number,
): PlaybackQueueEntry {
  occurrenceSequence += 1;
  return {
    ...track,
    queueId: `q-${Date.now().toString(36)}-${occurrenceSequence.toString(36)}`,
    queueLane: lane,
    queueSource: source,
    queueContext: context,
    queueContextIndex: contextIndex,
  };
}

export function defaultContext(tracks: { readonly length: number }): PlaybackContextDescriptor {
  return tracks.length === 1
    ? { id: 'single', kind: 'single', label: '' }
    : { id: 'selection', kind: 'search', label: '' };
}

export function futureEntries(
  queue: readonly PlaybackQueueEntry[] | undefined,
  index: number | undefined,
  lane?: QueueLane,
): PlaybackQueueEntry[] {
  const upcoming = (queue ?? []).slice(Math.max(0, (index ?? -1) + 1));
  return lane ? upcoming.filter((entry) => entry.queueLane === lane) : upcoming;
}

/**
 * Replace the active playback context while optionally keeping explicit user
 * requests immediately after the newly selected track.
 */
export function replaceWithCollection(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
  tracks: readonly ContextTrack[],
  startIndex: number,
  descriptor: PlaybackContextDescriptor,
  source: QueueSource = contextSource(descriptor.kind),
  preserveManual = true,
): PlaybackQueueEntry[] {
  const contextQueue = tracks.map((track, contextIndex) =>
    createQueueEntry(track, 'context', source, descriptor, contextIndex),
  );
  const requests = preserveManual ? futureEntries(queue, currentIndex, 'manual') : [];
  return [...contextQueue.slice(0, startIndex + 1), ...requests, ...contextQueue.slice(startIndex + 1)];
}

/**
 * Promote the current track to the active Radio program seed without
 * interrupting playback: clears any remaining collection and prior generated
 * entries while preserving pending manual requests.
 */
export function replaceWithRadioInPlace(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
  seed: Track,
): { queue: PlaybackQueueEntry[]; index: number } {
  const current = queue[currentIndex];
  if (!current) return { queue: queue.slice(), index: currentIndex };
  const requests = futureEntries(queue, currentIndex, 'manual');
  const root: PlaybackQueueEntry = {
    ...current,
    queueSource: 'radio',
    queueLane: 'context',
    queueContextIndex: 0,
    queueContext: { id: `radio:${seed.id}`, kind: 'single', label: seed.title },
  };
  return { queue: [root, ...requests], index: 0 };
}

export function removeCollectionEntries(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
): { queue: PlaybackQueueEntry[]; removedIds: Set<string> } {
  const removedIds = new Set(futureEntries(queue, currentIndex, 'context').map((entry) => entry.queueId));
  if (removedIds.size === 0) return { queue: queue.slice(), removedIds };
  return { queue: queue.filter((entry) => !removedIds.has(entry.queueId)), removedIds };
}

export function removeGeneratedEntries(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
  source?: 'autoplay' | 'radio',
): PlaybackQueueEntry[] {
  return queue.filter((entry, index) => {
    if (index <= currentIndex || entry.queueLane !== 'generated') return true;
    return source
      ? entry.queueSource !== source
      : entry.queueSource !== 'autoplay' && entry.queueSource !== 'radio';
  });
}

export function clearRequestEntries(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
): PlaybackQueueEntry[] {
  return queue.filter((entry, index) => index <= currentIndex || entry.queueLane !== 'manual');
}

export function shuffleCollectionEntries(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
  shuffleOn: boolean,
): PlaybackQueueEntry[] {
  const prefix = queue.slice(0, currentIndex + 1);
  const upcoming = futureEntries(queue, currentIndex);
  const manual = upcoming.filter((entry) => entry.queueLane === 'manual');
  const context = upcoming.filter((entry) => entry.queueLane === 'context');
  const generated = upcoming.filter((entry) => entry.queueLane === 'generated');
  const orderedContext = shuffleOn
    ? shuffled(context)
    : context.slice().sort((a, b) => (a.queueContextIndex ?? 0) - (b.queueContextIndex ?? 0));
  return [...prefix, ...manual, ...orderedContext, ...generated];
}

export function manualInsertIndex(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
  position: 'next' | 'last',
): number {
  if (position === 'next') return Math.max(0, currentIndex + 1);
  let at = Math.max(0, currentIndex + 1);
  while (at < queue.length && queue[at].queueLane === 'manual') at += 1;
  return at;
}

export function contextSource(kind: PlaybackContextKind): QueueSource {
  return kind;
}

export function sameQueueSection(a: PlaybackQueueEntry, b: PlaybackQueueEntry): boolean {
  if (a.queueLane !== b.queueLane) return false;
  if (a.queueLane !== 'generated') return true;
  return a.queueSource === b.queueSource;
}

/**
 * What the queue shows once the listener's own requests run out.
 *
 * The queue draws the context lane as a collection row. `remaining` counts
 * entries ahead of the current occurrence. Repeat-all also keeps the
 * collection available when it will start another pass.
 */
export interface ContextContinuation {
  context: PlaybackContextDescriptor;
  remaining: number;
  /** The next occurrence the context will play, for artwork and navigation. */
  next: PlaybackQueueEntry;
}

export function contextContinuation(
  queue: readonly PlaybackQueueEntry[],
  index: number,
  repeatAll: boolean,
): ContextContinuation | null {
  const ahead = futureEntries(queue, index, 'context');
  const next = ahead[0]
    ?? (repeatAll ? queue.find((entry, position) => position !== index && entry.queueLane === 'context') : undefined);
  if (!next?.queueContext) return null;
  return { context: next.queueContext, remaining: ahead.length, next };
}
