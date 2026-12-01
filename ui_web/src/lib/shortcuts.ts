/**
 * Global keyboard shortcuts for the desktop player.
 *
 * Kept out of the store so the decision table is a pure function of the event
 * plus a small context snapshot — the store only supplies callbacks. That makes
 * every rule testable without a DOM, an audio element, or a socket.
 *
 * Two guards matter more than the table itself:
 *
 * - **Modifier keys are never ours.** `Ctrl/Cmd/Alt` + anything belongs to the
 *   OS or the browser (Cmd+A, Ctrl+→ to switch desktops, Cmd+R to reload).
 *   Claiming those keys made the app fight the machine it runs on.
 * - **Focused controls keep their keys.** Space activates the button under the
 *   focus ring; if the player swallowed it, tabbing to Shuffle and pressing
 *   Space would toggle *playback* and leave shuffle alone.
 */

/** Seconds per arrow-key seek. */
export const SEEK_STEP_SEC = 5;
/**
 * Volume delta per Shift+Arrow (or bare Up/Down over a volume control), as a
 * fraction of perceptual slider travel. The wheel over OmniBar's volume uses
 * the same step.
 */
export const VOLUME_STEP = 0.05;

/** What the shortcut table needs to know about the app right now. */
export interface ShortcutContext {
  /** Auto Mode is driving the queue. */
  autoModeActive: boolean;
  /** The Now Playing sheet is open. */
  nowPlayingOpen: boolean;
  /** Auto Mode can be toggled: a music track (not a podcast) is loaded. */
  autoModeAvailable: boolean;
  /** The mouse pointer rests on a volume control (`VOLUME_CONTROL_SELECTOR`). */
  volumeHovered: boolean;
}

/**
 * Marks the element that counts as "the volume control" for hover keys: the
 * whole badge (mute button, slider and value), not only the slider.
 */
export const VOLUME_CONTROL_SELECTOR = '[data-volume-control]';

/** Everything a shortcut can do. The store binds these to real actions. */
export interface ShortcutActions {
  togglePlay(): void;
  next(): void;
  prev(): void;
  /** Seek relative to the current position, in seconds (may be negative). */
  seekBy(deltaSec: number): void;
  /** Change volume by a fraction of perceptual slider travel (may be negative). */
  nudgeVolume(delta: number): void;
  toggleMute(): void;
  toggleShuffle(): void;
  cycleRepeat(): void;
  /** Favourite/unfavourite whatever is playing. */
  toggleFavourite(): void;
  enterAutoMode(): void;
  exitAutoMode(): void;
  closeNowPlaying(): void;
  /** Go to Discover's search field and put the cursor in it. */
  focusSearch(): void;
}

const NON_TEXT_INPUT_TYPES = new Set([
  'button',
  'checkbox',
  'color',
  'file',
  'image',
  'radio',
  'range',
  'reset',
  'submit',
]);

/** Surfaces where a keystroke is text, not a command. */
function isTextEntry(el: HTMLElement | null): boolean {
  if (!el) return false;
  return el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.isContentEditable;
}

/**
 * Editable text controls (`<textarea>`, contenteditable, or text-like `<input>`)
 * that own Escape while typing, excluding non-text inputs such as `<input type="range">`.
 *
 * Player Escape layering across components:
 * 1. `OverlayOutlet` (window capture)
 * 2. Compact dock volume popover (`PlayerCompactDock`, document capture while open —
 *    closes passively without preventing default when Escape starts in an external editable text control)
 * 3. Compact lyrics (`PlayerSurface`, document bubble) / wide desktop lyrics (`PlayerStage`,
 *    document bubble) — skipped on editable text controls
 * 4. Global shortcut handler (`createShortcutHandler`, window bubble)
 */
export function isEditableTextControl(el: HTMLElement | null): boolean {
  if (!el) return false;
  if (el.tagName === 'TEXTAREA' || el.isContentEditable) return true;
  if (el.tagName !== 'INPUT') return false;
  const type = ((el as HTMLInputElement).type || 'text').toLowerCase();
  return !NON_TEXT_INPUT_TYPES.has(type);
}

