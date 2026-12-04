import { createRoot, createSignal } from 'solid-js';
import { afterEach, expect, it, vi } from 'vitest';
import { createCollectionArtwork } from './collectionArtwork';

afterEach(() => vi.unstubAllGlobals());

it('admits only active rows intersecting the scrollport, even when the mounted window is unchanged', () => {
  createRoot(dispose => {
    const [offset, setOffset] = createSignal(0);
    const rows = [
      { index: 0, start: 500, end: 550 },
      { index: 1, start: 560, end: 610 },
      { index: 10, start: 1000, end: 1050 },
    ];
    const slot = createCollectionArtwork({ fast: () => false, lastMovement: () => 0 }, () => rows, offset, () => 100);
    const [active, setActive] = createSignal(true);
    const slots = rows.map(row => slot(() => row.index, active));
    const visible = () => slots.map(slot => slot.visible());

    expect(visible()).toEqual([false, false, false]);
    setOffset(400);
    expect(visible()).toEqual([false, false, false]);
    setOffset(401);
    expect(visible()).toEqual([true, false, false]);
    setOffset(550);
    expect(visible()).toEqual([false, true, false]);
    setActive(false);
    expect(visible()).toEqual([false, false, false]);
    dispose();
  });
});

it('keeps the fling budget between scroll events and drains the destination after movement pauses', () => {
  const frames: FrameRequestCallback[] = [];
  vi.stubGlobal('requestAnimationFrame', (callback: FrameRequestCallback) => frames.push(callback));
  const cancelFrame = vi.fn();
  vi.stubGlobal('cancelAnimationFrame', cancelFrame);
  createRoot(dispose => {
    let lastMovement = 0;
    const slot = createCollectionArtwork({ fast: () => true, lastMovement: () => lastMovement }, () => [], () => 0, () => 0);
    const { enqueue } = slot(() => 0, () => true);
    const started: number[] = [];
    for (let index = 0; index < 12; index += 1) {
      const cancel = enqueue(() => started.push(index));
      if (index === 1) cancel?.();
    }

    const frame = (time: number) => frames.shift()!(time);
    frame(0);
    frame(8);
    lastMovement = 16;
    frame(16);
    frame(24);
    expect(started).toEqual([0]);
    lastMovement = 32;
    frame(32);
    frame(48);
    expect(started).toEqual([0, 2]);
    frame(64);
    expect(started).toEqual([0, 2, 3, 4, 5, 6, 7, 8]);
    dispose();
    expect(cancelFrame).toHaveBeenCalledOnce();
  });
});
