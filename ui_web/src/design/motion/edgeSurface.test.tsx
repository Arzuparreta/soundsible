import { createSignal } from 'solid-js';
import { describe, expect, it, vi } from 'vitest';
import { render } from '@solidjs/testing-library';
import { createEdgeSurface } from './edgeSurface';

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

function attachMockAnimate(element: HTMLElement) {
  Object.defineProperty(element, 'offsetHeight', { value: 600, configurable: true });
  Object.defineProperty(element, 'offsetWidth', { value: 320, configurable: true });
  element.style.setProperty('--motion-surface-enter-duration', '300ms');
  element.style.setProperty('--motion-surface-enter-easing', 'ease-out');
  element.style.setProperty('--motion-surface-exit-duration', '260ms');
  element.style.setProperty('--motion-surface-exit-easing', 'ease-out');
  element.style.setProperty('--motion-surface-settle-duration', '200ms');
  element.style.setProperty('--motion-surface-settle-easing', 'ease-out');

  const animations: Array<{ finish: () => void; cancel: ReturnType<typeof vi.fn>; keyframes: Keyframe[] }> = [];
  const animate = vi.fn((keyframes: Keyframe[]) => {
    let finish!: () => void;
    const finished = new Promise<void>((resolve) => { finish = resolve; });
    const cancel = vi.fn();
    animations.push({ finish, cancel, keyframes });
    return { cancel, finished };
  });
  element.animate = animate as unknown as typeof element.animate;
  return { animate, animations };
}

