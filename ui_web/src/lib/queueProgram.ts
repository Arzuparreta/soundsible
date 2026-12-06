import type { Track } from '../types/music';
import {
  contextContinuation,
  futureEntries,
  type PlaybackContextDescriptor,
  type PlaybackContextKind,
  type PlaybackQueueEntry,
} from './playbackQueue';

export interface RadioProgram {
  readonly seed: Track;
}

export interface NormalSessionPolicy {
  readonly radio: RadioProgram | null;
  readonly autoplay: boolean | null;
}

export const DEFAULT_NORMAL_POLICY: NormalSessionPolicy = {
  radio: null,
  autoplay: null,
};

/**
 * Legacy wire values retained for `playbackSession` v1 interoperability across
 * older clients and handoff endpoints.
 */
export type WireContinuation =
  | { kind: 'off' | 'follow' }
  | { kind: 'fixed'; seed: Track };

export interface LegacyRadioWire {
  active: boolean;
  seedId: string | null;
  seed?: Track | null;
}

export const EXPANDING_COLLECTION_KINDS: ReadonlySet<PlaybackContextKind> = new Set([
  'album',
  'artist',
  'playlist',
  'favourites',
  'search',
]);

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

function boundedSeedTrack(track: Track): Track {
  const { id, title, artist, album, duration, source, item_id, youtube_id, discovery_youtube_id } = track;
  return {
    id,
    title,
    artist,
    ...(album !== undefined ? { album } : {}),
    ...(duration !== undefined ? { duration } : {}),
    ...(source !== undefined ? { source } : {}),
    ...(item_id !== undefined ? { item_id } : {}),
    ...(youtube_id !== undefined ? { youtube_id } : {}),
    ...(discovery_youtube_id !== undefined ? { discovery_youtube_id } : {}),
  };
}

export function createRadioProgram(track: Track): RadioProgram {
  return { seed: boundedSeedTrack(track) };
}

export function readRadioSeed(value: unknown): Track | null {
  if (!value || typeof value !== 'object') return null;
  const seed = value as Partial<Track> & { track_id?: string };
  if (
    typeof seed.id !== 'string'
    || !seed.id
    || seed.id.length > 512
    || typeof seed.title !== 'string'
    || typeof seed.artist !== 'string'
  ) {
    return null;
  }
  return boundedSeedTrack({
    id: seed.id,
    title: seed.title.slice(0, 512),
    artist: seed.artist.slice(0, 512),
    source: seed.source === 'preview' || (!seed.track_id && seed.youtube_id === seed.id) ? 'preview' : undefined,
    album: typeof seed.album === 'string' ? seed.album.slice(0, 512) : undefined,
    duration: typeof seed.duration === 'number' && Number.isFinite(seed.duration) ? seed.duration : undefined,
    item_id: typeof seed.item_id === 'string' ? seed.item_id.slice(0, 512) : undefined,
    youtube_id: typeof seed.youtube_id === 'string' ? seed.youtube_id.slice(0, 512) : undefined,
    discovery_youtube_id: typeof seed.discovery_youtube_id === 'string'
      ? seed.discovery_youtube_id.slice(0, 512)
      : undefined,
  });
}

export function isAutoplayActive(policy: NormalSessionPolicy, accountDefault: boolean): boolean {
  return policy.radio === null && (policy.autoplay ?? accountDefault);
}

export function policyToWireContinuation(policy: NormalSessionPolicy): WireContinuation | null {
  if (policy.radio) return { kind: 'fixed', seed: policy.radio.seed };
  if (policy.autoplay === true) return { kind: 'follow' };
  if (policy.autoplay === false) return { kind: 'off' };
  return null;
}

export function legacyRadioProjection(policy: NormalSessionPolicy): LegacyRadioWire {
  return policy.radio
    ? { active: true, seedId: policy.radio.seed.id, seed: policy.radio.seed }
    : { active: false, seedId: null };
}

export function policyFromWire(
  continuation: unknown,
  legacyRadio?: { active?: boolean; seedId?: string | null; seed?: unknown } | null,
  queue?: readonly Track[],
): NormalSessionPolicy {
  if (continuation && typeof continuation === 'object') {
    const { kind, seed } = continuation as { kind?: unknown; seed?: unknown };
    if (kind === 'off') return { radio: null, autoplay: false };
    if (kind === 'follow') return { radio: null, autoplay: true };
    if (kind === 'fixed') {
      const parsed = readRadioSeed(seed);
      if (parsed) return { radio: { seed: parsed }, autoplay: null };
    }
  }
  if (legacyRadio?.active) {
    const explicitSeed = readRadioSeed(legacyRadio.seed);
    if (explicitSeed) return { radio: { seed: explicitSeed }, autoplay: null };
    const id = legacyRadio.seedId;
    if (typeof id === 'string' && id && id.length <= 512) {
      const known = queue?.find((entry) => entry.id === id);
      return {
        radio: createRadioProgram(known ?? {
          id,
          title: '',
          artist: '',
          source: /^[\w-]{11}$/.test(id) ? 'preview' : undefined,
        }),
        autoplay: null,
      };
    }
  }
  return DEFAULT_NORMAL_POLICY;
}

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
