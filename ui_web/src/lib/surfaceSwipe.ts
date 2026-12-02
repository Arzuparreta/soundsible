import { createDismissSwipe } from './dismissSwipe';
import { edgeTransform, moveSurface, type SurfaceEdge, type SurfaceRelease } from '../design/motion/surfaceMotion';
import { shieldGhostClicks } from './ghostClick';
import { scrollableAncestor, scrollOffset } from './scrollableAncestor';
import { createTouchMoveLease } from './touchMoveLease';

/** Touch input shared by edge surfaces. The caller owns when it can be dragged
 * and what dismissing it means for application state, focus and history. */
export function attachSurfaceSwipe(element: HTMLElement, options: {
  edge: SurfaceEdge;
  enabled: () => boolean;
  excluded: string;
  scrollBoundary: () => HTMLElement | undefined;
  distance?: number;
  onDragChange?: (active: boolean) => void;
  onSettled?: () => void;
  dismiss: (release: SurfaceRelease) => void;
}) {
  const gesture = createDismissSwipe(options.edge, { distance: options.distance });
  const axis = options.edge === 'down' ? 'y' : 'x';
  let touchId: number | undefined;
  let scroller: HTMLElement | null = null;
  let dragging = false;
  let entranceOffset = 0;
  let cancelSettle: (() => void) | undefined;

  const dropTouch = () => {
    gesture.cancel();
    lease.release();
    touchId = undefined;
    scroller = null;
  };

  const clearDrag = () => {
    if (!dragging) return;
    dragging = false;
    entranceOffset = 0;
    delete element.dataset.swiping;
    element.style.transform = '';
    options.onDragChange?.(false);
  };

  const reset = () => {
    cancelSettle?.();
    cancelSettle = undefined;
    dropTouch();
    clearDrag();
  };

  const settle = () => {
    dropTouch();
    if (!dragging || cancelSettle) return;
    const from = element.style.transform;
    element.style.transform = '';
    cancelSettle = moveSurface(element, options.edge, 'settle', { from }, () => {
      cancelSettle = undefined;
      clearDrag();
      options.onSettled?.();
    });
  };

  const findTouch = (touches: TouchList) => {
    if (touchId === undefined) return null;
    for (let index = 0; index < touches.length; index += 1) {
      const touch = touches.item(index);
      if (touch?.identifier === touchId) return touch;
    }
    return null;
  };

  const start = (event: TouchEvent) => {
    if (cancelSettle) return;
    if (dragging) { settle(); return; }
    reset();
    if (event.touches.length !== 1 || !options.enabled()) return;
    if (event.target instanceof Element && event.target.closest(options.excluded)) return;
    const touch = event.touches.item(0);
    if (!touch) return;
    scroller = scrollableAncestor(event.target, options.scrollBoundary(), axis);
    gesture.begin(touch.clientX, touch.clientY, event.timeStamp, {
      enabled: true,
      scrolled: scrollOffset(scroller, axis) > 1,
    });
    if (!gesture.isTracking()) return;
    touchId = touch.identifier;
    lease.arm();
  };

  const move = (event: TouchEvent) => {
    if (!options.enabled()) { reset(); return; }
    if (event.touches.length !== 1) { settle(); return; }
    const touch = findTouch(event.touches);
    if (!touch) return;
    const frame = gesture.move(touch.clientX, touch.clientY, event.timeStamp);
    if (!gesture.isTracking()) { reset(); return; }
    if (!frame.captured) return;
    if (!dragging) {
      if (scrollOffset(scroller, axis) > 1) { reset(); return; }
      // Take over the painted position before the owner cancels its entrance.
      const transform = getComputedStyle(element).transform;
      if (transform && transform !== 'none') {
        const matrix = new DOMMatrixReadOnly(transform);
        entranceOffset = Math.max(0, axis === 'y' ? matrix.m42 : -matrix.m41);
      }
      dragging = true;
      element.dataset.swiping = '';
      options.onDragChange?.(true);
    }
    if (event.cancelable) event.preventDefault();
    element.style.transform = edgeTransform(options.edge, `${entranceOffset + frame.offset}px`);
  };

  const end = (event: TouchEvent) => {
    if (!findTouch(event.changedTouches)) return;
    const result = gesture.end(event.timeStamp);
    if (!result.dismiss) { settle(); return; }
    const release = { offset: entranceOffset + result.offset, velocity: result.velocity };
    reset();
    if (!options.enabled()) return;
    shieldGhostClicks();
    options.dismiss(release);
  };

  const lease = createTouchMoveLease(element, move);
  element.addEventListener('touchstart', start, { passive: true });
  element.addEventListener('touchend', end, { passive: true });
  element.addEventListener('touchcancel', settle, { passive: true });
  return {
    reset,
    dispose() {
      reset();
      element.removeEventListener('touchstart', start);
      element.removeEventListener('touchend', end);
      element.removeEventListener('touchcancel', settle);
    },
  };
}
