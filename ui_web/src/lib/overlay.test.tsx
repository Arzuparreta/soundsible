import { createSignal, onCleanup } from 'solid-js';
import { afterEach, describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@solidjs/testing-library';
import { OverlayOutlet, openOverlay, dismissTopOverlay } from './overlay';
import { setMediaQuery } from '../test-setup';

// The reason this whole rewrite exists: overlays must leave zero orphaned DOM
// when closed. The legacy player document.body.appendChild'd modals and forgot
// them. Here every overlay lives in one reactive registry behind a single
// <Portal>, so closing disposes the DOM. These tests lock that in.
describe('overlay manager (anti-leak)', () => {
  it('claims Escape before workspace shortcuts and dismisses only the top surface', () => {
    const workspaceKey = vi.fn();
    window.addEventListener('keydown', workspaceKey);
    try {
      render(() => <OverlayOutlet />);
      openOverlay(() => <p>Underlying dialog</p>);
      openOverlay(() => <p>Top menu</p>, { variant: 'popover' });
      fireEvent.keyDown(window, { key: 'Escape' });
      expect(screen.queryByText('Top menu')).not.toBeInTheDocument();
      expect(screen.getByText('Underlying dialog')).toBeInTheDocument();
      expect(workspaceKey).not.toHaveBeenCalled();
    } finally {
      window.removeEventListener('keydown', workspaceKey);
    }
  });
  it('builds a surface once, however the data its setup read changes', () => {
    const [title, setTitle] = createSignal('First');
    let builds = 0, cleanups = 0;
    render(() => <OverlayOutlet />);
    openOverlay(() => { builds++; onCleanup(() => cleanups++); const initial = title(); return <input aria-label="Title" value={initial} />; });
    setTitle('Second');
    expect(builds).toBe(1);
    expect(cleanups).toBe(0);
    expect(screen.getByLabelText('Title')).toHaveValue('First');
    dismissTopOverlay();
  });
  it('mounts overlay content, then removes every node on close', async () => {
    render(() => <OverlayOutlet />);
    expect(screen.queryByText('Leak check')).toBeNull();

    const close = openOverlay(() => <p>Leak check</p>);
    expect(await screen.findByText('Leak check')).toBeInTheDocument();
    expect(document.querySelector('[role="dialog"]')).not.toBeNull();

    close();
    await waitFor(() => expect(screen.queryByText('Leak check')).toBeNull());
    // No orphaned dialog/scrim left in the document.
    expect(document.querySelector('[role="dialog"]')).toBeNull();
  });

  it('dismisses the top dismissable overlay on Escape', async () => {
    render(() => <OverlayOutlet />);
    openOverlay(() => <p>Esc me</p>);
    expect(await screen.findByText('Esc me')).toBeInTheDocument();

    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => expect(screen.queryByText('Esc me')).toBeNull());
  });

  it('keeps a non-dismissable overlay open on Escape', async () => {
    render(() => <OverlayOutlet />);
    const close = openOverlay(() => <p>Sticky</p>, { dismissable: false });
    expect(await screen.findByText('Sticky')).toBeInTheDocument();

    fireEvent.keyDown(window, { key: 'Escape' });
    await new Promise((r) => setTimeout(r, 10));
    expect(screen.queryByText('Sticky')).toBeInTheDocument();

    close(); // don't leak into the next test
    await waitFor(() => expect(screen.queryByText('Sticky')).toBeNull());
  });

  it('stacks a dialog opened from inside a window above it, and only closes that one', async () => {
    // The reason the settings window is an entry in this registry rather than a
    // portal of its own: settings content opens confirm/prompt/password
    // dialogs, and a second portal at the same z-index would stack by DOM order
    // instead of by open order. Here the last one opened is the one Escape gets.
    render(() => <OverlayOutlet />);
    openOverlay(() => <p>Window body</p>, { variant: 'window', ariaLabel: 'Window' });
    expect(await screen.findByText('Window body')).toBeInTheDocument();

    openOverlay(() => <p>Nested confirm</p>, { ariaLabel: 'Confirm' });
    expect(await screen.findByText('Nested confirm')).toBeInTheDocument();

    const dialogs = document.querySelectorAll('[role="dialog"]');
    expect([...dialogs].map((dialog) => dialog.getAttribute('aria-label'))).toEqual([
      'Window',
      'Confirm',
    ]);

    fireEvent.keyDown(window, { key: 'Escape' });

    await waitFor(() => expect(screen.queryByText('Nested confirm')).toBeNull());
    expect(screen.queryByText('Window body')).toBeInTheDocument();

    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => expect(screen.queryByText('Window body')).toBeNull());
  });

  it('marks the surface so a window can be sized differently from a sheet', async () => {
    render(() => <OverlayOutlet />);
    const close = openOverlay(() => <p>Windowed</p>, { variant: 'window' });

    expect(await screen.findByText('Windowed')).toBeInTheDocument();
    expect(document.querySelector('[role="dialog"]')).toHaveAttribute('data-variant', 'window');

    close();
    await waitFor(() => expect(screen.queryByText('Windowed')).toBeNull());
  });

  it('defaults to the sheet surface', async () => {
    render(() => <OverlayOutlet />);
    const close = openOverlay(() => <p>Sheeted</p>);

    expect(await screen.findByText('Sheeted')).toBeInTheDocument();
    expect(document.querySelector('[role="dialog"]')).toHaveAttribute('data-variant', 'sheet');

    close();
    await waitFor(() => expect(screen.queryByText('Sheeted')).toBeNull());
  });

  it('returns focus to the control that opened a dismissed overlay', async () => {
    const trigger = document.createElement('button');
    document.body.append(trigger);
    trigger.focus();
    render(() => <OverlayOutlet />);
    openOverlay(() => <button type="button">Inside</button>, { ariaLabel: 'Focus check' });

    expect(await screen.findByRole('dialog', { name: 'Focus check' })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole('button', { name: 'Inside' })).toHaveFocus());

    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => expect(trigger).toHaveFocus());
    trigger.remove();
  });
});

