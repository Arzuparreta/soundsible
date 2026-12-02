import { createEffect, createSignal, onCleanup, onMount, untrack } from 'solid-js';
import { attachSurfaceSwipe } from '../../lib/surfaceSwipe';
import { moveSurface, type SurfaceEdge, type SurfaceRelease } from './surfaceMotion';

export type EdgeSurfacePhase = 'closed' | 'entering' | 'open' | 'exiting';

export interface EdgeSurfaceOptions {
  edge: SurfaceEdge;
  /** Controlled open state. Flipping it runs the enter or exit transition. */
  open: () => boolean;
  /** Whether a touch drag can dismiss the surface. Defaults to `open`. */
  swipeEnabled?: () => boolean;
  /** Selector for controls inside the surface that own touch input. */
  swipeExcluded: string;
  /** Boundary element for nested scroll containers. Defaults to the surface element. */
  scrollBoundary?: (element: HTMLElement) => HTMLElement | undefined;
  /** Minimum swipe distance in CSS pixels before release commits a dismissal. */
  swipeDistance?: number;
  /** Whether an already-open surface plays its entrance when mounted (e.g. overlays).
   * Persistent surfaces default to `false` so boot-restored surfaces start settled. */
  animateOnMount?: () => boolean;
  /** Called when a touch gesture crosses the dismiss threshold. The owner flips
   * `open` to false and this controller continues the exit from `release`. */
  onDismiss: (release: SurfaceRelease) => void;
  /** Called synchronously before an entrance starts. */
  onEnterStart?: () => void;
  /** Called when an entrance (or interrupted-entrance snap-back) finishes,
   * right before `settled()` becomes true. */
  onEntered?: () => void;
  /** Called synchronously before an exit starts. */
  onExitStart?: () => void;
  /** Called after an exit completes and `closing()` clears. */
  onExited?: () => void;
  /** Called when interactive dragging (including snap-back) starts or ends. */
  onDragChange?: (dragging: boolean) => void;
}

export interface EdgeSurfaceController {
  /** Ref callback for the moving surface element. */
  ref: (element: HTMLElement) => void;
  /** Current lifecycle phase. */
  phase: () => EdgeSurfacePhase;
  /** True while entering or exiting programmatically. */
  animating: () => boolean;
  /** True once open and at rest (entrance settled, not exiting). */
  settled: () => boolean;
  /** True while a touch drag or its snap-back is active. */
  dragging: () => boolean;
  /** True while exiting. */
  closing: () => boolean;
  /** Cancel active motion and release swipe listeners. */
  dispose: () => void;
}

/**
 * Shared lifecycle controller for edge-anchored surfaces (the player surface,
 * mobile bottom sheets and the navigation drawer). Owns enter, exit, swipe-to-
 * dismiss, snap-back, mid-flight reversal from the painted transform, drag
 * takeover during entrance, reduced-motion settlement and disposal.
 */
export function createEdgeSurface(options: EdgeSurfaceOptions): EdgeSurfaceController {
  const initialOpen = untrack(options.open);
  const animateInitial = initialOpen && Boolean(options.animateOnMount?.());
  const [phase, setPhase] = createSignal<EdgeSurfacePhase>(
    initialOpen ? (animateInitial ? 'entering' : 'open') : 'closed',
  );
  const [dragging, setDragging] = createSignal(false);

  let element: HTMLElement | undefined;
  let wasOpen = initialOpen;
  let swipe: ReturnType<typeof attachSurfaceSwipe> | undefined;
  let cancelMotion: (() => void) | undefined;
  let pendingRelease: SurfaceRelease | undefined;

  const stopMotion = () => {
    cancelMotion?.();
    cancelMotion = undefined;
  };

  const finishEnter = () => {
    cancelMotion = undefined;
    if (!untrack(options.open)) return;
    options.onEntered?.();
    setPhase('open');
  };

  const finishExit = () => {
    cancelMotion = undefined;
    if (untrack(options.open)) return;
    setPhase('closed');
    options.onExited?.();
  };

  const startEnter = (target: HTMLElement | undefined, from?: string) => {
    options.onEnterStart?.();
    setPhase('entering');
    if (target) cancelMotion = moveSurface(target, options.edge, 'enter', { from }, finishEnter);
    else finishEnter();
  };

  const startExit = (target: HTMLElement | undefined, release?: SurfaceRelease, from?: string) => {
    options.onExitStart?.();
    setPhase('exiting');
    if (target) cancelMotion = moveSurface(target, options.edge, 'exit', { release, from }, finishExit);
    else finishExit();
  };

  const dispose = () => {
    stopMotion();
    swipe?.dispose();
    swipe = undefined;
  };

  onMount(() => {
    if (!element) return;
    const target = element;
    swipe = attachSurfaceSwipe(target, {
      edge: options.edge,
      enabled: () => (options.swipeEnabled ? options.swipeEnabled() : options.open()),
      excluded: options.swipeExcluded,
      scrollBoundary: () => (options.scrollBoundary ? options.scrollBoundary(target) : target),
      distance: options.swipeDistance,
      onDragChange: (active) => {
        if (active) stopMotion();
        setDragging(active);
        options.onDragChange?.(active);
      },
      onSettled: () => {
        if (untrack(options.open) && untrack(phase) === 'entering') finishEnter();
      },
      dismiss: (release) => {
        pendingRelease = release;
        options.onDismiss(release);
        if (untrack(options.open)) pendingRelease = undefined;
      },
    });
    if (animateInitial && untrack(options.open) && untrack(phase) === 'entering') {
      startEnter(target);
    }
  });

  createEffect(() => {
    const open = options.open();
    if (open === wasOpen) return;
    wasOpen = open;

    // Keep the current painted position when reversing an in-flight transition.
    const from = element && (cancelMotion || element.dataset.swiping !== undefined)
      ? getComputedStyle(element).transform
      : undefined;
    stopMotion();
    swipe?.reset();

    if (open) {
      pendingRelease = undefined;
      startEnter(element, from);
    } else {
      const release = pendingRelease;
      pendingRelease = undefined;
      startExit(element, release, from);
    }
  });

  onCleanup(dispose);

  return {
    ref: (el) => { element = el; },
    phase,
    animating: () => phase() === 'entering' || phase() === 'exiting',
    settled: () => phase() === 'open',
    dragging,
    closing: () => phase() === 'exiting',
    dispose,
  };
}
