import type { Track } from '../types/music';
import { continuationKind, type Continuation } from './continuation';
import {
  collectiveOf,
  contextContinuation,
  futureEntries,
  type PlaybackContextDescriptor,
  type PlaybackContextKind,
  type PlaybackQueueEntry,
  type QueueCollectiveKind,
} from './playbackQueue';

/** Collections whose card unfolds its upcoming songs in the queue, a page at
 * a time. The library — the listener's whole collection, a tap away in the
 * navigation — opens its page instead; a single song or episode has nothing
 * further to show. */
const EXPANDING_COLLECTIONS: ReadonlySet<PlaybackContextKind> = new Set(['album', 'artist', 'playlist', 'favourites', 'search']);

export type QueueCollective =
  | { readonly kind: 'requests'; readonly entries: PlaybackQueueEntry[] }
  | {
      readonly kind: 'collection';
      readonly entries: PlaybackQueueEntry[];
      readonly context: PlaybackContextDescriptor;
      /** The next occurrence the collection plays, for artwork and navigation. */
      readonly next: PlaybackQueueEntry;
      readonly expands: boolean;
    }
  | { readonly kind: 'radio'; readonly entries: PlaybackQueueEntry[]; readonly seed: Track; readonly planning: boolean }
  | {
      /** The end of the queue: what happens after the last requested or
       * collection song. Present whenever Autoplay could apply, on or off. */
      readonly kind: 'autoplay';
      readonly entries: PlaybackQueueEntry[];
      readonly on: boolean;
      /** What Autoplay follows: the collection's name, else the last song before it. */
      readonly after: string;
      readonly planning: boolean;
    };

/**
 * The NORMAL queue as the listener reads it, top to bottom in play order:
 * requests, then the collection, then the end of the queue — Radio, or
 * Autoplay on or off. Radio replaced the collection when it started, so the
 * two never appear together.
 */
export function projectNormalQueue(input: {
  queue: readonly PlaybackQueueEntry[];
  index: number;
  repeat: 'off' | 'all' | 'one';
  continuation: Continuation | null;
  autoplayEnabled: boolean;
  planning: boolean;
  /** Autoplay never follows a podcast. */
  music: boolean;
}): QueueCollective[] {
  const ahead = futureEntries(input.queue, input.index);
  const members = (kind: QueueCollectiveKind) => ahead.filter((entry) => collectiveOf(entry) === kind);
  const collectives: QueueCollective[] = [];

  const requests = members('requests');
  if (requests.length > 0) collectives.push({ kind: 'requests', entries: requests });

  const collection = contextContinuation(input.queue, input.index, input.repeat === 'all');
  if (collection) {
    collectives.push({
      kind: 'collection',
      entries: members('collection'),
      context: collection.context,
      next: collection.next,
      expands: EXPANDING_COLLECTIONS.has(collection.context.kind),
    });
  }

  const kind = continuationKind(input.continuation, input.autoplayEnabled);
  if (input.continuation?.kind === 'fixed') {
    collectives.push({ kind: 'radio', entries: members('radio'), seed: input.continuation.seed, planning: input.planning });
  } else if (input.music && input.repeat === 'off') {
    // A remote target's songs say Autoplay is on there even when its
    // account default, which this device cannot read, is what turned it on.
    const entries = members('autoplay');
    const on = kind === 'follow' || entries.length > 0;
    const last = requests.at(-1) ?? input.queue[input.index];
    collectives.push({
      kind: 'autoplay',
      entries,
      on,
      after: collection ? collection.context.label : last?.title ?? '',
      planning: on && input.planning,
    });
  }
  return collectives;
}
