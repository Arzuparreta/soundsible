import { onCleanup } from 'solid-js';
import { prefersReducedMotion } from './preferences';
import { motionTiming, playMotion } from './playMotion';

/** Animate surviving elements from their painted boxes into the new layout.
 * The caller selects the moving elements and commits the layout synchronously. */
export function createLayoutMotion(elements: () => Iterable<HTMLElement>) {
  const running = new Map<HTMLElement, () => void>();
  let frame: number | undefined;

  const stop = () => {
    if (frame !== undefined) cancelAnimationFrame(frame);
    frame = undefined;
    for (const cancel of running.values()) cancel();
    running.clear();
  };
  onCleanup(stop);

  return (update: () => void) => {
    const reduced = prefersReducedMotion();
    const before = new Map<HTMLElement, DOMRect>();
    if (!reduced) {
      for (const element of elements()) before.set(element, element.getBoundingClientRect());
    }
    stop();
    update();
    if (!before.size) return;

    frame = requestAnimationFrame(() => {
      frame = undefined;
      if (prefersReducedMotion()) return;
      const moved = [...elements()].flatMap((element) => {
        const first = before.get(element);
        if (!first) return [];
        const last = element.getBoundingClientRect();
        if (!last.width || !last.height || !first.width || !first.height) return [];
        const dx = first.left - last.left;
        const dy = first.top - last.top;
        const sx = first.width / last.width;
        const sy = first.height / last.height;
        if (Math.abs(dx) < 1 && Math.abs(dy) < 1 && Math.abs(sx - 1) < 0.01 && Math.abs(sy - 1) < 0.01) return [];
        return [{ element, from: `translate(${dx}px, ${dy}px) scale(${sx}, ${sy})` }];
      });
      if (!moved.length) return;
      const timing = motionTiming(moved[0].element, 'layout');
      for (const { element, from } of moved) {
        running.set(element, playMotion(element, [
          { transformOrigin: 'top left', transform: from },
          { transformOrigin: 'top left', transform: 'none' },
        ], timing, () => { running.delete(element); }));
      }
    });
  };
}
