/**
 * Fetching the library and keeping the fetches from piling up.
 *
 * Changed snapshots replace `state.library`; unchanged revisions leave it intact.
 * Replacing the array rebuilds the identity index and every derived list. That is fine once;
 * it is not fine once per finished download.
 */

import { api, type CollectionSnapshot } from '../lib/api';
import { forgetHandshake, servesContract } from '../lib/contract';
import type { SyncDocument } from '../lib/generated/syncContract';
import { applySyncedEntities, readSavedEntitiesFrom, savedEntitiesMark } from '../lib/savedEntities';
import type { PodcastSubscription } from '../types/podcast';
import type { SavedEntry, Track } from '../types/music';
import { batch } from 'solid-js';
import { reconcile, unwrap } from 'solid-js/store';
import { applyLibraryDelta } from '../lib/libraryDelta';
import { registerArtworkMetadata, patchArtworkMetadata } from '../lib/media';
import { invalidateCatalogSync, syncCatalog } from './catalog';
import { setState, state } from './core';

interface SyncFlight { pending: boolean; promise: Promise<void> }
let inFlight: SyncFlight | undefined;
let version = 0;
let generation = 0;
let revision: string | undefined;
let collectionRevision: string | undefined;
/** The Sync document's cursor (contract v1), sent back to learn nothing changed. */
let syncCursor: string | undefined;
let catalogRevision: string | undefined;
let catalogSync: Promise<boolean> | undefined;
let coalesceTimer: ReturnType<typeof setTimeout> | undefined;
/** Callers of `syncLibrarySoon` whose refresh has not run yet. A cancelled
 * refresh settles them too: nothing will answer them later. */
const soonWaiters: Array<() => void> = [];
/** Replies that replaced library data; `endLibraryEdit` compares against it. */
let applied = 0;
/** A local edit abandoned a sync that nothing has restarted yet. */
let owed = false;

/**
 * Delay before a background refresh actually fires.
 *
 * Downloads finish one per track, so an album used to trigger a burst of full
 * refetches on the same device that is decoding audio. Bursts collapse into one
 * refresh; anything the user asked for directly still awaits `syncLibrary()`
 * and stays immediate.
 */
const COALESCE_MS = 1500;

/**
 * Abandon whatever sync is in flight.
 *
 * Its response describes the account or storage that was current when it was
 * issued, so after a switch it is not late — it is wrong.
 */
export function invalidateLibrarySync(): void {
  version += 1;
  generation += 1;
  catalogSync = undefined;
  revision = undefined;
  collectionRevision = undefined;
  syncCursor = undefined;
  forgetHandshake();
  catalogRevision = undefined;
  // A different account/storage must not wait behind the abandoned request.
  inFlight = undefined;
  owed = false;
  if (coalesceTimer) clearTimeout(coalesceTimer);
  coalesceTimer = undefined;
  settleSoonWaiters();
  // The catalog is a projection of the same manifest, so a reply that is wrong
  // for one is wrong for the other.
  invalidateCatalogSync();
}

/**
 * A local edit changed the library under whatever sync is in flight.
 *
 * Replies fetched before it are stale, and nobody should wait behind them, so
 * the flight is abandoned as on a switch. Unlike a switch, the refreshes
 * already asked for still stand: a download that finished a second ago must
 * still appear. So the abandoned sync is owed until another one starts, and a
 * scheduled refresh still fires.
 */
function supersedeLibrarySync(): void {
  version += 1;
  generation += 1;
  catalogSync = undefined;
  revision = undefined;
  collectionRevision = undefined;
  syncCursor = undefined;
  catalogRevision = undefined;
  if (inFlight) {
    inFlight = undefined;
    owed = true;
  }
  invalidateCatalogSync();
}

/** Before an optimistic edit. Pass the result to `endLibraryEdit`. */
export function beginLibraryEdit(): number {
  supersedeLibrarySync();
  return applied;
}

/**
 * After the engine answered an edit: pay an abandoned sync back. With the mark
 * from `beginLibraryEdit`, a reply applied while the request was out may have
 * predated the write and overwritten the optimistic change, so fetch again.
 */
export function endLibraryEdit(mark?: number): void {
  supersedeLibrarySync();
  if (owed || (mark !== undefined && mark !== applied)) void syncLibrary();
}

