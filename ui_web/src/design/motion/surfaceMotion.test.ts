import { describe, expect, it } from 'vitest';
import { releaseTiming } from './surfaceMotion';

describe('edge surface release timing', () => {
  const timing = (offset: number, extent: number, velocity: number) => (
    releaseTiming({ offset, velocity }, extent, 260)
  );

  it('only animates the travel that is left', () => {
    const full = timing(0, 400, 0);
    const half = timing(200, 400, 0);
    expect(full.from).toBe(0);
    expect(full.duration).toBe(260);
    expect(half.duration).toBeLessThan(full.duration);
  });

  it('keeps the speed the gesture had, and never finishes in a single frame', () => {
    const flicked = timing(100, 400, 4);
    expect(flicked.duration).toBe(110);

    const nearlyGone = timing(396, 400, 0);
    expect(nearlyGone.duration).toBe(110);
  });

  it('clamps an offset past the edge instead of overshooting', () => {
    expect(timing(900, 400, 0).from).toBe(400);
  });
});
