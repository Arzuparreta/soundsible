import { reducedMotionQuery } from './preferences';

type Timing = 'surface-enter' | 'surface-exit' | 'surface-settle' | 'layout';

export function motionTiming(element: Element, recipe: Timing) {
  const style = getComputedStyle(element);
  const time = style.getPropertyValue(`--motion-${recipe}-duration`).trim();
  return {
    duration: (Number.parseFloat(time) || 0) * (time.endsWith('ms') ? 1 : 1000),
    easing: style.getPropertyValue(`--motion-${recipe}-easing`).trim() || 'linear',
  };
}

/** The owner commits its resting state on completion. Cancelling for a new
 * interaction or disposal releases the effect without committing that state. */
export function playMotion(
  element: Element,
  keyframes: Keyframe[],
  timing: ReturnType<typeof motionTiming>,
  complete: () => void,
): () => void {
  const preference = reducedMotionQuery();
  const animation = !preference?.matches && timing.duration > 0 && element.animate?.(keyframes, {
    ...timing, fill: 'both',
  });
  let active = true;
  const cancel = () => {
    if (!active) return;
    active = false;
    preference?.removeEventListener('change', onPreference);
    if (animation) animation.cancel();
  };
  const finish = () => {
    if (!active) return;
    try {
      complete();
    } finally {
      cancel();
    }
  };
  const onPreference = (event: MediaQueryListEvent) => {
    if (event.matches) finish();
  };
  if (animation) {
    preference?.addEventListener('change', onPreference);
    void animation.finished.then(finish, finish);
  } else {
    queueMicrotask(finish);
  }

  return cancel;
}
