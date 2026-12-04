import { batch, createMemo, createSignal, mergeProps, onCleanup, type Accessor } from 'solid-js';
import { createVirtualizer, observeElementOffset, observeElementRect, type VirtualItem } from '@tanstack/solid-virtual';
import type { ArtworkLoadSlot } from './artworkSlot';
import { createCollectionScrollActivity } from './collectionSlots';

const FAST_START_INTERVAL_MS = 32;
const VISIBLE_STARTS_PER_FRAME = 6;

type Activity = { fast: Accessor<boolean>; lastMovement: Accessor<number> };
type ItemBounds = Pick<VirtualItem, 'index' | 'start' | 'end'>;

export function createCollectionArtwork(
  { fast, lastMovement }: Activity,
  items: Accessor<readonly ItemBounds[]>,
  offset: Accessor<number>,
  height: Accessor<number>,
) {
  const range = createMemo<{ first: number; last: number } | undefined>(previous => {
    const top = offset();
    const bottom = top + height();
    if (bottom <= top) return;
    let first = -1;
    let last = -1;
    // The virtual window is sorted and may also contain a pinned item.
    // Intersect it with the scrollport, even when TanStack clamps its range
    // to the first or last item of a collection outside the viewport.
    for (const { index, start, end } of items()) {
      if (start >= bottom) break;
      if (end <= top) continue;
      if (first < 0) first = index;
      last = index;
    }
    if (first < 0) return;
    return previous?.first === first && previous.last === last ? previous : { first, last };
  });
  const pending = new Set<() => void>();
  let lastFastStart = -Infinity;
  let frame: number | undefined;

  const schedule = () => {
    if (frame !== undefined || !pending.size) return;
    frame = requestAnimationFrame(time => {
      frame = undefined;
      if (!pending.size) return;
      // Scroll events can arrive less often than animation frames.
      const moving = fast() && time - lastMovement() < FAST_START_INTERVAL_MS;
      if (!moving || time - lastFastStart >= FAST_START_INTERVAL_MS) {
        let remaining = moving ? 1 : VISIBLE_STARTS_PER_FRAME;
        batch(() => {
          for (const start of pending) {
            pending.delete(start);
            start();
            if (--remaining === 0) break;
          }
        });
        if (moving) lastFastStart = time;
      }
      schedule();
    });
  };
  const enqueue: ArtworkLoadSlot['enqueue'] = start => {
    if (!fast()) {
      start();
      return;
    }
    pending.add(start);
    schedule();
    return () => { pending.delete(start); };
  };

  onCleanup(() => {
    pending.clear();
    if (frame !== undefined) cancelAnimationFrame(frame);
  });

  return (index: Accessor<number>, active: Accessor<boolean>): ArtworkLoadSlot => ({
    visible: createMemo(() => {
      const visible = range();
      return !!visible && active() && visible.first <= index() && index() <= visible.last;
    }),
    enqueue,
  });
}

type CollectionOptions = Parameters<typeof createVirtualizer<HTMLElement, HTMLDivElement>>[0];
type ViewportObservers = 'observeElementOffset' | 'observeElementRect';

/** Reuse TanStack's scroll and resize observers for artwork admission. */
export function createCollectionVirtualizer(options: Omit<CollectionOptions, ViewportObservers>) {
  const activity = createCollectionScrollActivity();
  const [offset, setOffset] = createSignal(0);
  const [height, setHeight] = createSignal(0);
  const observers: Pick<CollectionOptions, ViewportObservers> = {
    observeElementOffset(instance, notify) {
      activity.reset(instance.scrollElement?.scrollTop ?? 0);
      return observeElementOffset(instance, (value, scrolling) => batch(() => {
        if (scrolling) activity.moved(value);
        setOffset(value);
        notify(value, scrolling);
      }));
    },
    observeElementRect: (instance, notify) => observeElementRect(instance, rect => batch(() => {
      setOffset(instance.scrollElement?.scrollTop ?? 0);
      setHeight(rect.height);
      notify(rect);
    })),
  };
  const virtualizer = createVirtualizer(mergeProps(options, observers));
  const artworkSlot = createCollectionArtwork(activity, () => virtualizer.getVirtualItems(), offset, height);
  return { virtualizer, artworkSlot, scrolling: activity.scrolling, fast: activity.fast };
}
