import { createSignal, For, onCleanup, onMount, untrack, type JSX, type Component } from 'solid-js';
import { Portal } from 'solid-js/web';
import { createDismissSwipe, dismissExitTiming, type DismissAxis } from './dismissSwipe';
import { createTouchMoveLease } from './touchMoveLease';
import { shieldGhostClicks } from './ghostClick';
import { prefersReducedMotion } from './prefersReducedMotion';
import { scrollableAncestor, scrollOffset } from './scrollableAncestor';
import styles from './overlay.module.css';

/* Controls that own the touch themselves. Plain buttons are deliberately
   absent: a sheet is mostly a stack of full-width buttons, so excluding them
   would leave nothing to drag. A tap never captures the gesture anyway. */
const SWIPE_EXCLUDED = 'input, textarea, select, [role="slider"], [data-rail], [data-no-overlay-swipe]';

/* The breakpoint the stylesheet uses to put the sheet against an edge. Asked
   once per touch rather than subscribed to: a gesture only needs the answer at
   the moment a finger lands, and a module-level subscription here would put a
   `matchMedia` listener into the store's import graph for nothing. */
const MOBILE_QUERY = '(max-width: 1023px)';

function mobileComposition(): boolean {
  return typeof window !== 'undefined' && !!window.matchMedia?.(MOBILE_QUERY).matches;
}

type OverlayRender = (close: (afterClose?: () => void) => void) => JSX.Element;

/**
 * `sheet` is the default surface: a bottom sheet on mobile, a centred card on
 * desktop, sized to its own content. `window` is the self-contained window —
 * full screen on mobile, a fixed-size pane on desktop — for a surface that owns
 * its own header and scrollers, like settings.
 */
type OverlayVariant = 'sheet' | 'window' | 'drawer' | 'popover';

/**
 * A thunk keeps the accessible name live. It matters for anything that can be
 * opened before the interface has settled — a window opened by a deep link at
 * boot would otherwise keep whichever language happened to be loaded in that
 * first frame, forever.
 */
type OverlayLabel = string | (() => string);

interface OverlayEntry {
  id: number;
  render: OverlayRender;
  dismissable: boolean;
  variant: OverlayVariant;
  ariaLabel?: OverlayLabel;
  returnFocus?: HTMLElement | null;
  historyBack?: (afterClose?: () => void) => void;
  cleanup?: () => void;
}

function labelOf(label: OverlayLabel | undefined): string | undefined {
  return typeof label === 'function' ? label() : label;
}

const [overlays, setOverlays] = createSignal<OverlayEntry[]>([]);
let nextId = 1;

function remove(id: number, afterClose?: () => void) {
  const entry = overlays().find((overlay) => overlay.id === id);
  if (!entry) return;
  if (entry.historyBack) {
    entry.historyBack(afterClose);
    return;
  }
  entry.cleanup?.();
  setOverlays((list) => list.filter((o) => o.id !== id));
  queueMicrotask(() => {
    entry.returnFocus?.focus({ preventScroll: true });
    afterClose?.();
  });
}

/** Account/app disposal releases scopes without traversing browser history. */
export function discardOverlays(): void {
  const entries = overlays();
  setOverlays([]);
  for (const entry of entries) entry.cleanup?.();
}

/** System navigation consumes the top modal, including non-dismissable ones. */
export function dismissTopOverlay(): boolean {
  const top = overlays().at(-1);
  if (!top) return false;
  if (top.dismissable) remove(top.id);
  return true;
}

/**
 * The ONE place overlays (modals, sheets) mount. Returns a `close` handle.
 * Because entries live in a reactive registry rendered through a single
 * <Portal>, closing an overlay — or unmounting the app, or navigating away —
 * disposes its DOM, listeners and reactive scope automatically. The legacy
 * "document.body.appendChild a modal and forget it" leak is impossible here.
 */
