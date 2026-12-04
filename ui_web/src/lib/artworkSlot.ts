import { createContext, createEffect, createSignal, onCleanup, untrack, useContext, type Accessor } from 'solid-js';
import { isPaintedSource } from './artworkHints';

/**
 * The width of the artwork slot, when the surrounding collection already
 * knows it. A bounded grid reads its column width once per resize; without
 * this every card's image would measure its own slot when it mounts, which is
 * a forced layout per card while the grid scrolls.
 */
export const ArtworkWidthContext = createContext<Accessor<number>>();

export type ArtworkLoadPriority = 'visible' | 'ahead' | 'offscreen';

export interface ArtworkLoadSlot {
  priority: Accessor<ArtworkLoadPriority>;
  fast: Accessor<boolean>;
  enqueue(priority: 'visible' | 'ahead', start: (finish?: () => void) => void): () => void;
}

export const ArtworkLoadContext = createContext<ArtworkLoadSlot>();

/** Once admitted, keep the same image attached until the slot changes source. */
export function createArtworkLoad(source: Accessor<string | undefined>) {
  const slot = useContext(ArtworkLoadContext);
  const [requested, setRequested] = createSignal<string>();
  const priority = slot?.priority;
  let previous: string | undefined;
  let release: (() => void) | undefined;
  const finish = () => {
    release?.();
    release = undefined;
  };
  if (slot) {
    createEffect(() => {
      const current = source();
      if (current !== previous) {
        finish();
        previous = current;
        setRequested(undefined);
      }
      if (!current || untrack(requested) === current) return;
      const desired = slot.priority();
      if (desired === 'visible' && (!slot.fast() || isPaintedSource(current))) {
        setRequested(current);
      } else if (desired !== 'offscreen') {
        onCleanup(slot.enqueue(desired, done => {
          release = done;
          setRequested(current);
        }));
      }
    });
    onCleanup(finish);
  }
  return {
    managed: Boolean(slot),
    source: slot ? () => source() === requested() ? requested() : undefined : source,
    fetchPriority: () => priority && priority() !== 'visible' ? 'low' as const : undefined,
    finish,
  };
}
