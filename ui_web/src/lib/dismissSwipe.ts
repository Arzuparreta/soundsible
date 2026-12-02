import type { SurfaceEdge } from '../design/motion/surfaceMotion';

/** How far a deliberate drag must travel before it counts as a dismissal. */
const DISTANCE = 72;
/** A short flick dismisses too, if it was fast enough to mean it. */
const FLICK_DISTANCE = 28;
/** px/ms, along the dismiss direction. */
const FLICK_VELOCITY = 0.45;
/**
 * The browser hands the touch to the nearest scroller the moment it sees an
 * unprevented move, and every `preventDefault` after that is a silent no-op.
 * So the first move that clearly reads as a drag has to claim the gesture
 * outright — waiting for a comfortable 8px of slop is already too late.
 */
const ACTIVATE = 2;
/** Travel across the axis that hands the gesture back to whatever owns it. */
const CROSS_CANCEL = 6;
/** How much longer along the axis than across it a drag must be to count. */
const AXIS_BIAS = 1.5;
export interface DismissSwipeFrame {
  captured: boolean;
  /** Travel along the dismiss direction, never negative. */
  offset: number;
}

export interface DismissSwipeEnd extends DismissSwipeFrame {
  dismiss: boolean;
  /** px/ms along the dismiss direction at the moment of release. */
  velocity: number;
}

export interface DismissSwipeBegin {
  /** False arms nothing: the surface is not dismissable, or not on a phone. */
  enabled: boolean;
  /** The scroller under the finger has already travelled — it owns the drag. */
  scrolled: boolean;
}

/**
 * Drag-to-dismiss, as arithmetic.
 *
 * A bottom sheet leaves downwards and a left drawer leaves to the left, but
 * the decisions are the same either way: has this drag committed to the axis,
 * how far along it is the surface now, and did the finger let go having meant
 * it. Keeping that here — with no element, no event and no stylesheet — is what
 * makes it testable, and what stops the next surface that wants the gesture
 * from growing a fourth private copy of these thresholds.
 */
export function createDismissSwipe(
  axis: SurfaceEdge,
  limits: { distance?: number } = {},
) {
  const commitDistance = limits.distance ?? DISTANCE;
  let tracking = false;
  let captured = false;
  let startMain = 0;
  let startCross = 0;
  let previousMain = 0;
  let previousTime = 0;
  let lastMain = 0;
  let lastTime = 0;
  let offset = 0;

  /** Travel along the dismiss direction, and across it, in that order. */
  const project = (x: number, y: number): [number, number] => (
    axis === 'down' ? [y, x] : [-x, y]
  );

  const begin = (x: number, y: number, time: number, opts: DismissSwipeBegin) => {
    const [main, cross] = project(x, y);
    tracking = opts.enabled && !opts.scrolled;
    captured = false;
    startMain = main;
    startCross = cross;
    previousMain = main;
    previousTime = time;
    lastMain = main;
    lastTime = time;
    offset = 0;
  };

  const move = (x: number, y: number, time: number): DismissSwipeFrame => {
    if (!tracking) return { captured: false, offset };
    const [main, cross] = project(x, y);
    const travel = main - startMain;
    const drift = Math.abs(cross - startCross);

    if (!captured) {
      if (drift > Math.abs(travel)) {
        // Across the axis: this belongs to whatever is under the finger.
        if (drift > CROSS_CANCEL) tracking = false;
        return { captured: false, offset };
      }
      // Backwards along the axis is somebody else's gesture too — a sheet does
      // not dismiss upwards, and a left drawer does not dismiss rightwards.
      if (travel < -ACTIVATE) {
        tracking = false;
        return { captured: false, offset };
      }
      if (travel <= ACTIVATE || travel <= drift * AXIS_BIAS) return { captured: false, offset };
      captured = true;
    }

    offset = Math.max(0, travel);
    previousMain = lastMain;
    previousTime = lastTime;
    lastMain = main;
    lastTime = time;
    return { captured, offset };
  };

  const end = (time: number): DismissSwipeEnd => {
    // Measure the last segment, including any pause before the finger lifts.
    // Dividing the entire drag by a short window made a slow drag read as a flick.
    const duration = Math.max(1, time - previousTime);
    const velocity = captured ? Math.max(0, (lastMain - previousMain) / duration) : 0;
    const dismiss = captured
      && (offset > commitDistance || (offset > FLICK_DISTANCE && velocity > FLICK_VELOCITY));
    const result = { captured, offset, dismiss, velocity };
    tracking = false;
    captured = false;
    return result;
  };

  const cancel = (): DismissSwipeFrame => {
    const wasCaptured = captured;
    tracking = false;
    captured = false;
    offset = 0;
    return { captured: wasCaptured, offset: 0 };
  };

  return { begin, move, end, cancel, isTracking: () => tracking };
}

export const dismissSwipeConstants = {
  DISTANCE,
  FLICK_DISTANCE,
  FLICK_VELOCITY,
  ACTIVATE,
  CROSS_CANCEL,
  AXIS_BIAS,
} as const;
