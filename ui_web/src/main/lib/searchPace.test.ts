import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import {
  COMPLETE_DELAY_MS, completeDelay, noteSearchRequest, QUICK_DELAY_MS, quickStageAllowed, REQUEST_BUDGET, resetSearchPace,
} from './searchPace';

/** What the engine allows per listener, `rate_limit("catalog_search", …)`. */
const ENGINE_LIMIT = 120;

beforeEach(() => { vi.useFakeTimers(); resetSearchPace(); });
afterEach(() => { vi.useRealTimers(); });

/** Type for `seconds`, scheduling both stages the way the search screen does,
 * and return the most requests any one minute held. */
function busiestMinute(seconds: number, gap: (letter: number) => number): number {
  const sent: number[] = [];
  const send = () => { noteSearchRequest(); sent.push(Date.now()); };
  const end = Date.now() + seconds * 1000;
  let quick: number | undefined;
  let complete: number | undefined;
  for (let letter = 0; Date.now() < end; letter += 1) {
    window.clearTimeout(quick);
    window.clearTimeout(complete);
    if (quickStageAllowed()) quick = window.setTimeout(send, QUICK_DELAY_MS);
    complete = window.setTimeout(send, completeDelay());
    vi.advanceTimersByTime(gap(letter));
  }
  return Math.max(0, ...sent.map((at) => sent.filter((other) => other >= at && other < at + 60_000).length));
}

it('spends well under the engine limit on four ordinary searches in a minute', () => {
  // 15 letters each, then the rest of its quarter of a minute with the results.
  const search = (gap: number) => (letter: number) => letter % 15 === 14 ? 15_000 - 14 * gap : gap;
  expect(busiestMinute(60, search(230))).toBeLessThanOrEqual(65); // keyboard
  resetSearchPace();
  expect(busiestMinute(60, search(333))).toBeLessThanOrEqual(65); // phone
  resetSearchPace();
  expect(busiestMinute(60, search(400))).toBeLessThanOrEqual(90); // slow phone
});

it.each([81, 100, 150, 230, 333, 351, 500, 1000])('stays under the engine limit through three minutes of a letter every %i ms', (gap) => {
  expect(busiestMinute(180, () => gap)).toBeLessThanOrEqual(REQUEST_BUDGET);
  expect(REQUEST_BUDGET).toBeLessThan(ENGINE_LIMIT);
});

it('stays under it when a burst turns into slow typing', () => {
  expect(busiestMinute(180, (letter) => letter % 200 < 120 ? 90 : 1001)).toBeLessThanOrEqual(REQUEST_BUDGET);
});

it('asks at the usual delay again once the minute has passed', () => {
  for (let i = 0; i < REQUEST_BUDGET; i += 1) noteSearchRequest();
  expect(quickStageAllowed()).toBe(false);
  expect(completeDelay()).toBe(60_000);
  vi.advanceTimersByTime(60_001);
  expect(quickStageAllowed()).toBe(true);
  expect(completeDelay()).toBe(COMPLETE_DELAY_MS);
});
