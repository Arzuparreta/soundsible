import { createSignal } from 'solid-js';
import { createStore, reconcile } from 'solid-js/store';
import { api } from './api';
import { t } from './i18n';
import { toast } from './toast';
import { pulseNavigation } from './tabNavigation';

import { sameEntity, type SavedEntity } from './savedEntityIdentity';
export { entityKeys, sameEntity, type SavedEntity } from './savedEntityIdentity';

const [entities, setEntities] = createStore<{ entries: SavedEntity[] }>({ entries: [] });
export const savedEntities = () => entities.entries;
/** Keep bookmark/card identity across refreshes, while updating metadata in place. */
export function setSavedEntities(value: SavedEntity[] | ((previous: SavedEntity[]) => SavedEntity[])): SavedEntity[] {
  const next = typeof value === 'function' ? value(savedEntities()) : value;
  setEntities('entries', reconcile(next, { key: 'destination' }));
  return savedEntities();
}
export const [entitiesLoading, setEntitiesLoading] = createSignal(false);
export const [entitiesError, setEntitiesError] = createSignal(false);
export const [entitiesBusy, setEntitiesBusy] = createSignal(false);
let generation = 0;
let loading: Promise<void> | undefined;
let refreshQueued = false;
/** Local edits so far: a collection document asked for before one is older than it. */
let edits = 0;
type Reader = () => Promise<SavedEntity[] | void>;
const ownRoute: Reader = () => api.getSavedEntities();
/** Where a refresh reads bookmarks: their own route, or the library's Sync document,
 * which delivers them through `applySyncedEntities` (`stores/library.ts`). */
let reader: Reader = ownRoute;
export function readSavedEntitiesFrom(read: Reader | undefined): void { reader = read ?? ownRoute; }
export const savedEntitiesMark = (): number => edits;
/** Bookmarks that came with the collection document, unless an edit was made after it was asked for. */
export function applySyncedEntities(entries: SavedEntity[], mark: number): boolean {
  if (mark !== edits || entitiesBusy()) {
    refreshQueued = true;
    flushQueuedRefresh();
    return false;
  }
  setSavedEntities(entries);
  setEntitiesError(false);
  return true;
}

export function resetSavedEntities(): void {
  ++generation;
  loading = undefined;
  refreshQueued = false;
  setSavedEntities([]);
  setEntitiesLoading(false);
  setEntitiesError(false);
  setEntitiesBusy(false);
}

export function isEntitySaved(entry: SavedEntity): boolean {
  return savedEntities().some((item) => sameEntity(item, entry));
}

export function syncSavedEntities(): Promise<void> {
  if (loading || entitiesBusy()) {
    refreshQueued = true;
    return loading ?? Promise.resolve();
  }
  const current = ++generation;
  setEntitiesLoading(true);
  const task = Promise.resolve().then(reader).then((entries) => {
    if (current !== generation) return;
    if (entries) setSavedEntities(entries);
    setEntitiesError(false);
  }).catch(() => { if (current === generation) setEntitiesError(true); })
    .finally(() => {
      if (loading !== task) return;
      loading = undefined;
      setEntitiesLoading(false);
      flushQueuedRefresh();
    });
  loading = task;
  return task;
}

function flushQueuedRefresh(): void {
  if (!refreshQueued || entitiesBusy() || loading) return;
  refreshQueued = false;
  void syncSavedEntities();
}

/** Save or remove only the navigation bookmark, independently of songs. */
export async function setEntitySaved(entry: SavedEntity, saved: boolean, opts: { quiet?: boolean } = {}): Promise<void> {
  if (entitiesBusy()) return;
  const current = ++generation;
  edits += 1;
  setEntitiesBusy(true);
  // Reconciliation updates the live store in place; rollback needs its own snapshot.
  const previous = savedEntities().map(item => ({ ...item, ...(item.keys ? { keys: [...item.keys] } : {}) }));
  setSavedEntities(saved
    ? (isEntitySaved(entry) ? previous : [entry, ...previous])
    : previous.filter((item) => !sameEntity(item, entry)));
  try {
    const entries = await api.setSavedEntity(entry, saved);
    if (current !== generation) return;
    setSavedEntities(entries);
    setEntitiesError(false);
    if (saved) pulseNavigation(['/', '/bookmarks']);
    if (!saved && !opts.quiet) toast.action(t('savedEntities.removed'), t('savedEntities.undo'), () => void setEntitySaved(entry, true));
  } catch {
    if (current !== generation) return;
    setSavedEntities(previous);
    toast.error(t('savedEntities.failed'));
  } finally {
    if (current !== generation) return;
    setEntitiesBusy(false);
    flushQueuedRefresh();
  }
}

/** Give a saved bookmark that has no picture the one its page now shows. Quiet:
 * it is not the person saving anything, so a failure waits for the next visit. */
export async function fillEntityCover(entry: SavedEntity): Promise<void> {
  const stored = savedEntities().find((item) => sameEntity(item, entry));
  if (!stored || stored.cover || !entry.cover || entitiesBusy()) return;
  const current = ++generation;
  edits += 1;
  setEntitiesBusy(true);
  try {
    const entries = await api.setSavedEntity({ ...stored, cover: entry.cover }, true);
    if (current !== generation) return;
    setSavedEntities(entries);
  } catch {
    /* tried again on the next visit */
  } finally {
    if (current !== generation) return;
    setEntitiesBusy(false);
    flushQueuedRefresh();
  }
}