/**
 * Controls that consume Space/Enter themselves. Anything focusable and
 * clickable qualifies: letting the native activation through is always more
 * correct than guessing what the user meant.
 */
function isActivatable(el: HTMLElement | null): boolean {
  if (!el) return false;
  if (el.tagName === 'BUTTON' || el.tagName === 'A' || el.tagName === 'SELECT') return true;
  const role = el.getAttribute('role');
  return role === 'button' || role === 'link' || role === 'option' || role === 'checkbox';
}

/**
 * Build the global `keydown` listener.
 *
 * `getContext` is read per event so the handler never holds a stale snapshot of
 * a sheet that has since closed.
 */
export function createShortcutHandler(
  getContext: () => ShortcutContext,
  actions: ShortcutActions,
): (event: KeyboardEvent) => void {
  return (e: KeyboardEvent): void => {
    // Someone closer to the source already claimed it (a sheet's Escape, a
    // menu's arrow navigation).
    if (e.defaultPrevented) return;
    // Modifier combinations belong to the OS and the browser, not to us.
    if (e.ctrlKey || e.metaKey || e.altKey) return;

    const el = e.target as HTMLElement | null;
    if (isTextEntry(el)) return;

    const ctx = getContext();

    // `/` is the web's "search" key (YouTube, GitHub, Gmail). Matched by the
    // character, not the key position: it sits on Shift+7 on Spanish and German
    // layouts. A modal dialog keeps it — its trapped focus is the target — so
    // a pending confirmation is never navigated away from.
    if (e.key === '/') {
      if (el?.closest('[aria-modal="true"]')) return;
      e.preventDefault(); // Firefox would open Quick Find
      actions.focusSearch();
      return;
    }

    if (e.code === 'Space') {
      if (isActivatable(el)) return; // the focused control owns Space
      e.preventDefault(); // otherwise the page scrolls
      actions.togglePlay();
      return;
    }

    if (e.key === 'Escape') {
      // The unified player surface can be dismissed without stopping Auto.
      // Choosing Now Playing (or starting another context) is what hands control
      // back; Escape only returns to the app.
      if (ctx.nowPlayingOpen) actions.closeNowPlaying();
      return;
    }

    switch (e.code) {
      case 'ArrowRight':
        e.preventDefault();
        if (e.shiftKey) {
          actions.next();
        } else {
          actions.seekBy(SEEK_STEP_SEC);
        }
        return;
      case 'ArrowLeft':
        e.preventDefault();
        if (e.shiftKey) actions.prev();
        else actions.seekBy(-SEEK_STEP_SEC);
        return;
      // Volume rides Shift+Arrow so the bare Up/Down keys still scroll the
      // list the user is looking at — unless the pointer rests on a volume
      // control, which says what the user means to change. Left/Right keep
      // seeking either way.
      case 'ArrowUp':
        if (!e.shiftKey && !ctx.volumeHovered) return;
        e.preventDefault();
        actions.nudgeVolume(VOLUME_STEP);
        return;
      case 'ArrowDown':
        if (!e.shiftKey && !ctx.volumeHovered) return;
        e.preventDefault();
        actions.nudgeVolume(-VOLUME_STEP);
        return;
    }

    if (e.shiftKey) return; // letter shortcuts are unshifted

    switch (e.key.toLowerCase()) {
      case 'k': // the video-player convention, alongside Space
        actions.togglePlay();
        return;
      case 'm':
        actions.toggleMute();
        return;
      case 'f':
        actions.toggleFavourite();
        return;
      case 's':
        actions.toggleShuffle();
        return;
      case 'r':
        actions.cycleRepeat();
        return;
      case 'a':
        // Auto Mode is a Now Playing affordance; binding it globally would fire
        // while the user is browsing with no idea what changed.
        if (!ctx.nowPlayingOpen || !ctx.autoModeAvailable) return;
        if (ctx.autoModeActive) actions.exitAutoMode();
        else actions.enterAutoMode();
        return;
    }
  };
}