/** jsdom has no touch input, so the gesture is fed the shape it reads: an
    identified touch on `touches`, and the same one on `changedTouches`. */
function touch(type: 'touchstart' | 'touchmove' | 'touchend', x: number, y: number) {
  const event = new Event(type, { bubbles: true, cancelable: true });
  const point = { clientX: x, clientY: y, identifier: 1 };
  const list = { length: 1, item: () => point };
  Object.defineProperty(event, 'touches', {
    value: type === 'touchend' ? { length: 0, item: () => null } : list,
  });
  Object.defineProperty(event, 'changedTouches', { value: list });
  return event;
}

function drag(target: Element, dx: number, dy: number) {
  target.dispatchEvent(touch('touchstart', 200, 200));
  target.dispatchEvent(touch('touchmove', 200 + dx / 4, 200 + dy / 4));
  target.dispatchEvent(touch('touchmove', 200 + dx, 200 + dy));
  target.dispatchEvent(touch('touchend', 200 + dx, 200 + dy));
}

const sheet = () => document.querySelector('[role="dialog"]')!;
const MOBILE = '(max-width: 1023px)';

/* The sheet has always drawn a grabber. These lock in that it now means
   something — and, just as importantly, that it means nothing where the surface
   is not against an edge or is not dismissable at all. */
