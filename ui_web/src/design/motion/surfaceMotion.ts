import { motionTiming, playMotion } from './playMotion';

export type SurfaceEdge = 'down' | 'left';

export interface SurfaceRelease {
  offset: number;
  velocity: number;
}

export function edgeTransform(edge: SurfaceEdge, distance: string): string {
  return edge === 'down' ? `translateY(${distance})` : `translateX(calc(-1 * ${distance}))`;
}

/** Keep a released surface moving from the finger at a legible pace. */
export function releaseTiming(release: SurfaceRelease, extent: number, duration: number) {
  const span = Math.max(1, extent);
  const from = Math.min(Math.max(0, release.offset), span);
  const remaining = span - from;
  const paced = release.velocity > 0 ? remaining / release.velocity : Infinity;
  return { from, duration: Math.max(110, Math.round(Math.min(duration * remaining / span, paced))) };
}

export function moveSurface(
  element: HTMLElement,
  edge: SurfaceEdge,
  phase: 'enter' | 'exit' | 'settle',
  options: { release?: SurfaceRelease; from?: string },
  complete: () => void,
): () => void {
  const timing = motionTiming(element, `surface-${phase}`);
  const offscreen = edgeTransform(edge, '100%');
  const resting = edgeTransform(edge, '0px');
  let from = options.from ?? (phase === 'enter' ? offscreen : resting);
  if (options.release && timing.duration > 0) {
    const extent = edge === 'down' ? element.offsetHeight : element.offsetWidth;
    const release = releaseTiming(options.release, extent, timing.duration);
    from = edgeTransform(edge, `${release.from}px`);
    timing.duration = release.duration;
  }
  return playMotion(element, [
    { transform: from },
    { transform: phase === 'exit' ? offscreen : resting },
  ], timing, complete);
}