export function openOverlay(
  render: OverlayRender,
  opts: {
    dismissable?: boolean;
    ariaLabel?: OverlayLabel;
    variant?: OverlayVariant;
    history?: boolean;
    /** The surface is about the page under it, so it leaves when the route
     * does. Without `history`, browser Back changes the page and nothing
     * else would close a menu that was opened for the old one. */
    closeOnNavigation?: boolean;
  } = {},
): () => void {
  const id = nextId++;
  setOverlays((list) => [
    ...list,
    {
      id,
      render,
      dismissable: opts.dismissable ?? true,
      variant: opts.variant ?? 'sheet',
      ariaLabel: opts.ariaLabel,
      returnFocus: typeof document === 'undefined' ? null : document.activeElement as HTMLElement | null,
    },
  ]);
  // Navigation sheets consume Back without changing the URL. Wait for the
  // transient entry to be popped before navigating, so selection replaces its
  // forward entry instead of leaving a duplicate route behind.
  if (opts.history) {
    let pending: (() => void) | undefined;
    let closing = false;
    let closingEntry: OverlayEntry | undefined;
    const onPop = () => {
      if (closingEntry) {
        closingEntry.cleanup?.();
        const after = pending;
        pending = undefined;
        closingEntry = undefined;
        queueMicrotask(() => after?.());
        return;
      }
      const entry = overlays().find((item) => item.id === id);
      if (entry) entry.historyBack = undefined;
      remove(id, pending);
    };
    window.history.pushState({ ...window.history.state, __soundsibleSheet: id }, '');
    window.addEventListener('popstate', onPop);
    const entry = overlays().find((item) => item.id === id)!;
    entry.cleanup = () => window.removeEventListener('popstate', onPop);
    entry.historyBack = (afterClose) => {
      if (closing) return;
      closing = true;
      pending = afterClose;
      if (window.history.state?.__soundsibleSheet === id) {
        // A selection must keep the old page covered until popstate can
        // commit its destination. Removing the drawer earlier exposes the
        // previous view for however long browser history takes to settle.
        // Plain dismissals have no destination and can release immediately.
        if (!afterClose) {
          closingEntry = entry;
          setOverlays(list => list.filter(item => item.id !== id));
          queueMicrotask(() => entry.returnFocus?.focus({ preventScroll: true }));
        }
        window.history.back();
      }
      else onPop();
    };
  }
  else if (opts.closeOnNavigation) {
    // HashRouter: a route change through browser history is a hash change.
    const onRoute = () => remove(id);
    window.addEventListener('hashchange', onRoute);
    const entry = overlays().find((item) => item.id === id)!;
    entry.cleanup = () => window.removeEventListener('hashchange', onRoute);
  }
  return () => remove(id);
}

/**
 * Drag the surface out by hand: a bottom sheet downwards, a left drawer to the
 * left — each leaving the way it came in, which is what its own shape already
 * promises. The `sheet` even draws a grabber for it, and until now that pill
 * was decoration with nothing behind it.
 *
 * Touch only, and only in the mobile composition: on a desktop the sheet is a
 * centred card that is nowhere near an edge, and there is a pointer for the
 * scrim. Everything else about dismissal is left exactly as it was — this
 * always leaves through the entry's own `close`, so the history entry a drawer
 * pushed is still popped and focus still returns to whatever opened it.
 */
function attachDismissSwipe(
  element: HTMLElement,
  axis: DismissAxis,
  armed: () => boolean,
  close: () => void,
): void {
  const gesture = createDismissSwipe(axis, axis === 'left' ? { distance: 64 } : {});
  const scrollAxis = axis === 'down' ? 'y' : 'x';
  let active = false;
  let touchId: number | null = null;
  let scroller: HTMLElement | null = null;
  let exitTimer: number | undefined;

  const paint = (offset: number) => {
    element.style.transform = axis === 'down'
      ? `translateY(${offset}px)`
      : `translateX(${-offset}px)`;
  };

  const release = () => {
    lease.release();
    active = false;
    touchId = null;
    scroller = null;
    delete element.dataset.swiping;
    element.style.transform = '';
  };

  const touchById = (touches: TouchList) => {
    if (touchId === null) return null;
    for (let index = 0; index < touches.length; index += 1) {
      const touch = touches.item(index);
      if (touch?.identifier === touchId) return touch;
    }
    return null;
  };

  const onStart = (event: TouchEvent) => {
    gesture.cancel();
    release();
    if (event.touches.length !== 1) return;
    const touch = event.touches.item(0);
    if (!touch) return;
    const target = event.target instanceof Element ? event.target : null;
    if (target?.closest(SWIPE_EXCLUDED)) return;
    // Resolved once, here: walking the ancestors with getComputedStyle on every
    // move is a layout read per frame, mid-gesture. The scrim is the boundary
    // so the sheet itself counts — it is its own scroller.
    scroller = scrollableAncestor(event.target, element.parentElement ?? undefined, scrollAxis);
    touchId = touch.identifier;
    gesture.begin(touch.clientX, touch.clientY, event.timeStamp, {
      enabled: armed(),
      scrolled: scrollOffset(scroller, scrollAxis) > 1,
    });
    if (gesture.isTracking()) lease.arm();
  };

  const onMove = (event: TouchEvent) => {
    if (event.touches.length !== 1) { onCancel(); return; }
    const touch = touchById(event.touches);
    if (!touch) return;
    const frame = gesture.move(touch.clientX, touch.clientY, event.timeStamp);
    if (!gesture.isTracking()) lease.release();
    if (!frame.captured) return;
    // Re-checked at the moment of capture, as the list may have settled since.
    if (!active) {
      if (scrollOffset(scroller, scrollAxis) > 1) {
        gesture.cancel();
        release();
        return;
      }
      active = true;
      element.dataset.swiping = '';
    }
    if (event.cancelable) event.preventDefault();
    paint(frame.offset);
  };

  const onEnd = (event: TouchEvent) => {
    const touch = touchById(event.changedTouches);
    if (!touch) return;
    const result = gesture.end(event.timeStamp);
    if (!result.dismiss) {
      release();
      return;
    }
    // The sheet was covering the row the finger is over, and every row in this
    // app activates on pointerup. The compatibility click this touch still owes
    // would land there and play it; lib/ghostClick swallows it first.
    shieldGhostClicks();
    const extent = axis === 'down'
      ? element.getBoundingClientRect().height
      : element.getBoundingClientRect().width;
    const exit = dismissExitTiming(result.offset, extent, result.velocity);
    release();
    if (prefersReducedMotion()) {
      close();
      return;
    }
    element.style.setProperty('--overlay-exit-from', `${exit.from}px`);
    element.style.setProperty('--overlay-exit-duration', `${exit.duration}ms`);
    element.dataset.dismissing = '';
    const scrim = element.parentElement;
    if (scrim) scrim.dataset.dismissing = '';
    exitTimer = window.setTimeout(close, exit.duration);
  };

  const onCancel = () => {
    gesture.cancel();
    release();
  };

  const lease = createTouchMoveLease(element, onMove);
  element.addEventListener('touchstart', onStart, { passive: true });
  element.addEventListener('touchend', onEnd, { passive: true });
  element.addEventListener('touchcancel', onCancel, { passive: true });
  onCleanup(() => {
    window.clearTimeout(exitTimer);
    element.removeEventListener('touchstart', onStart);
    lease.release();
    element.removeEventListener('touchend', onEnd);
    element.removeEventListener('touchcancel', onCancel);
  });
}

