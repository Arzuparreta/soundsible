import { createContext, createEffect, createSignal, onCleanup, untrack, useContext, type Accessor } from 'solid-js';
import { isPaintedSource } from './artworkHints';

/**
 * The width of the artwork slot, when the surrounding collection already
 * knows it. A bounded grid reads its column width once per resize; without
 * this every card's image would measure its own slot when it mounts, which is
 * a forced layout per card while the grid scrolls.
 */
export const ArtworkWidthContext = createContext<Accessor<number>>();

export interface ArtworkLoadSlot {
  visible: Accessor<boolean>;
  enqueue(start: () => void): (() => void) | undefined;
}

export const ArtworkLoadContext = createContext<ArtworkLoadSlot>();

/** Once admitted, keep the same image attached until the slot changes source. */
export function createArtworkLoad(source: Accessor<string | undefined>) {
  const slot = useContext(ArtworkLoadContext);
  if (!slot) return { managed: false, source };

  const [requested, setRequested] = createSignal<string>();
  let previous: string | undefined;
  createEffect(() => {
    const current = source();
    if (current !== previous) {
      previous = current;
      setRequested(undefined);
    }
    if (!current || untrack(requested) === current || !slot.visible()) return;
    if (isPaintedSource(current)) {
      setRequested(current);
    } else {
      const cancel = slot.enqueue(() => setRequested(current));
      if (cancel) onCleanup(cancel);
    }
  });
  return { managed: true, source: () => source() === requested() ? requested() : undefined };
}
