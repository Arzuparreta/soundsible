import { createRoot, createSignal } from 'solid-js';
import { afterEach, expect, it, vi } from 'vitest';
import { createCollectionArtwork } from './collectionArtwork';

afterEach(() => vi.unstubAllGlobals());

it('prioritizes the exact viewport even during a fling and anticipates in the scroll direction', () => {
  createRoot(dispose => {
    const [fast, setFast] = createSignal(false);
    const artwork = createCollectionArtwork({ fast, lastScroll: () => 0 }, 2);
    const [active, setActive] = createSignal(true);
    const slots = [8, 9, 10, 11, 12, 13, 14].map(index => artwork.slot(() => index, active));
    const priorities = () => slots.map(slot => slot.priority());

    artwork.observeRange({ startIndex: 10, endIndex: 11 });
    expect(priorities()).toEqual(['offscreen', 'offscreen', 'visible', 'visible', 'ahead', 'ahead', 'offscreen']);
    setFast(true);
    expect(priorities()).toEqual(['offscreen', 'offscreen', 'visible', 'visible', 'offscreen', 'offscreen', 'offscreen']);
    artwork.observeRange({ startIndex: 9, endIndex: 10 });
    setFast(false);
    expect(priorities()).toEqual(['ahead', 'visible', 'visible', 'offscreen', 'offscreen', 'offscreen', 'offscreen']);
    setActive(false);
    expect(priorities()).toEqual(Array(7).fill('offscreen'));
    dispose();
  });
});

it('gives the moving viewport a frame budget ahead of bounded speculative work', () => {
  const frames: FrameRequestCallback[] = [];
  vi.stubGlobal('requestAnimationFrame', (callback: FrameRequestCallback) => frames.push(callback));
  vi.stubGlobal('cancelAnimationFrame', vi.fn());
  createRoot(dispose => {
    let lastScroll = 0;
    const artwork = createCollectionArtwork({ fast: () => true, lastScroll: () => lastScroll }, 4);
    artwork.observeRange({ startIndex: 0, endIndex: 8 });
    const slot = artwork.slot(() => 0, () => true);
    const started: number[] = [];
    const releases: Array<() => void> = [];
    const queue = (index: number) => slot.enqueue('ahead', release => {
      started.push(index);
      releases.push(release!);
    });
    const frame = (time = 64) => frames.shift()?.(time);

    queue(0);
    const cancel = queue(1);
    queue(2);
    queue(3);
    cancel();
    slot.enqueue('visible', () => started.push(-1));
    slot.enqueue('visible', () => started.push(-2));
    slot.enqueue('visible', () => started.push(-3));
    frame(0);
    expect(started).toEqual([-1]);
    lastScroll = 16;
    frame(16);
    expect(started).toEqual([-1]);
    lastScroll = 32;
    frame(32);
    expect(started).toEqual([-1, -2]);
    frame();
    expect(started).toEqual([-1, -2, -3, 0]);
    frame();
    expect(started).toEqual([-1, -2, -3, 0, 2]);
    expect(frames).toHaveLength(0);
    releases[0]();
    frame();
    expect(started).toEqual([-1, -2, -3, 0, 2, 3]);
    dispose();
  });
});