/** Mounted once by the app shell. */
export const OverlayOutlet: Component = () => {
  onMount(() => {
    const onKey = (e: KeyboardEvent) => {
      const list = overlays();
      const top = list[list.length - 1];
      if (!top) return;
      if (e.key === 'Escape') {
        // One Escape belongs to one surface. Claim it before the player's
        // window shortcuts can dismiss the workspace underneath this menu.
        e.preventDefault();
        e.stopImmediatePropagation();
        if (top.dismissable) remove(top.id);
        return;
      }
      if (e.key !== 'Tab') return;
      if (top.variant === 'popover') return;
      const dialogs = document.querySelectorAll<HTMLElement>('[role="dialog"][aria-modal="true"]');
      const dialog = dialogs[dialogs.length - 1];
      if (!dialog) return;
      const focusable = [...dialog.querySelectorAll<HTMLElement>(
        'button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), a[href], [tabindex]:not([tabindex="-1"])',
      )].filter((element) => element.getClientRects().length > 0 || import.meta.env.MODE === 'test');
      if (focusable.length === 0) {
        e.preventDefault();
        dialog.focus();
        return;
      }
      const first = focusable[0];
      const last = focusable[focusable.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    };
    window.addEventListener('keydown', onKey, true);
    onCleanup(() => { window.removeEventListener('keydown', onKey, true); discardOverlays(); });
  });

  return (
    <Portal>
      <For each={overlays()}>
        {(entry) => {
          const close = (afterClose?: () => void) => remove(entry.id, afterClose);
          // A surface is built once. What its setup reads (a song from the
          // library store, say) must not rebuild it when that data changes:
          // that would drop what was typed and the action in flight.
          const content = untrack(() => entry.render(close));
          if (entry.variant === 'popover') return <div class={styles.scrim} data-variant="popover"
            role="presentation" onPointerDown={event => event.target === event.currentTarget && entry.dismissable && close()}
            onContextMenu={event => { if (event.target === event.currentTarget) { event.preventDefault(); close(); } }}>
            {content}
          </div>;
          return (
            <div
              class={styles.scrim}
              data-variant={entry.variant}
              onClick={() => entry.dismissable && close()}
              role="presentation"
            >
              <div
                class={styles.sheet}
                data-variant={entry.variant}
                role="dialog"
                aria-modal="true"
                aria-label={labelOf(entry.ariaLabel)}
                tabindex="-1"
                ref={(element) => {
                  queueMicrotask(() => {
                    const first = element.querySelector<HTMLElement>(
                      'button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), a[href]',
                    );
                    (first ?? element).focus();
                  });
                  // `window` is full screen and owns its own header and close
                  // button; there is no edge to throw it at.
                  if (entry.variant === 'window') return;
                  attachDismissSwipe(
                    element,
                    entry.variant === 'drawer' ? 'left' : 'down',
                    () => entry.dismissable && mobileComposition(),
                    () => close(),
                  );
                }}
                onClick={(e) => e.stopPropagation()}
              >
                {content}
              </div>
            </div>
          );
        }}
      </For>
    </Portal>
  );
};
