import { createRoot, createSignal } from 'solid-js';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  BLUR_REFERENCE_EDGE,
  MAX_BACKDROP_EDGE,
  createStageBackdrops,
  rasterizeStageBackdrop,
  resetStageBackdropCacheForTests,
  stageArtwork,
} from './stageBackdrop';

beforeEach(() => {
  resetStageBackdropCacheForTests();
  vi.restoreAllMocks();
});

describe('createStageBackdrops', () => {
  it('alternates slots on cover change and preserves reference when unchanged', () => {
    createRoot((dispose) => {
      const [src, setSrc] = createSignal('/cover-a.jpg');
      const artwork = (url: string) => stageArtwork(url, 'test');
      const slots = createStageBackdrops(() => artwork(src()));

      expect(slots()).toEqual({ first: artwork('/cover-a.jpg'), second: undefined, active: 'first' });

      setSrc('/cover-a.jpg');
      expect(slots()).toEqual({ first: artwork('/cover-a.jpg'), second: undefined, active: 'first' });

      setSrc('/cover-b.jpg');
      expect(slots()).toEqual({ first: artwork('/cover-a.jpg'), second: artwork('/cover-b.jpg'), active: 'second' });

      setSrc('/cover-c.jpg');
      expect(slots()).toEqual({ first: artwork('/cover-c.jpg'), second: artwork('/cover-b.jpg'), active: 'first' });

      dispose();
    });
  });

  it('parses artwork URLs without relying on URL.canParse (Chromium < 120)', () => {
    const originalCanParse = URL.canParse;
    Object.defineProperty(URL, 'canParse', { value: undefined, configurable: true });
    try {
      expect(stageArtwork('/api/static/cover/t1', 'test')?.src).toBe('/api/static/cover/t1');
      expect(stageArtwork('http://[::1', 'test')).toBeUndefined();
      expect(stageArtwork('', 'test')).toBeUndefined();
    } finally {
      Object.defineProperty(URL, 'canParse', { value: originalCanParse, configurable: true });
    }
  });
});

describe('rasterizeStageBackdrop', () => {
  it('rasterizes once per (src, filter) across multiple consumers and scales blur', () => {
    const drawImage = vi.fn();
    const fakeContext = {
      filter: 'none',
      drawImage,
    } as unknown as CanvasRenderingContext2D;

    const createElement = document.createElement.bind(document);
    vi.spyOn(document, 'createElement').mockImplementation((tag: string) => {
      const element = createElement(tag);
      if (tag === 'canvas') {
        vi.spyOn(element as HTMLCanvasElement, 'getContext').mockReturnValue(fakeContext);
      }
      return element;
    });

    const image = { naturalWidth: 640, naturalHeight: 640, currentSrc: '/cover-a.jpg' } as HTMLImageElement;
    const darkFilter = 'blur(62px) saturate(1.42) brightness(0.5)';

    const first = rasterizeStageBackdrop(stageArtwork('/cover-a.jpg', 'test')!, image, darkFilter);
    const second = rasterizeStageBackdrop(stageArtwork('/cover-a.jpg', 'test')!, image, darkFilter);

    expect(first).not.toBeNull();
    expect(second).toBe(first);
    expect(drawImage).toHaveBeenCalledTimes(1);
    const expectedBlur = (62 * (MAX_BACKDROP_EDGE / BLUR_REFERENCE_EDGE)).toFixed(2);
    expect(first!.scaledFilter).toBe(`blur(${expectedBlur}px) saturate(1.42) brightness(0.5)`);

    const lightFilter = 'blur(64px) saturate(1.85) brightness(1.22)';
    const third = rasterizeStageBackdrop(stageArtwork('/cover-a.jpg', 'test')!, image, lightFilter);
    expect(third).not.toBeNull();
    expect(third).not.toBe(first);
    expect(drawImage).toHaveBeenCalledTimes(2);
  });

  it('skips rasterization when filter is none', () => {
    const image = { naturalWidth: 640, naturalHeight: 640, currentSrc: '/cover-a.jpg' } as HTMLImageElement;
    expect(rasterizeStageBackdrop(stageArtwork('/cover-a.jpg', 'test')!, image, 'none')).toBeNull();
    expect(rasterizeStageBackdrop(stageArtwork('/cover-a.jpg', 'test')!, image, '')).toBeNull();
  });
});
