import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { createPressHold, RELEASE_GRACE_MS } from './searchPress';

const pointer = (type: string, init: PointerEventInit = {}) => new PointerEvent(type, { pointerId: 1, button: 0, ...init });

beforeEach(() => { vi.useFakeTimers(); });
afterEach(() => { vi.useRealTimers(); });

it('applies a change at once while nothing is pressed', () => {
  const change = vi.fn();
  createPressHold().whenReleased(change);
  expect(change).toHaveBeenCalledOnce();
});

it.each(['pointerup', 'pointercancel'])('waits for %s and the click after it, then applies in order', (type) => {
  const hold = createPressHold();
  const applied: string[] = [];
  hold.press(pointer('pointerdown'));
  hold.whenReleased(() => applied.push('quick'));
  hold.whenReleased(() => applied.push('complete'));
  // Another finger lifting is not this one.
  window.dispatchEvent(pointer(type, { pointerId: 2 }));
  vi.advanceTimersByTime(1000);
  window.dispatchEvent(pointer(type));
  expect(applied).toEqual([]);
  vi.advanceTimersByTime(RELEASE_GRACE_MS);
  expect(applied).toEqual(['quick', 'complete']);
});

it('keeps waiting through a second press that starts within the grace', () => {
  const hold = createPressHold();
  const change = vi.fn();
  hold.press(pointer('pointerdown'));
  hold.whenReleased(change);
  window.dispatchEvent(pointer('pointerup'));
  hold.press(pointer('pointerdown'));
  vi.advanceTimersByTime(1000);
  expect(change).not.toHaveBeenCalled();
  hold.release();
  expect(change).toHaveBeenCalledOnce();
});

it('ignores the menu button and drops what waits when disposed', () => {
  const hold = createPressHold();
  const change = vi.fn();
  hold.press(pointer('pointerdown', { button: 2 }));
  hold.whenReleased(change);
  expect(change).toHaveBeenCalledOnce();
  hold.press(pointer('pointerdown'));
  hold.whenReleased(change);
  hold.dispose();
  expect(change).toHaveBeenCalledOnce();
});