export function syncLibrary(): Promise<void> {
  if (inFlight) {
    inFlight.pending = true;
    return inFlight.promise;
  }
  const flight: SyncFlight = { pending: false, promise: Promise.resolve() };
  inFlight = flight;
  owed = false;
  // Defer execution until the shared promise is assigned, including reentrant
  // callers triggered by a state update. All callers await the queued refresh.
  flight.promise = Promise.resolve().then(async () => {
    try {
      do {
        if (inFlight !== flight) return;
        flight.pending = false;
        await syncOnce();
      } while (inFlight === flight && flight.pending);
    } finally {
      if (inFlight === flight) inFlight = undefined;
    }
  });
  return flight.promise;
}

function installCollection(collection: CollectionSnapshot): void {
  if (!Array.isArray(collection.items) || !Array.isArray(collection.saved) || !Array.isArray(collection.files)) throw new Error('Invalid collection snapshot');
  registerArtworkMetadata(collection.files);
  batch(() => {
    setState('library', reconcile(collection.files, { key: 'id' }));
    setState('collectionItems', reconcile(collection.items, { key: 'item_id' }));
    setState('saved', reconcile(collection.saved, { key: 'item_id' }));
    setState('playlists', reconcile(collection.playlists));
    setState('librarySettings', reconcile(collection.settings));
    setState('podcastSubscriptions', reconcile(collection.podcast_subscriptions));
  });
  collectionRevision = collection.etag;
  revision = String(collection.library_revision);
  applied += 1;
}

/** The Sync document (contract v1) as the store holds the collection: the same
 * songs, playlists by name, followed shows as subscriptions. */
function installSync(doc: SyncDocument, mark: number): void {
  if (doc?.v !== 1 || !Array.isArray(doc.playlists) || !Array.isArray(doc.shows) || !Array.isArray(doc.saved_entities)) {
    throw new Error('Invalid sync document');
  }
  const idsByRef = new Map(doc.items.flatMap(row => row.ref ? [[row.ref, row.item_id ?? row.id] as const] : []));
  installCollection({
    // `sync.CollectionSong` and `sync.SavedSong` are the JSON the store's
    // `Track` and `SavedEntry` describe; the generated types spell null out.
    files: doc.files as unknown as Track[],
    items: doc.items as unknown as Track[],
    saved: doc.saved as unknown as SavedEntry[],
    playlists: Object.fromEntries(doc.playlists.map(list => [list.name, list.item_ids ?? list.items.flatMap(ref => {
      const id = idsByRef.get(ref);
      return id ? [id] : [];
    })])),
    settings: doc.settings,
    podcast_subscriptions: doc.shows as unknown as PodcastSubscription[],
    revision: doc.revision,
    library_revision: doc.library_revision,
  });
  if (applySyncedEntities(doc.saved_entities, mark)) syncCursor = doc.cursor;
}

function refreshCatalog(): void {
  if (!revision || catalogRevision !== revision || catalogSync) {
    const targetRevision = revision;
    const targetGeneration = generation;
    const syncing = syncCatalog(targetRevision);
    catalogSync = syncing;
    void syncing.then(success => {
      if (catalogSync === syncing) catalogSync = undefined;
      // Another unchanged manifest refresh does not invalidate this success.
      if (success && targetGeneration === generation && targetRevision === revision) {
        catalogRevision = targetRevision;
      }
    });
  }
}

