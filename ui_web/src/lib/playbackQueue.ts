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
  | 'auto_mode'
  | 'work'
  | 'classic_playlist'
  | 'classic_radio';

export type PlaybackContextKind =
  | 'library'
  | 'favourites'
  | 'playlist'
  | 'album'
  | 'artist'
  | 'search'
  | 'single'
  | 'podcast'
  | 'work'
  | 'classic_playlist'
  | 'classic_radio';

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
  queue: readonly PlaybackQueueEntry[],
  index: number,
  lane?: QueueLane,
): PlaybackQueueEntry[] {
  const upcoming = queue.slice(Math.max(0, index + 1));
  return lane ? upcoming.filter((entry) => entry.queueLane === lane) : upcoming;
}

/**
 * The NORMAL queue's sections, in play order: the listener's requests, the
 * collection they chose, then generated music from Radio or Autoplay. Every
 * entry belongs to exactly one, and DJ route entries to none. The queue view,
 * the store's removals and reordering all read membership from here.
 */
export type QueueCollectiveKind = 'requests' | 'collection' | 'radio' | 'autoplay';

export function collectiveOf(entry: PlaybackQueueEntry): QueueCollectiveKind | null {
  if (entry.queueLane === 'manual') return 'requests';
  if (entry.queueLane === 'context') return 'collection';
  return entry.queueSource === 'radio' || entry.queueSource === 'autoplay' ? entry.queueSource : null;
}

/** The queue without the upcoming entries of the given collectives. */
export function withoutUpcoming(
  queue: readonly PlaybackQueueEntry[],
  index: number,
  kinds: readonly QueueCollectiveKind[],
): PlaybackQueueEntry[] {
  return queue.filter((entry, position) => {
    const kind = collectiveOf(entry);
    return position <= index || kind === null || !kinds.includes(kind);
  });
}

export function manualInsertIndex(
  queue: readonly PlaybackQueueEntry[],
  currentIndex: number,
  position: 'next' | 'last',
): number {
  let at = Math.max(0, currentIndex + 1);
  // Keep multi-movement works contiguous: never insert inside the active unit.
  const anchorUnitId = currentIndex >= 0 ? queue[currentIndex]?.unitId : undefined;
  if (anchorUnitId) {
    while (at < queue.length && queue[at]?.unitId === anchorUnitId) at += 1;
  }
  if (position === 'next') return at;
  while (at < queue.length && queue[at].queueLane === 'manual') at += 1;
  const boundaryUnitId = at > 0 ? queue[at - 1]?.unitId : undefined;
  if (boundaryUnitId) {
    while (at < queue.length && queue[at]?.unitId === boundaryUnitId) at += 1;
  }
  return at;
}

export function contextSource(kind: PlaybackContextKind): QueueSource {
  return kind;
}

export function sameQueueSection(a: PlaybackQueueEntry, b: PlaybackQueueEntry): boolean {
  return a.queueLane === b.queueLane && collectiveOf(a) === collectiveOf(b);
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

/**
 * Group consecutive entries belonging to the same atomic playback unit (`unitId`, C1).
 * Entries without `unitId` form singleton groups.
 */
export function groupPlaybackUnits<T extends ContextTrack>(entries: readonly T[]): T[][] {
  const units: T[][] = [];
  let activeUnitId: string | undefined;
  let currentGroup: T[] = [];
  for (const entry of entries) {
    const uid = entry.unitId;
    if (uid && uid === activeUnitId && currentGroup.length > 0) {
      currentGroup.push(entry);
    } else {
      if (currentGroup.length > 0) units.push(currentGroup);
      activeUnitId = uid;
      currentGroup = [entry];
    }
  }
  if (currentGroup.length > 0) units.push(currentGroup);
  return units;
}

/**
 * Shuffle entries by playback unit (C1) so movements of one recording never separate.
 * Identical to `shuffled` when no entry carries `unitId`.
 */
export function shufflePlaybackUnits<T extends ContextTrack>(entries: readonly T[], rng?: () => number): T[] {
  const units = groupPlaybackUnits(entries);
  if (units.length <= 1) return entries.slice();
  return shuffled(units, rng).flat();
}
