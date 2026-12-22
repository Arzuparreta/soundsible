/**
 * How often typing asks the engine to search.
 *
 * The engine answers 120 searches a minute per listener and counts both stages
 * of a query (`stage=quick` and the complete one), so every letter can cost
 * two. The delays keep ordinary typing far below that, and the two budgets make
 * it a guarantee instead of a habit:
 *
 * - The quick stage waits 80 ms: longer than two keys struck together, short
 *   enough that library hits seem to follow the finger.
 * - The complete stage is the one that asks the music providers. It waits
 *   350 ms, longer than the gap between two letters of steady typing (about
 *   230 ms on a keyboard, 330 ms on a phone), so letters inside a word rarely
 *   pay for it. Deezer answers about 50 requests in five seconds and a search
 *   takes three, which is what a request for every letter would spend.
 * - Four 15-letter searches in one minute then cost 61 requests (57 quick, 4
 *   complete) at either speed, and 90 for somebody slow enough, at 400 ms a
 *   letter, to be asking for both stages every time.
 * - Nobody types through a whole minute, but if they did, request 101 waits
 *   until the oldest one is a minute old.
 *
 * searchPace.test.ts runs these typists and faster and slower ones.
 */
const WINDOW_MS = 60_000;

export const QUICK_DELAY_MS = 80;
export const COMPLETE_DELAY_MS = 350;
/** Requests in the last minute after which only the complete stage is asked for. */
export const QUICK_BUDGET = 60;
/** Requests in the last minute after which typing waits for a slot. The rest up
 * to the engine's 120 is for Enter, Retry, and a second tab. */
export const REQUEST_BUDGET = 100;

// Module scope: leaving Search and coming back does not give a new allowance.
let sent: number[] = [];

function recent(): number[] {
  const start = Date.now() - WINDOW_MS;
  sent = sent.filter((at) => at > start);
  return sent;
}

export function noteSearchRequest(): void {
  recent().push(Date.now());
}

export function quickStageAllowed(): boolean {
  return recent().length < QUICK_BUDGET;
}

/** How long the complete request of a query typed now has to wait. */
export function completeDelay(): number {
  const requests = recent();
  if (requests.length < REQUEST_BUDGET) return COMPLETE_DELAY_MS;
  const freesSlot = requests[requests.length - REQUEST_BUDGET];
  return Math.max(COMPLETE_DELAY_MS, freesSlot + WINDOW_MS - Date.now());
}

/** Test-only: module scope outlives a test. */
export function resetSearchPace(): void {
  sent = [];
}