async function syncOnce(): Promise<void> {
  const syncVersion = ++version;
  // Only an accepted snapshot taken after these completions can retire them.
  const landing = new Set(state.downloads.landing.map(item => item.id));
  setState('loading', true);
  try {
    let v1 = servesContract();
    if (typeof v1 !== 'boolean') {
      v1 = await v1;
      if (syncVersion !== version) return;
    }
    if (v1) {
      readSavedEntitiesFrom(() => syncLibrary());
      const mark = savedEntitiesMark();
      const doc = await api.getSync(syncCursor);
      if (syncVersion !== version) return;
      if (doc) installSync(doc, mark);
      setState('libraryError', false);
      refreshCatalog();
      return;
    }
    readSavedEntitiesFrom(undefined);
    if (state.collectionItems !== null) {
      const collection = await api.getCollection(collectionRevision);
      if (syncVersion !== version) return;
      if (collection) installCollection(collection);
      setState('libraryError', false);
      refreshCatalog();
      return;
    }
    let [lib, saved] = await Promise.all([
      api.getLibrary(revision),
      state.collectionItems !== null ? Promise.resolve(state.saved.slice()) : api.getSaved().catch(() => state.saved.slice()),
    ]);
    if (syncVersion !== version) return;
    const canonicalCollection = lib?.collection_identity ?? (state.collectionItems !== null);
    if (lib !== null && 'kind' in lib && lib.kind === 'delta') {
      try {
        const next = applyLibraryDelta(unwrap(state.library), lib, revision);
        batch(() => {
          if (next.tracks !== unwrap(state.library)) setState('library', reconcile(next.tracks, { key: 'id' }));
          if ('playlists' in next.fields) setState('playlists', reconcile(next.fields.playlists ?? {}));
          if ('settings' in next.fields) setState('librarySettings', reconcile(next.fields.settings ?? {}));
          if ('podcast_subscriptions' in next.fields) setState('podcastSubscriptions', reconcile(next.fields.podcast_subscriptions ?? []));
          patchArtworkMetadata(next.upserts, next.removed);
          revision = next.revision;
        });
        applied += 1;
        lib = null;
      } catch {
        // One unconditional retry; never partially apply an invalid delta.
        lib = await api.getLibrary();
        if (syncVersion !== version) return;
        if (!lib || 'kind' in lib) throw new Error('Expected full library snapshot');
      }
    }
    if (lib !== null && !('kind' in lib)) {
      const full = lib;
      // Only an accepted snapshot may update artwork metadata or its validator.
      registerArtworkMetadata(full.tracks ?? []);
      batch(() => {
        setState('library', reconcile(full.tracks ?? [], { key: 'id' }));
        setState('playlists', reconcile(full.playlists ?? {}));
        setState('librarySettings', reconcile(full.settings ?? {}));
        setState('podcastSubscriptions', reconcile(full.podcast_subscriptions ?? []));
      });
      revision = lib.revision;
      applied += 1;
    }
    if (canonicalCollection) {
      const collection = await api.getCollection();
      if (syncVersion !== version) return;
      if (!collection) throw new Error('Expected initial collection snapshot');
      installCollection(collection);
      saved = collection.saved;
    } else setState('collectionItems', null);
    setState({ saved, libraryError: false });
    // Retry failed projection fetches even when the manifest is unchanged.
    // Older engines without validators keep the previous full-refresh behavior.
    // Even an already acknowledged revision must supersede other pending
    // work (A -> B -> A). Otherwise B could publish after the return to A.
    refreshCatalog();
  } catch {
    // Preserve the last accepted snapshot and validator on transient failures.
    if (syncVersion === version) setState('libraryError', true);
  } finally {
    if (syncVersion === version) {
      if (landing.size && !state.libraryError) {
        setState('downloads', 'landing', items => items.filter(item => !landing.has(item.id)));
      }
      setState('loading', false);
      setState('libraryReady', true);
    }
  }
}

/**
 * Ask for a library refresh soon, collapsing a burst into one.
 *
 * For refreshes the engine prompts — a finished download, a file-watcher
 * event — where being a second late costs nothing and refetching per event
 * costs a full library payload and index rebuild each time.
 */
/** Whether the collection this store installed is the one `cursor` names, so a
 * collection event carrying it (`library_updated`, `favourites_updated`,
 * `saved_entities_updated`) brings nothing to pull. An engine that names no
 * cursor, or a store on contract 0, always pulls. */
export function holdsCollection(cursor: string | null | undefined): boolean {
  return !!cursor && cursor === syncCursor;
}

export function syncLibrarySoon(): Promise<void> {
  if (coalesceTimer) clearTimeout(coalesceTimer);
  const settled = new Promise<void>((resolve) => soonWaiters.push(resolve));
  coalesceTimer = setTimeout(() => {
    coalesceTimer = undefined;
    const waiting = soonWaiters.splice(0);
    void syncLibrary().finally(() => { for (const resolve of waiting) resolve(); });
  }, COALESCE_MS);
  return settled;
}

function settleSoonWaiters(): void {
  for (const resolve of soonWaiters.splice(0)) resolve();
}