describe('drag to dismiss', () => {
  afterEach(() => setMediaQuery(MOBILE, false));

  it('closes a bottom sheet dragged downwards', async () => {
    setMediaQuery(MOBILE, true);
    render(() => <OverlayOutlet />);
    openOverlay(() => <p>Swipe me</p>);
    expect(await screen.findByText('Swipe me')).toBeInTheDocument();

    drag(sheet(), 0, 160);
    await waitFor(() => expect(screen.queryByText('Swipe me')).toBeNull());
  });

  it('closes a left drawer dragged towards the edge it came from', async () => {
    setMediaQuery(MOBILE, true);
    render(() => <OverlayOutlet />);
    openOverlay(() => <p>Drawer</p>, { variant: 'drawer' });
    expect(await screen.findByText('Drawer')).toBeInTheDocument();

    drag(sheet(), -160, 0);
    await waitFor(() => expect(screen.queryByText('Drawer')).toBeNull());
  });

  it('keeps a drawer dragged further open, and a sheet dragged upwards', async () => {
    setMediaQuery(MOBILE, true);
    render(() => <OverlayOutlet />);
    const closeDrawer = openOverlay(() => <p>Drawer</p>, { variant: 'drawer' });
    expect(await screen.findByText('Drawer')).toBeInTheDocument();
    drag(sheet(), 160, 0);
    await new Promise((r) => setTimeout(r, 20));
    expect(screen.queryByText('Drawer')).toBeInTheDocument();
    closeDrawer();

    openOverlay(() => <p>Upwards</p>);
    expect(await screen.findByText('Upwards')).toBeInTheDocument();
    drag(sheet(), 0, -160);
    await new Promise((r) => setTimeout(r, 20));
    expect(screen.queryByText('Upwards')).toBeInTheDocument();
  });

  it('leaves a full-screen window and a non-dismissable sheet alone', async () => {
    setMediaQuery(MOBILE, true);
    render(() => <OverlayOutlet />);
    const closeWindow = openOverlay(() => <p>Settings</p>, { variant: 'window' });
    expect(await screen.findByText('Settings')).toBeInTheDocument();
    drag(sheet(), 0, 160);
    await new Promise((r) => setTimeout(r, 20));
    expect(screen.queryByText('Settings')).toBeInTheDocument();
    closeWindow();

    openOverlay(() => <p>Sticky</p>, { dismissable: false });
    expect(await screen.findByText('Sticky')).toBeInTheDocument();
    drag(sheet(), 0, 160);
    await new Promise((r) => setTimeout(r, 20));
    expect(screen.queryByText('Sticky')).toBeInTheDocument();
  });

  it('does not arm where the sheet is a centred card', async () => {
    setMediaQuery(MOBILE, false);
    render(() => <OverlayOutlet />);
    openOverlay(() => <p>Desktop card</p>);
    expect(await screen.findByText('Desktop card')).toBeInTheDocument();

    drag(sheet(), 0, 160);
    await new Promise((r) => setTimeout(r, 20));
    expect(screen.queryByText('Desktop card')).toBeInTheDocument();
  });

  it('drives mobile sheet entrance and swipe exit through the shared edge-surface primitive', async () => {
    setMediaQuery(MOBILE, true);
    const protoAnimate = HTMLElement.prototype.animate;
    const runs: Array<{ finish: () => void; cancel: ReturnType<typeof vi.fn>; keyframes: Keyframe[] }> = [];
    HTMLElement.prototype.animate = vi.fn(function animate(this: HTMLElement, keyframes: Keyframe[]) {
      let finish!: () => void;
      const finished = new Promise<void>((resolve) => { finish = resolve; });
      const cancel = vi.fn();
      runs.push({ finish, cancel, keyframes });
      return { cancel, finished } as unknown as Animation;
    }) as unknown as typeof HTMLElement.prototype.animate;

    const prevEnter = document.documentElement.style.getPropertyValue('--motion-surface-enter-duration');
    const prevExit = document.documentElement.style.getPropertyValue('--motion-surface-exit-duration');
    document.documentElement.style.setProperty('--motion-surface-enter-duration', '300ms');
    document.documentElement.style.setProperty('--motion-surface-exit-duration', '260ms');

    try {
      render(() => <OverlayOutlet />);
      openOverlay(() => <p>Animated sheet</p>);
      expect(await screen.findByText('Animated sheet')).toBeInTheDocument();

      expect(runs).toHaveLength(1);
      expect(runs[0].keyframes).toEqual([
        { transform: 'translateY(100%)' },
        { transform: 'translateY(0px)' },
      ]);

      runs[0].finish();
      await Promise.resolve();

      const dialog = sheet() as HTMLElement;
      Object.defineProperty(dialog, 'offsetHeight', { value: 400, configurable: true });
      drag(dialog, 0, 160);

      expect(runs).toHaveLength(2);
      expect(runs[1].keyframes).toEqual([
        { transform: 'translateY(160px)' },
        { transform: 'translateY(100%)' },
      ]);
      expect(dialog.parentElement).toHaveAttribute('data-dismissing');

      runs[1].finish();
      await waitFor(() => expect(screen.queryByText('Animated sheet')).toBeNull());
    } finally {
      HTMLElement.prototype.animate = protoAnimate;
      document.documentElement.style.setProperty('--motion-surface-enter-duration', prevEnter);
      document.documentElement.style.setProperty('--motion-surface-exit-duration', prevExit);
    }
  });
});


