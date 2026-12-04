import { batch, createMemo, createSignal, onCleanup, type Accessor } from 'solid-js';
import type { ArtworkLoadPriority, ArtworkLoadSlot } from './artworkSlot';

interface VisibleRange {
  startIndex: number;
  endIndex: number;
}

// During a fast fling the viewport changes every frame. Admit a small amount
// of new work while that happens, then drain the destination without waiting
// for the scroll-settled timer.
const FAST_START_INTERVAL_MS = 32;
const SETTLED_VISIBLE_STARTS = 6;
const SPECULATIVE_LIMIT = 2;

type StartArtwork = (finish?: () => void) => void;

export function createCollectionArtwork(
  { fast, lastScroll }: { fast: Accessor<boolean>; lastScroll: Accessor<number> },
  lookAhead: number,
) {
  const [visibleRange, setVisibleRange] = createSignal<VisibleRange & { backward: boolean }>();
  const visible = new Set<StartArtwork>();
  const ahead = new Set<StartArtwork>();
  let lastFrameScroll: number | undefined;
  let lastFastStart = -Infinity;
  let inFlight = 0;
  let frame: number | undefined;
  let disposed = false;

  const schedule = () => {
    if (disposed || frame !== undefined || (!visible.size && (!ahead.size || inFlight >= SPECULATIVE_LIMIT))) return;
    frame = requestAnimationFrame(time => {
      frame = undefined;
      const currentScroll = lastScroll();
      const moving = fast() && currentScroll !== lastFrameScroll;
      lastFrameScroll = currentScroll;
      if (moving && time - lastFastStart < FAST_START_INTERVAL_MS) {
        schedule();
        return;
      }
      const budget = moving ? 1 : SETTLED_VISIBLE_STARTS;
      batch(() => {
        let started = 0;
        for (const start of visible) {
          visible.delete(start);
          start();
          if (moving) lastFastStart = time;
          if (++started === budget) return;
        }
        const start = ahead.values().next().value;
        if (!start || inFlight >= SPECULATIVE_LIMIT) return;
        ahead.delete(start);
        inFlight += 1;
        start(() => {
          inFlight -= 1;
          schedule();
        });
      });
      schedule();
    });
  };

  const enqueue: ArtworkLoadSlot['enqueue'] = (priority, start) => {
    const pending = priority === 'visible' ? visible : ahead;
    pending.add(start);
    schedule();
    return () => { pending.delete(start); };
  };

  onCleanup(() => {
    disposed = true;
    visible.clear();
    ahead.clear();
    if (frame !== undefined) cancelAnimationFrame(frame);
  });

  return {
    // Sample the exact TanStack range before it is widened or quantized.
    observeRange({ startIndex, endIndex }: VisibleRange) {
      setVisibleRange(previous => {
        if (previous?.startIndex === startIndex && previous.endIndex === endIndex) return previous;
        const backward = previous && startIndex !== previous.startIndex
          ? startIndex < previous.startIndex : previous?.backward ?? false;
        return { startIndex, endIndex, backward };
      });
    },
    slot(index: Accessor<number>, active: Accessor<boolean>): ArtworkLoadSlot {
      const priority = createMemo<ArtworkLoadPriority>(() => {
        const range = visibleRange();
        if (!range || !active()) return 'offscreen';
        const row = index();
        if (row >= range.startIndex && row <= range.endIndex) return 'visible';
        if (fast()) return 'offscreen';
        const distance = range.backward ? range.startIndex - row : row - range.endIndex;
        return distance > 0 && distance <= lookAhead ? 'ahead' : 'offscreen';
      });
      return { priority, fast, enqueue };
    },
  };
}