describe('createEdgeSurface', () => {
  it('runs enter and exit transitions and exposes symmetric lifecycle state', async () => {
    const [open, setOpen] = createSignal(false);
    const events: string[] = [];
    let surface!: ReturnType<typeof createEdgeSurface>;
    let node!: HTMLDivElement;

    render(() => {
      surface = createEdgeSurface({
        edge: 'down',
        open,
        swipeExcluded: 'input',
        onDismiss: () => setOpen(false),
        onEnterStart: () => events.push('enter-start'),
        onEntered: () => events.push(`entered:${surface.settled()}`),
        onExitStart: () => events.push('exit-start'),
        onExited: () => events.push(`exited:${surface.closing()}`),
      });
      return <div ref={(el) => { node = el; surface.ref(el); }} />;
    });

    const { animations } = attachMockAnimate(node);
    expect(surface.phase()).toBe('closed');
    expect(surface.settled()).toBe(false);

    setOpen(true);
    expect(surface.phase()).toBe('entering');
    expect(surface.animating()).toBe(true);
    expect(surface.settled()).toBe(false);
    expect(animations).toHaveLength(1);
    expect(animations[0].keyframes).toEqual([
      { transform: 'translateY(100%)' },
      { transform: 'translateY(0px)' },
    ]);

    animations[0].finish();
    await Promise.resolve();
    expect(surface.phase()).toBe('open');
    expect(surface.settled()).toBe(true);
    expect(surface.animating()).toBe(false);
    // onEntered runs before settled flips true so callers can move focus before occlusion.
    expect(events).toEqual(['enter-start', 'entered:false']);

    setOpen(false);
    expect(surface.phase()).toBe('exiting');
    expect(surface.closing()).toBe(true);
    expect(surface.settled()).toBe(false);
    expect(animations).toHaveLength(2);
    expect(animations[1].keyframes).toEqual([
      { transform: 'translateY(0px)' },
      { transform: 'translateY(100%)' },
    ]);

    animations[1].finish();
    await Promise.resolve();
    expect(surface.phase()).toBe('closed');
    expect(surface.closing()).toBe(false);
    expect(events).toEqual(['enter-start', 'entered:false', 'exit-start', 'exited:false']);
  });

  it('reverses an in-flight exit from the painted transform', () => {
    const [open, setOpen] = createSignal(true);
    let surface!: ReturnType<typeof createEdgeSurface>;
    let node!: HTMLDivElement;

    render(() => {
      surface = createEdgeSurface({
        edge: 'down',
        open,
        swipeExcluded: 'input',
        onDismiss: () => setOpen(false),
      });
      return <div ref={(el) => { node = el; surface.ref(el); }} />;
    });

    const { animations } = attachMockAnimate(node);
    setOpen(false);
    expect(animations).toHaveLength(1);

    const styleSpy = vi.spyOn(window, 'getComputedStyle').mockImplementation((target) => {
      const style = Object.create(CSSStyleDeclaration.prototype) as CSSStyleDeclaration;
      return new Proxy(style, {
        get(_obj, prop) {
          if (prop === 'transform') return 'matrix(1, 0, 0, 1, 0, 180)';
          if (prop === 'getPropertyValue') {
            return (name: string) => (target as HTMLElement).style.getPropertyValue(name);
          }
          return '';
        },
      });
    });

    try {
      setOpen(true);
    } finally {
      styleSpy.mockRestore();
    }

    expect(animations[0].cancel).toHaveBeenCalledOnce();
    expect(animations).toHaveLength(2);
    expect(animations[1].keyframes).toEqual([
      { transform: 'matrix(1, 0, 0, 1, 0, 180)' },
      { transform: 'translateY(0px)' },
    ]);
    expect(surface.phase()).toBe('entering');
  });

  it('animates mounted edge surfaces on mount and hands swipe release to exit', async () => {
    const [open, setOpen] = createSignal(true);
    const onExited = vi.fn();
    let surface!: ReturnType<typeof createEdgeSurface>;
    let node!: HTMLDivElement;

    const protoAnimate = HTMLElement.prototype.animate;
    const animations: Array<{ finish: () => void; cancel: ReturnType<typeof vi.fn>; keyframes: Keyframe[] }> = [];
    HTMLElement.prototype.animate = vi.fn(function animate(this: HTMLElement, keyframes: Keyframe[]) {
      let finish!: () => void;
      const finished = new Promise<void>((resolve) => { finish = resolve; });
      const cancel = vi.fn();
      animations.push({ finish, cancel, keyframes });
      return { cancel, finished } as unknown as Animation;
    }) as unknown as typeof HTMLElement.prototype.animate;

    try {
      render(() => {
        surface = createEdgeSurface({
          edge: 'left',
          open,
          animateOnMount: () => true,
          swipeExcluded: 'input',
          swipeDistance: 64,
          onDismiss: () => setOpen(false),
          onExited,
        });
        return (
          <div
            style={{
              '--motion-surface-enter-duration': '300ms',
              '--motion-surface-enter-easing': 'ease-out',
              '--motion-surface-exit-duration': '260ms',
              '--motion-surface-exit-easing': 'ease-out',
            }}
            ref={(el) => {
              node = el;
              Object.defineProperty(el, 'offsetWidth', { value: 320, configurable: true });
              surface.ref(el);
            }}
          />
        );
      });

      expect(surface.phase()).toBe('entering');
      expect(animations).toHaveLength(1);
      expect(animations[0].keyframes).toEqual([
        { transform: 'translateX(calc(-1 * 100%))' },
        { transform: 'translateX(calc(-1 * 0px))' },
      ]);

      animations[0].finish();
      await Promise.resolve();
      expect(surface.settled()).toBe(true);

      // Drag left past threshold: exit continues from the released offset.
      node.dispatchEvent(touch('touchstart', 200, 100));
      node.dispatchEvent(touch('touchmove', 160, 100));
      node.dispatchEvent(touch('touchmove', 80, 100));
      node.dispatchEvent(touch('touchend', 80, 100));

      expect(open()).toBe(false);
      expect(surface.closing()).toBe(true);
      expect(animations).toHaveLength(2);
      expect(animations[1].keyframes).toEqual([
        { transform: 'translateX(calc(-1 * 120px))' },
        { transform: 'translateX(calc(-1 * 100%))' },
      ]);

      animations[1].finish();
      await Promise.resolve();
      expect(onExited).toHaveBeenCalledOnce();
      expect(surface.phase()).toBe('closed');
    } finally {
      HTMLElement.prototype.animate = protoAnimate;
    }
  });

  it('lets a drag take over mid-entrance and settles back into the open phase', async () => {
    const [open, setOpen] = createSignal(false);
    const onEntered = vi.fn();
    let surface!: ReturnType<typeof createEdgeSurface>;
    let node!: HTMLDivElement;

    render(() => {
      surface = createEdgeSurface({
        edge: 'down',
        open,
        swipeExcluded: 'input',
        onDismiss: () => setOpen(false),
        onEntered,
      });
      return <div ref={(el) => { node = el; surface.ref(el); }} />;
    });

    const { animations } = attachMockAnimate(node);
    setOpen(true);
    expect(animations).toHaveLength(1);
    expect(surface.phase()).toBe('entering');

    // Short drag interrupts the entrance and snaps back.
    node.dispatchEvent(touch('touchstart', 100, 100));
    node.dispatchEvent(touch('touchmove', 100, 125));
    expect(animations[0].cancel).toHaveBeenCalledOnce();
    expect(surface.dragging()).toBe(true);

    node.dispatchEvent(touch('touchend', 100, 125));
    expect(animations).toHaveLength(2);
    expect(animations[1].keyframes).toEqual([
      { transform: 'translateY(25px)' },
      { transform: 'translateY(0px)' },
    ]);

    animations[1].finish();
    await Promise.resolve();
    expect(surface.dragging()).toBe(false);
    expect(surface.settled()).toBe(true);
    expect(onEntered).toHaveBeenCalledOnce();
  });
});
