import { queueSections } from './programPolicy.generated';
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
  const requests = members('requests');
  const collection = contextContinuation(input.queue, input.index, input.repeat === 'all');
  const radio = input.continuation?.kind === 'fixed' ? input.continuation : null;
  const sections = queueSections({
    hasRequests: requests.length > 0,
    hasCollection: !!collection,
    hasRadio: !!radio,
    supportsAutoplay: true,
    isMusic: input.music,
    repeatOff: input.repeat === 'off',
  });

  return sections.flatMap<QueueCollective>((section) => {
    switch (section) {
      case 'requests':
        return [{ kind: section, entries: requests }];
      case 'collection':
        return collection ? [{
          kind: section,
          entries: members(section),
          context: collection.context,
          next: collection.next,
          expands: EXPANDING_COLLECTIONS.has(collection.context.kind),
        }] : [];
      case 'radio':
        return radio ? [{ kind: section, entries: members(section), seed: radio.seed, planning: input.planning }] : [];
      case 'autoplay': {
        // Pending suggestions also signal that Autoplay is on at a remote target.
        const entries = members(section);
        const on = continuationKind(input.continuation, input.autoplayEnabled) === 'follow' || entries.length > 0;
        const last = requests.at(-1) ?? input.queue[input.index];
        return [{
          kind: section, entries, on,
          after: collection ? collection.context.label : last?.title ?? '',
          planning: on && input.planning,
        }];
      }
    }
  });
}