describe('history-backed overlay feedback', () => {
  it('keeps the previous page covered until popstate commits the selection', async () => {
    const back = vi.spyOn(window.history, 'back').mockImplementation(() => {});
    const navigate = vi.fn();
    render(() => <OverlayOutlet />);
    openOverlay(close => <button onClick={() => close(navigate)}>Choose artists</button>, { history: true, ariaLabel: 'Pending navigation' });
    fireEvent.click(screen.getByText('Choose artists'));
    expect(screen.getByRole('dialog', { name: 'Pending navigation' })).toBeInTheDocument();
    // A delayed browser history traversal must not reveal the old page.
    await new Promise<void>(resolve => requestAnimationFrame(() => resolve()));
    expect(screen.getByRole('dialog', { name: 'Pending navigation' })).toBeInTheDocument();
    expect(back).toHaveBeenCalledOnce();
    expect(navigate).not.toHaveBeenCalled();
    window.dispatchEvent(new PopStateEvent('popstate'));
    await Promise.resolve();
    expect(navigate).toHaveBeenCalledOnce();
    expect(screen.queryByRole('dialog', { name: 'Pending navigation' })).toBeNull();
    window.dispatchEvent(new PopStateEvent('popstate'));
    expect(navigate).toHaveBeenCalledOnce();
    back.mockRestore();
    window.history.replaceState(null, '');
  });
});

describe('system Back overlay ownership', () => {
  it('consumes a protected top modal and then closes only the top dismissable layer', async () => {
    render(() => <OverlayOutlet />);
    const closeWindow = openOverlay(() => <p>Underlying window</p>);
    const closeProtected = openOverlay(() => <p>Pending confirmation</p>, { dismissable: false });
    expect(dismissTopOverlay()).toBe(true);
    expect(screen.getByText('Pending confirmation')).toBeInTheDocument();
    expect(screen.getByText('Underlying window')).toBeInTheDocument();
    closeProtected(); await Promise.resolve();
    expect(dismissTopOverlay()).toBe(true);
    await waitFor(() => expect(screen.queryByText('Underlying window')).toBeNull());
    expect(dismissTopOverlay()).toBe(false); closeWindow();
  });
  it('uses the existing history close instead of navigating the surface underneath', async () => {
    const back = vi.spyOn(window.history, 'back').mockImplementation(() => {});
    try {
      render(() => <OverlayOutlet />);
      openOverlay(() => <p>History window</p>, { history: true });
      expect(dismissTopOverlay()).toBe(true); expect(back).toHaveBeenCalledOnce();
      expect(screen.queryByText('History window')).toBeNull();
      window.dispatchEvent(new PopStateEvent('popstate'));
      expect(dismissTopOverlay()).toBe(false);
    } finally { back.mockRestore(); window.history.replaceState(null, ''); }
  });
});

it('releases modal scopes and history listeners when its single outlet unmounts', async () => {
  const back = vi.spyOn(window.history, 'back').mockImplementation(() => {});
  const disposed = vi.fn();
  const view = render(() => <OverlayOutlet />);
  openOverlay(() => { onCleanup(disposed); return <p>Owned window</p>; }, { history: true, dismissable: false });
  expect(await screen.findByText('Owned window')).toBeInTheDocument();
  view.unmount(); expect(disposed).toHaveBeenCalledOnce(); expect(back).not.toHaveBeenCalled();
  window.dispatchEvent(new PopStateEvent('popstate')); expect(dismissTopOverlay()).toBe(false);
  back.mockRestore(); window.history.replaceState(null, '');
});
