import { batch, createEffect, createMemo, createSignal, For, on, onCleanup, Show, untrack, type Accessor, type JSX } from 'solid-js';
import { createVirtualizer, type Range } from '@tanstack/solid-virtual';
import { ArtworkLoadContext } from '../lib/artworkSlot';
import { createCollectionArtwork } from '../lib/collectionArtwork';
import { createScrollSettled, createSlots, type Slot } from '../lib/collectionSlots';
import { createRowHeight, type RowHeight } from '../lib/rowHeight';
import { createScrollOrigin } from '../lib/scrollOrigin';
import { registerPrimaryScroll } from '../lib/scrollHistory';
import { createQuantizedRangeExtractor } from '../lib/virtualRange';
import { CollectionGrid, type CollectionGridProps } from './CollectionGrid';
import styles from './CollectionView.module.css';

export { CollectionGrid, type CollectionGridProps };
export { createScrollSettled, createSlots, type Place, type Slot } from '../lib/collectionSlots';

/** Up to this many rows a track list is cheaper built whole once than kept
 * bounded: most albums sit below it and scroll without running any script. */
export const WHOLE_LIST_ROWS = 60;

export const gridSlotClass = styles.gridSlot;
export const hiddenSlotClass = styles.slotHidden;
export const scrollingFastClass = styles.scrollingFast;

function readSlotHeight(element: HTMLElement): number {
  const rect = element.getBoundingClientRect().height;
  return rect > 0 ? Math.ceil(rect) : element.offsetHeight;
}

export interface CollectionRowsProps<T> {
  items: readonly T[];
  /** The scrolling ancestor; defaults to the route's primary scrollport. May
   * return null until the caller's ref is set. */
  scrollElement?: () => HTMLElement | null;
  /** Row height in pixels, or the CSS custom property to read it from. */
  rowHeight?: RowHeight;
  /** Vertical gap between rows in pixels when virtualized. */
  gap?: number;
  overscan?: number;
  /** Height of the content before the rows inside the scrollport. Measured
   * when omitted. */
  scrollMargin?: number;
  /** Stable occurrence identity for reorderable queues. */
  itemKey?: (item: T) => string;
  /** Variable-height rows (wrapped titles, queue edit controls) measure their
   * actual box instead of locking to the estimate. */
  measureRows?: boolean;
  keepMountedIndex?: number;
  /** Render directly without virtualizing when item count is at or below this
   * threshold. Defaults to 0 (always virtualize). */
  threshold?: number;
  class?: string;
  children: (item: Accessor<T>, index: Accessor<number>) => JSX.Element;
}

/**
 * The rows of a collection: bounded to the scrollport above `threshold`, and
 * reusing DOM slots instead of destroying and rebuilding rows while scrolling.
 */
export function CollectionRows<T>(props: CollectionRowsProps<T>) {
  const direct = () => (
    <For each={props.items}>
      {(item, index) => props.children(() => item, index)}
    </For>
  );
  return (
    <Show
      when={!(props.threshold && props.items.length <= props.threshold)}
      fallback={
        <Show when={props.class} fallback={direct()}>
          <div class={props.class}>{direct()}</div>
        </Show>
      }
    >
      <VirtualCollectionRows {...props} />
    </Show>
  );
}

