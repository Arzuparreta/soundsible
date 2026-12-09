import type { DiscoveryFeedReady } from './generated/eventsContract';

/** The `discovery_feed_ready` payload (`events.DiscoveryFeedReady`). */
export type DiscoveryFeedReadyEvent = DiscoveryFeedReady;

type DiscoveryFeedReadyListener = (data: DiscoveryFeedReadyEvent) => void;

const listeners = new Set<DiscoveryFeedReadyListener>();

/** Subscribe to server-pushed discovery feed completions across web and mobile runtimes. */
export function onDiscoveryFeedReady(handler: DiscoveryFeedReadyListener): () => void {
  listeners.add(handler);
  return () => {
    listeners.delete(handler);
  };
}

export function dispatchDiscoveryFeedReady(data: DiscoveryFeedReadyEvent = {}): void {
  for (const listener of [...listeners]) {
    listener(data);
  }
}
