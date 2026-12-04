import { createEffect, createMemo, createSignal, onCleanup, untrack, type Accessor, type Setter } from 'solid-js';

export interface Place {
  index: number;
  start: number;
  size: number;
  key?: string | number | bigint;
}

export interface Slot {
  place: Accessor<Place>;
  setPlace: Setter<Place>;
  active: Accessor<boolean>;
  setActive: Setter<boolean>;
  element?: HTMLElement;
}

const samePlace = (a: Place, b: Place) =>
  a.index === b.index && a.start === b.start && a.size === b.size && a.key === b.key;

const placeKey = (place: Place) => place.key ?? place.index;

/** Passive scroll-activity and fling-velocity tracker. */
export function createScrollSettled(
  scroller: Accessor<HTMLElement | null>,
  delay = 180,
  fastDelay = 150,
) {
  const [scrolling, setScrolling] = createSignal(false);
  const [fast, setFast] = createSignal(false);
  let lastScroll = 0;
  createEffect(() => {
    const el = scroller();
    if (!el) return;
    let scrollTimer: ReturnType<typeof setTimeout> | undefined;
    let fastTimer: ReturnType<typeof setTimeout> | undefined;
    let prevTop = el.scrollTop;
    let prevTime = performance.now();
    const onScroll = () => {
      setScrolling(true);
      clearTimeout(scrollTimer);
      scrollTimer = setTimeout(() => setScrolling(false), delay);
      const now = performance.now();
      lastScroll = now;
      const top = el.scrollTop;
      const dt = Math.max(1, now - prevTime);
      const velocity = Math.abs(top - prevTop) / dt;
      prevTop = top;
      prevTime = now;
      if (velocity > 1.5) {
        setFast(true);
        clearTimeout(fastTimer);
        fastTimer = setTimeout(() => setFast(false), fastDelay);
      }
    };
    el.addEventListener('scroll', onScroll, { passive: true });
    onCleanup(() => {
      el.removeEventListener('scroll', onScroll);
      clearTimeout(scrollTimer);
      clearTimeout(fastTimer);
      setScrolling(false);
      setFast(false);
    });
  });
  return { scrolling, fast, lastScroll: () => lastScroll };
}

/**
 * The slots that show `places`, reusing the slot of a place that left for a
 * place that arrived.
 *
 * Moving a node in the document makes the browser restyle and lay out its
 * whole subtree again, which costs as much as building it. While the
 * collection moves, slots keep their document position and unused slots stay
 * parked in the pool (hidden rather than removed) so transient range-size
 * dips never tear down or rebuild row subtrees. Once scrolling settles, slots
 * return to list order and excess parked slots are trimmed.
 */
export function createSlots(
  places: () => readonly Place[],
  scrolling: Accessor<boolean>,
  canvas: () => HTMLElement | undefined,
): Accessor<Slot[]> {
  let wasMoving = false;
  const slots = createMemo<Slot[]>((previous) => {
    const wanted = places();
    const moving = scrolling();
    if (
      previous.length === wanted.length
      && moving === wasMoving
      && previous.every((slot, idx) => untrack(slot.active) && samePlace(untrack(slot.place), wanted[idx]))
    ) {
      return previous;
    }
    wasMoving = moving;
    // Capture before Solid moves nodes into document order: by the time an
    // effect runs, moving the focused node may already have blurred it.
    const focused = document.activeElement;
    const focusedSlot = focused instanceof HTMLElement
      ? previous.find(slot => untrack(slot.active) && slot.element?.contains(focused)) : undefined;
    if (focusedSlot) {
      const key = placeKey(untrack(focusedSlot.place));
      queueMicrotask(() => {
        if (focused instanceof HTMLElement && focused.isConnected && document.activeElement === document.body
            && placeKey(untrack(focusedSlot.place)) === key && canvas()?.contains(focused)) focused.focus({ preventScroll: true });
      });
    }
    const held = new Map(previous.map((slot) => [placeKey(untrack(slot.place)), slot]));
    const keep = new Set(wanted.map(placeKey));
    const free = previous.filter((slot) => !keep.has(placeKey(untrack(slot.place))));
    const used = new Set<Slot>();
    const fresh: Slot[] = [];
    const ordered = wanted.map((item) => {
      const place = { index: item.index, start: item.start, size: item.size, key: item.key };
      let slot = held.get(placeKey(item));
      if (!slot && (slot = free.pop())) {
        // Focus belongs to the item that had it, not to whichever item is
        // shown next in the same slot.
        const focusedEl = document.activeElement;
        if (focusedEl instanceof HTMLElement && slot.element?.contains(focusedEl)) focusedEl.blur();
      }
      if (slot) {
        slot.setPlace(place);
        slot.setActive(true);
      } else {
        const [get, set] = createSignal<Place>(place, { equals: samePlace });
        const [active, setActive] = createSignal(true);
        slot = { place: get, setPlace: set, active, setActive };
        fresh.push(slot);
      }
      used.add(slot);
      return slot;
    });
    if (!moving) return ordered;
    for (const slot of previous) {
      if (!used.has(slot)) slot.setActive(false);
    }
    return fresh.length ? [...previous, ...fresh] : previous;
  }, []);

  return slots;
}