function VirtualCollectionRows<T>(props: CollectionRowsProps<T>) {
  const rowH = createRowHeight(() => props.rowHeight ?? { cssVar: '--row-h', fallback: 56 });
  let canvas: HTMLDivElement | undefined;
  const { scroller, origin } = createScrollOrigin(() => canvas, { scrollElement: props.scrollElement });
  const activity = createScrollSettled(scroller);
  const { scrolling, fast } = activity;
  const artwork = createCollectionArtwork(activity, 4);
  const margin = () => props.scrollMargin ?? origin();
  const keys = createMemo(() => props.itemKey ? props.items.map(props.itemKey) : undefined, undefined, {
    equals: (a, b) => a === b || !!a && !!b && a.length === b.length && a.every((key, index) => key === b[index]),
  });
  const itemKey = createMemo(() => {
    const current = keys();
    return (index: number) => current?.[index] ?? index;
  });

  const extractRange = createQuantizedRangeExtractor({
    count: () => props.items.length,
    shouldQuantize: () => props.items.length > 40,
    step: () => ((scroller()?.clientHeight ?? 0) > 700 ? 8 : 4),
    keepMountedIndex: () => props.keepMountedIndex,
  });

  const virtualizer = createVirtualizer({
    get count() { return props.items.length; },
    getScrollElement: () => scroller(),
    estimateSize: () => rowH(),
    get gap() { return props.gap ?? 0; },
    get getItemKey() { return itemKey(); },
    get rangeExtractor() {
      props.keepMountedIndex;
      props.items.length;
      scroller()?.clientHeight;
      return (range: Range) => {
        artwork.observeRange(range);
        return extractRange(range);
      };
    },
    get scrollMargin() { return margin(); },
    get overscan() { return props.overscan ?? ((scroller()?.clientHeight ?? 0) > 700 ? 12 : 8); },
  });

  const slots = createSlots(() => virtualizer.getVirtualItems(), scrolling, () => canvas);

  // Measure recycled variable-height slots directly via `resizeItem` instead of
  // `virtualizer.measureElement`: TanStack skips `measureElement` during active
  // scrolling and caches `key -> node`, which breaks when one DOM node is
  // reused across different item keys.
  const dirty = new Set<Slot>();
  const slotByElement = new WeakMap<HTMLElement, Slot>();
  let flushScheduled = false;
  let disposed = false;
  let activeObserver: ResizeObserver | undefined;
  onCleanup(() => {
    disposed = true;
    dirty.clear();
  });

  const flushMeasurements = () => {
    flushScheduled = false;
    if (disposed || !props.measureRows) {
      dirty.clear();
      return;
    }
    const pending = [...dirty];
    dirty.clear();
    const measured: Array<[number, number]> = [];
    for (const slot of pending) {
      if (!untrack(slot.active) || !slot.element?.isConnected) continue;
      const idx = untrack(slot.place).index;
      if (idx < 0 || idx >= props.items.length) continue;
      const height = readSlotHeight(slot.element);
      if (height > 0) measured.push([idx, height]);
    }
    if (!measured.length) return;
    // Top-down order keeps cumulative `start` offsets and scroll anchoring consistent.
    measured.sort((a, b) => a[0] - b[0]);
    batch(() => {
      for (const [idx, height] of measured) {
        virtualizer.resizeItem(idx, height);
      }
    });
  };

  const scheduleMeasure = (slot: Slot) => {
    if (!props.measureRows) return;
    dirty.add(slot);
    if (!flushScheduled) {
      flushScheduled = true;
      queueMicrotask(flushMeasurements);
    }
  };

  const remeasureActive = () => {
    if (!props.measureRows) return;
    for (const slot of untrack(slots)) {
      if (untrack(slot.active)) scheduleMeasure(slot);
    }
  };

  createEffect(() => {
    const enabled = Boolean(props.measureRows);
    if (!enabled || typeof ResizeObserver === 'undefined') {
      activeObserver = undefined;
      return;
    }
    let lastCanvasWidth = canvas?.clientWidth ?? 0;
    const observer = new ResizeObserver((entries) => {
      if (disposed || !props.measureRows) return;
      let widthChanged = false;
      const resized: Array<[number, number]> = [];
      for (const entry of entries) {
        const target = entry.target as HTMLElement;
        if (target === canvas) {
          const width = canvas.clientWidth;
          if (width > 0 && width !== lastCanvasWidth) {
            lastCanvasWidth = width;
            widthChanged = true;
          }
          continue;
        }
        const slot = slotByElement.get(target);
        if (!slot || !untrack(slot.active)) continue;
        const idx = untrack(slot.place).index;
        if (idx < 0 || idx >= props.items.length) continue;
        const blockSize = entry.borderBoxSize?.[0]?.blockSize;
        const height = blockSize && blockSize > 0 ? Math.ceil(blockSize) : readSlotHeight(target);
        if (height > 0) resized.push([idx, height]);
      }
      if (widthChanged) {
        virtualizer.measure();
        remeasureActive();
        return;
      }
      if (resized.length) {
        resized.sort((a, b) => a[0] - b[0]);
        batch(() => {
          for (const [idx, height] of resized) {
            virtualizer.resizeItem(idx, height);
          }
        });
      }
    });
    activeObserver = observer;
    if (canvas) observer.observe(canvas);
    for (const slot of untrack(slots)) {
      if (slot.element && untrack(slot.active)) {
        slotByElement.set(slot.element, slot);
        observer.observe(slot.element);
        scheduleMeasure(slot);
      }
    }
    onCleanup(() => {
      observer.disconnect();
      if (activeObserver === observer) activeObserver = undefined;
    });
  });

  // `estimateSize` is only consulted when the virtualizer measures.
  createEffect(on(rowH, () => {
    virtualizer.measure();
    remeasureActive();
  }, { defer: true }));

  createEffect(on(() => Boolean(props.measureRows), (measuring) => {
    virtualizer.measure();
    if (measuring) remeasureActive();
  }, { defer: true }));

  createEffect(on(() => props.items, () => {
    if (props.measureRows && !props.itemKey) {
      virtualizer.measure();
      remeasureActive();
    }
  }, { defer: true }));

  return (
    <div
      ref={canvas}
      data-collection-rows
      class={props.class ? `${styles.canvas} ${props.class}` : styles.canvas}
      classList={{ [styles.scrollingFast]: fast() }}
      style={{ height: `${virtualizer.getTotalSize()}px` }}
    >
      <For each={slots()}>
        {(slot) => {
          const index = createMemo(() => slot.place().index);
          const artworkSlot = artwork.slot(index, slot.active);
          // A shrinking list empties its last slots before the window follows.
          const item = createMemo(() => props.items[index()]);
          createEffect(() => {
            const measuring = Boolean(props.measureRows);
            const active = slot.active();
            index();
            item();
            const element = slot.element;
            if (!measuring || !active || !element) return;
            slotByElement.set(element, slot);
            activeObserver?.observe(element);
            scheduleMeasure(slot);
          });
          return (
            <div
              ref={(element) => { slot.element = element; }}
              data-index={slot.active() ? index() : undefined}
              aria-hidden={!slot.active() ? 'true' : undefined}
              class={props.measureRows ? `${styles.slot} ${styles.slotMeasured}` : styles.slot}
              classList={{ [styles.slotHidden]: !slot.active() }}
              style={{
                height: props.measureRows ? undefined : `${slot.place().size}px`,
                transform: `translateY(${slot.place().start - margin()}px)`,
              }}
            >
              <ArtworkLoadContext.Provider value={artworkSlot}>
                <Show when={item() !== undefined}>{props.children(item as Accessor<T>, index)}</Show>
              </ArtworkLoadContext.Provider>
            </div>
          );
        }}
      </For>
    </div>
  );
}

