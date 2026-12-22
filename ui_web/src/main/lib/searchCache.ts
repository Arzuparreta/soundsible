/**
 * Results cache shared by the search surfaces.
 *
 * The Search route kept its YouTube results in a `Map` declared inside the
 * component, so the cache died with the route: search, open an artist, come
 * back, and the app re-ran a query it had answered seconds earlier. Catalog
 * results had no cache at all. Module scope outlives navigation.
 *
 * An answer is current for a minute. After that it is still worth showing while
 * the engine is asked again, for as long as somebody plausibly comes back to the
 * same search: open an album, hear a few songs, go back.
 *
 * Nothing clears this on sign-out because signing out reloads the page (see
 * `lib/session.ts`), which drops the module along with every other cache.
 */

const FRESH_MS = 60_000;
/** Ten minutes is about three songs. The age never reaches the listener for
 * longer than one request takes, so the number bounds memory and surprise, not
 * correctness. */
const KEEP_MS = 10 * 60_000;
/** Distinct queries kept per namespace before the oldest are dropped. */
const MAX_ENTRIES = 40;

type Entry<T> = { value: T; storedAt: number };

const buckets = new Map<string, Map<string, Entry<unknown>>>();

function bucket(namespace: string): Map<string, Entry<unknown>> {
  let existing = buckets.get(namespace);
  if (!existing) {
    existing = new Map();
    buckets.set(namespace, existing);
  }
  return existing;
}

/** What makes two queries the same one. The engine ignores letter case and
 * extra spaces too, and phone keyboards add both on their own. */
export function searchKey(query: string): string {
  return query.trim().replace(/\s+/g, ' ').toLowerCase();
}

/** The kept result for this query, and whether it is recent enough to use
 * without asking again. */
export function readSearchEntry<T>(namespace: string, query: string): { value: T; fresh: boolean } | null {
  const key = searchKey(query);
  const entry = bucket(namespace).get(key) as Entry<T> | undefined;
  if (!entry) return null;
  const age = Date.now() - entry.storedAt;
  if (age > KEEP_MS) {
    bucket(namespace).delete(key);
    return null;
  }
  return { value: entry.value, fresh: age <= FRESH_MS };
}

/** A current result for this query, or null when absent or older than a minute. */
export function readSearchCache<T>(namespace: string, query: string): T | null {
  const entry = readSearchEntry<T>(namespace, query);
  return entry?.fresh ? entry.value : null;
}

/**
 * Drop everything. Module scope outlives a test file the way it outlives a
 * navigation, so a suite that does not reset this reads the previous test's
 * answer and never calls the API it is asserting on.
 */
export function clearSearchCache(namespace?: string): void {
  if (namespace) buckets.delete(namespace);
  else buckets.clear();
}

export function writeSearchCache<T>(namespace: string, query: string, value: T): void {
  const store = bucket(namespace);
  // Re-insert so iteration order stays least-recently-written first.
  const key = searchKey(query);
  store.delete(key);
  store.set(key, { value, storedAt: Date.now() });
  while (store.size > MAX_ENTRIES) {
    const oldest = store.keys().next();
    if (oldest.done) break;
    store.delete(oldest.value);
  }
}
