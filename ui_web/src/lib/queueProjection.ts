import type { Track } from '../types/music';
import {
  futureEntries,
  type PlaybackContextDescriptor,
  type PlaybackContextKind,
  type PlaybackQueueEntry,
} from './playbackQueue';
import { isAutoplayActive, type NormalSessionPolicy } from './queueProgram';

export const EXPANDING_COLLECTION_KINDS: ReadonlySet<PlaybackContextKind> = new Set([
  'album',
  'artist',
  'playlist',
  'favourites',
  'search',
]);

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

export type QueueCollective =
  | {
      readonly kind: 'requests';
      readonly id: 'manual';
      readonly entries: PlaybackQueueEntry[];
    }
  | {
      readonly kind: 'collection';
      readonly id: 'context';
      readonly context: PlaybackContextDescriptor;
      readonly remaining: number;
      readonly next: PlaybackQueueEntry;
      readonly entries: PlaybackQueueEntry[];
      readonly expands: boolean;
    }
  | {
      readonly kind: 'radio';
      readonly id: 'radio';
      readonly seed: Track;
      readonly entries: PlaybackQueueEntry[];
      readonly planning: boolean;
    }
  | {
      readonly kind: 'autoplay';
      readonly id: 'autoplay';
      readonly entries: PlaybackQueueEntry[];
      readonly planning: boolean;
    };

/**
 * Project the normal playback queue into its ordered, mutually consistent
 * collectives: explicit Requests, then either Radio or Collection + Autoplay.
 */
export function projectNormalQueue(input: {
  queue: readonly PlaybackQueueEntry[];
  index: number;
  repeat: 'off' | 'all' | 'one';
  policy: NormalSessionPolicy;
  autoplayEnabled: boolean;
  planning: boolean;
}): QueueCollective[] {
  const ahead = futureEntries(input.queue, input.index);
  const collectives: QueueCollective[] = [];

  const requests = ahead.filter((entry) => entry.queueLane === 'manual');
  if (requests.length > 0) {
    collectives.push({ kind: 'requests', id: 'manual', entries: requests });
  }

  // Radio is an active program source and excludes collections and end-of-queue Autoplay.
  if (input.policy.radio) {
    const radioEntries = ahead.filter((entry) => entry.queueLane === 'generated' && entry.queueSource === 'radio');
    collectives.push({
      kind: 'radio',
      id: 'radio',
      seed: input.policy.radio.seed,
      entries: radioEntries,
      planning: input.planning,
    });
    return collectives;
  }

  const context = contextContinuation(input.queue, input.index, input.repeat === 'all');
  if (context) {
    collectives.push({
      kind: 'collection',
      id: 'context',
      context: context.context,
      remaining: context.remaining,
      next: context.next,
      entries: ahead.filter((entry) => entry.queueLane === 'context'),
      expands: EXPANDING_COLLECTION_KINDS.has(context.context.kind),
    });
  }

  const autoplayEntries = ahead.filter((entry) => entry.queueLane === 'generated' && entry.queueSource === 'autoplay');
  const autoplayOn = isAutoplayActive(input.policy, input.autoplayEnabled);
  if (
    input.repeat === 'off'
    && input.policy.autoplay !== false
    && (autoplayEntries.length > 0 || (autoplayOn && input.planning))
  ) {
    collectives.push({
      kind: 'autoplay',
      id: 'autoplay',
      entries: autoplayEntries,
      planning: input.planning,
    });
  }

  return collectives;
}