/**
 * Primary collection scrollport owner: handles scroll history registration,
 * loading skeleton, empty fallback and optional leading/trailing blocks around
 * a `CollectionRows` or `CollectionGrid`.
 */
export function CollectionSurface(props: {
  class?: string;
  libraryScroll?: boolean;
  ready?: () => boolean;
  loading?: boolean;
  focusableWhileLoading?: boolean;
  skeleton?: JSX.Element;
  isEmpty?: boolean;
  empty?: JSX.Element;
  before?: JSX.Element;
  after?: JSX.Element;
  setScrollElement?: (element: HTMLDivElement) => void;
  children: (scrollElement: Accessor<HTMLDivElement | null>) => JSX.Element;
}) {
  const [scrollEl, setScrollEl] = createSignal<HTMLDivElement | null>(null);
  return (
    <div
      ref={(element) => {
        setScrollEl(element);
        props.setScrollElement?.(element);
        registerPrimaryScroll(element, props.ready);
      }}
      class={props.class}
      tabIndex={props.focusableWhileLoading && props.loading ? 0 : undefined}
      data-library-scroll={props.libraryScroll ? '' : undefined}
      data-primary-scroll
    >
      {props.before}
      <Show when={!props.loading} fallback={props.skeleton}>
        <Show when={!props.isEmpty} fallback={props.empty}>
          {props.children(scrollEl)}
        </Show>
      </Show>
      {props.after}
    </div>
  );
}
