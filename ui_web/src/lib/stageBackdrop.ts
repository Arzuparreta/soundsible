import { createMemo, untrack } from 'solid-js';
import { mediaOrigin } from './config';
import { pageVisible } from './pageVisibility';
import { playerPlatform } from './playerPlatform';
import { user } from './session';
import { remoteStore } from '../stores/remoteLink';
import { player } from '../stores/player';
import { trackCoverUrl } from './media';

export const MAX_BACKDROP_EDGE = 240;
/** Nominal reference span used to normalize blur radii across sidebar and player panels. */
export const BLUR_REFERENCE_EDGE = 900;
const MAX_CACHE_ENTRIES = 4;

export interface StageArtwork {
  src: string;
  key: string;
  sampleKey?: string;
}

type BackdropSlot = 'first' | 'second';
const otherSlot: Record<BackdropSlot, BackdropSlot> = { first: 'second', second: 'first' };
export const backdropSlots = ['first', 'second'] as const;
type BackdropSlots = Record<BackdropSlot, StageArtwork | undefined> & { active: BackdropSlot };

export interface RasterizedBackdrop {
  canvas: HTMLCanvasElement;
  sourceFilter: string;
  scaledFilter: string;
  filterApplied: boolean;
}

const loadedImages = new Map<string, HTMLImageElement>();
const pendingImages = new Map<string, Promise<HTMLImageElement | null>>();
const bitmapCache = new Map<string, RasterizedBackdrop>();

function remember<K, V>(cache: Map<K, V>, key: K, value: V): V {
  if (cache.has(key)) cache.delete(key);
  else if (cache.size >= MAX_CACHE_ENTRIES) {
    const oldest = cache.keys().next().value;
    if (oldest !== undefined) cache.delete(oldest);
  }
  cache.set(key, value);
  return value;
}

function stageArtworkScope(): string {
  const platform = playerPlatform();
  return JSON.stringify([user()?.id, mediaOrigin(), platform?.origin(),
    remoteStore()?.remoteTarget() ?? platform?.remoteTarget?.()]);
}

function parseUrl(src: string, base: string): URL | null {
  try {
    return new URL(src, base);
  } catch {
    return null;
  }
}

export function stageArtwork(src: string | null | undefined, scope: string): StageArtwork | undefined {
  if (!src) return;
  const url = parseUrl(src, window.location.href);
  if (!url) return;
  const revision = url.pathname.includes('/api/static/cover/') ? url.searchParams.get('rev') : null;
  // Engine revisions include a per-track counter. The same bytes share a sample.
  const hash = /^([a-f0-9]{64})-\d+$/.exec(revision ?? '')?.[1];
  const key = JSON.stringify([scope, src]);
  return {
    src,
    key,
    sampleKey: revision?.startsWith('none-') ? undefined
      : hash ? JSON.stringify([scope, url.origin, url.searchParams.get('scope'), hash]) : key,
  };
}

export function currentStageArtwork(): StageArtwork | undefined {
  const track = player().playback.currentTrack;
  return stageArtwork(track && trackCoverUrl(track, 'thumb'), stageArtworkScope());
}

/** Alternate two backdrop slots without rebuilding a layer on every change. */
export function createStageBackdrops(source = currentStageArtwork): () => BackdropSlots {
  return createMemo<BackdropSlots>(previous => {
    const next = source();
    if (!previous) return { first: next, second: undefined, active: 'first' };
    if (next?.key === previous[previous.active]?.key) return previous;
    const active = otherSlot[previous.active];
    return { ...previous, [active]: next, active };
  });
}

export function getCachedStageImage({ key }: StageArtwork): HTMLImageElement | undefined {
  const image = loadedImages.get(key);
  return image && remember(loadedImages, key, image);
}

export function loadStageImage(artwork: StageArtwork): Promise<HTMLImageElement | null> {
  const cached = getCachedStageImage(artwork);
  if (cached) return Promise.resolve(cached);
  const { src, key } = artwork;
  const inflight = pendingImages.get(key);
  if (inflight) return inflight;

  const promise = new Promise<HTMLImageElement | null>((resolve) => {
    const finish = (image: HTMLImageElement | null) => {
      pendingImages.delete(key);
      if (image) remember(loadedImages, key, image);
      resolve(image);
    };
    function request(anonymous: boolean, retry: boolean) {
      const image = new Image();
      if (anonymous) image.crossOrigin = 'anonymous';
      image.onload = () => finish(image.naturalWidth && image.naturalHeight ? image : null);
      image.onerror = () => {
        if (anonymous) { request(false, retry); return; }
        if (!retry) { finish(null); return; }
        // Engine cover generation can answer with a transient 503.
        setTimeout(() => {
          if (pageVisible() && untrack(currentStageArtwork)?.key === key) request(false, false);
          else finish(null);
        }, 2000);
      };
      image.src = src;
    }
    const origin = new URL(src, window.location.href).origin;
    request(origin !== window.location.origin, true);
  });
  pendingImages.set(key, promise);
  return promise;
}

/**
 * Rasterizes the blurred stage wallpaper once per `(image, filter)` pair into a
 * bounded 240px bitmap so Sidebar and PlayerSurface share one Gaussian blur pass.
 */
export function rasterizeStageBackdrop(
  artwork: StageArtwork,
  image: HTMLImageElement,
  filter: string,
): RasterizedBackdrop | null {
  if (!filter || filter === 'none' || typeof document === 'undefined' || !image.naturalWidth || !image.naturalHeight) {
    return null;
  }
  const key = `${artwork.key}|${filter}`;
  const cached = bitmapCache.get(key);
  if (cached) {
    bitmapCache.delete(key);
    bitmapCache.set(key, cached);
    return cached;
  }
  const canvas = document.createElement('canvas');
  canvas.width = MAX_BACKDROP_EDGE;
  canvas.height = MAX_BACKDROP_EDGE;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;
  const filterApplied = 'filter' in ctx;

  const ratio = Math.min(1, MAX_BACKDROP_EDGE / BLUR_REFERENCE_EDGE);
  const scaledFilter = filter.replace(/blur\(([\d.]+)px\)/g, (_match, px) =>
    `blur(${(Number(px) * ratio).toFixed(2)}px)`);
  if (filterApplied) ctx.filter = scaledFilter;
  const scale = Math.max(MAX_BACKDROP_EDGE / image.naturalWidth, MAX_BACKDROP_EDGE / image.naturalHeight);
  const drawnWidth = image.naturalWidth * scale;
  const drawnHeight = image.naturalHeight * scale;
  ctx.drawImage(
    image,
    (MAX_BACKDROP_EDGE - drawnWidth) / 2,
    (MAX_BACKDROP_EDGE - drawnHeight) / 2,
    drawnWidth,
    drawnHeight,
  );
  return remember(bitmapCache, key, { canvas, sourceFilter: filter, scaledFilter, filterApplied });
}

export function resetStageBackdropCacheForTests(): void {
  loadedImages.clear();
  pendingImages.clear();
  bitmapCache.clear();
}
