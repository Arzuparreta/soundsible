/**
 * Holds changes to a list back while a pointer is down on it, so the row under
 * the finger at release is the row that was pressed.
 */

/** A row activates on `pointerup` for touch and on the `click` after it for a
 * mouse, a link or a button. Changes wait for that click too: a browser drops
 * it when its element left the page in between. */
export const RELEASE_GRACE_MS = 100;

export function createPressHold() {
  let pointerId: number | null = null;
  let graceTimer: number | undefined;
  let waiting: Array<() => void> = [];

  const stopListening = () => {
    window.removeEventListener('pointerup', onRelease, true);
    window.removeEventListener('pointercancel', onRelease, true);
  };
  /** End the hold now and apply what waited, in the order it arrived. */
  const release = () => {
    clearTimeout(graceTimer);
    stopListening();
    pointerId = null;
    const changes = waiting;
    waiting = [];
    for (const change of changes) change();
  };
  function onRelease(event: PointerEvent) {
    if (event.pointerId !== pointerId) return;
    stopListening();
    graceTimer = window.setTimeout(release, RELEASE_GRACE_MS);
  }

  return {
    /** `pointerdown` on the list. A second button opens a menu, and not every
     * platform reports its release. */
    press: (event: PointerEvent) => {
      if (event.button !== 0) return;
      clearTimeout(graceTimer);
      stopListening();
      pointerId = event.pointerId;
      window.addEventListener('pointerup', onRelease, true);
      window.addEventListener('pointercancel', onRelease, true);
    },
    /** Run `change` now, or at release while the list is pressed. */
    whenReleased: (change: () => void) => {
      if (pointerId === null) change();
      else waiting.push(change);
    },
    release,
    dispose: () => {
      waiting = [];
      release();
    },
  };
}
