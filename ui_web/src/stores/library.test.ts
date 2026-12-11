import { beforeEach, afterEach, expect, it, vi } from 'vitest';
import { createStore } from 'solid-js/store';
import type { LibrarySnapshot } from '../lib/api';
import type { Track } from '../types/music';

const mocks = vi.hoisted(() => ({
  getCollection: vi.fn(), getLibrary: vi.fn(), getSaved: vi.fn(), getSync: vi.fn(), syncCatalog: vi.fn(),
  invalidateCatalogSync: vi.fn(), registerArtworkMetadata: vi.fn(), patchArtworkMetadata: vi.fn(),
  servesContract: vi.fn(), forgetHandshake: vi.fn(),
  applySyncedEntities: vi.fn(), readSavedEntitiesFrom: vi.fn(), savedEntitiesMark: vi.fn(),
}));
vi.mock('../lib/api', () => ({ api: mocks }));
vi.mock('../lib/contract', () => mocks);
vi.mock('../lib/savedEntities', () => mocks);
vi.mock('../lib/media', () => ({ registerArtworkMetadata: mocks.registerArtworkMetadata, patchArtworkMetadata: mocks.patchArtworkMetadata }));
vi.mock('./catalog', () => mocks);
vi.mock('./core', () => {
  const [state, setState] = createStore({
    library: [] as Track[], collectionItems: null as Track[] | null, playlists: {}, librarySettings: {}, podcastSubscriptions: [],
    saved: [], loading: false, libraryReady: false, libraryError: false, downloads: { landing: [] },
  });
  return { state, setState };
});

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>(r => { resolve = r; });
  return { promise, resolve };
}
const snapshot = (revision: string): LibrarySnapshot => ({
  tracks: [{ id: revision, title: revision, artist: 'Artist' }], revision,
});

beforeEach(() => {
  vi.resetModules();
  vi.resetAllMocks();
  mocks.getSaved.mockResolvedValue([]);
  mocks.syncCatalog.mockResolvedValue(true);
  // An engine without contract v1: what every test below reads, unless it says otherwise.
  mocks.servesContract.mockReturnValue(false);
  mocks.savedEntitiesMark.mockReturnValue(0);
  mocks.applySyncedEntities.mockReturnValue(true);
});
afterEach(() => vi.useRealTimers());

it('retains library identities and artwork/catalog on 304 while refreshing saved entries', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  mocks.getLibrary.mockResolvedValueOnce(snapshot('a')).mockResolvedValueOnce(null);
  await syncLibrary();
  const tracks = state.library;
  const first = tracks[0];
  const playlists = state.playlists;
  mocks.getSaved.mockResolvedValueOnce([{ id: 'saved' }]);
  await syncLibrary();
  expect(mocks.getLibrary.mock.calls).toEqual([[undefined], ['a']]);
  expect(state.library).toBe(tracks);
  expect(state.library[0]).toBe(first);
  expect(state.playlists).toBe(playlists);
  expect(state.saved).toEqual([{ id: 'saved' }]);
  expect(mocks.registerArtworkMetadata).toHaveBeenCalledTimes(1);
  expect(mocks.syncCatalog).toHaveBeenCalledTimes(1);
  expect(state.libraryReady).toBe(true);
  expect(state.libraryError).toBe(false);
});

it('shares a promise through the coalesced follow-up and applies changed and empty snapshots', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  const first = deferred<LibrarySnapshot>();
  const second = deferred<LibrarySnapshot>();
  mocks.getLibrary.mockReturnValueOnce(first.promise).mockReturnValueOnce(second.promise);
  const running = syncLibrary();
  await Promise.resolve();
  expect(syncLibrary()).toBe(running);
  expect(syncLibrary()).toBe(running);
  const settled = vi.fn();
  void running.then(settled);
  first.resolve(snapshot('a'));
  await vi.waitFor(() => expect(mocks.getLibrary).toHaveBeenCalledTimes(2));
  expect(settled).not.toHaveBeenCalled();
  second.resolve({ tracks: [], revision: 'empty' });
  await running;
  expect(state.library).toEqual([]);
  expect(mocks.getLibrary.mock.calls).toEqual([[undefined], ['a']]);
});

it('abandons stale account responses before artwork or validators can be installed', async () => {
  const { syncLibrary, invalidateLibrarySync } = await import('./library');
  const { state } = await import('./core');
  const old = deferred<LibrarySnapshot>();
  mocks.getLibrary.mockResolvedValueOnce(snapshot('initial')).mockReturnValueOnce(old.promise).mockResolvedValueOnce(snapshot('new'));
  await syncLibrary();
  const oldRun = syncLibrary();
  await Promise.resolve();
  invalidateLibrarySync();
  await syncLibrary();
  old.resolve(snapshot('old'));
  await oldRun;
  expect(state.library[0].id).toBe('new');
  expect(mocks.registerArtworkMetadata).toHaveBeenCalledTimes(2);
  expect(mocks.registerArtworkMetadata).toHaveBeenLastCalledWith(snapshot('new').tracks);
  mocks.getLibrary.mockResolvedValueOnce(null);
  await syncLibrary();
  expect(mocks.getLibrary.mock.calls).toEqual([[undefined], ['initial'], [undefined], ['new']]);
});

it('cancels an invalidated refresh before its first microtask and clears a scheduled refresh', async () => {
  vi.useFakeTimers();
  const { syncLibrary, syncLibrarySoon, invalidateLibrarySync } = await import('./library');
  mocks.getLibrary.mockResolvedValue(snapshot('new'));
  const oldRun = syncLibrary();
  syncLibrarySoon();
  invalidateLibrarySync();
  await oldRun;
  await vi.advanceTimersByTimeAsync(2000);
  expect(mocks.getLibrary).not.toHaveBeenCalled();
  await syncLibrary();
  expect(mocks.getLibrary).toHaveBeenCalledExactlyOnceWith(undefined);
});

it('preserves a validator across network failure and retries failed catalog projection on 304', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  mocks.syncCatalog.mockResolvedValueOnce(false).mockResolvedValue(true);
  mocks.getLibrary.mockResolvedValueOnce(snapshot('a')).mockRejectedValueOnce(new Error('offline')).mockResolvedValue(null);
  await syncLibrary();
  await syncLibrary();
  expect(state.libraryError).toBe(true);
  expect(state.library[0].id).toBe('a');
  await syncLibrary();
  expect(state.libraryError).toBe(false);
  expect(mocks.getLibrary.mock.calls).toEqual([[undefined], ['a'], ['a']]);
  expect(mocks.syncCatalog).toHaveBeenCalledTimes(2);
});

it('keeps full refreshes compatible with engines that do not send a revision', async () => {
  const { syncLibrary } = await import('./library');
  mocks.getLibrary.mockResolvedValue({ tracks: [] });
  await syncLibrary();
  await syncLibrary();
  expect(mocks.getLibrary.mock.calls).toEqual([[undefined], [undefined]]);
  expect(mocks.syncCatalog).toHaveBeenCalledTimes(2);
});

it('applies a delta atomically, deletes obsolete fields and preserves untouched Solid row identities', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  const a = 'a'.repeat(64), b = 'b'.repeat(64);
  mocks.getLibrary.mockResolvedValueOnce({ tracks: [
    { id: 'one', title: 'One', artist: 'Artist', loudness_lufs: -12 },
    { id: 'two', title: 'Two', artist: 'Artist' },
  ], playlists: { Old: ['one'] }, settings: { old: true }, revision: `W/"${a}"` });
  await syncLibrary();
  const untouched = state.library[1];
  mocks.getLibrary.mockResolvedValueOnce({ kind: 'delta', base_revision: a, revision: b,
    upserts: [{ id: 'one', title: 'Edited', artist: 'Artist' }], removed: [],
    fields: { playlists: {}, settings: {} },
  });
  await syncLibrary();
  expect(state.library[0].title).toBe('Edited');
  expect(state.library[0]).not.toHaveProperty('loudness_lufs');
  expect(state.library[1]).toBe(untouched);
  expect(state.playlists).toEqual({});
  expect(state.librarySettings).toEqual({});
  expect(mocks.patchArtworkMetadata).toHaveBeenCalledTimes(1);
  mocks.getLibrary.mockResolvedValueOnce(null);
  await syncLibrary();
  expect(mocks.getLibrary).toHaveBeenLastCalledWith(`W/"${b}"`);
});

it('retries an invalid delta once unconditionally without installing a partial update', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  const a = 'a'.repeat(64), b = 'b'.repeat(64);
  mocks.getLibrary.mockResolvedValueOnce(snapshot(a));
  await syncLibrary();
  const replacement = deferred<LibrarySnapshot>();
  mocks.getLibrary.mockResolvedValueOnce({ kind: 'delta', base_revision: 'wrong', revision: b,
    upserts: [{ id: a, title: 'Bad' }], removed: [], fields: {} }).mockReturnValueOnce(replacement.promise);
  const running = syncLibrary();
  await vi.waitFor(() => expect(mocks.getLibrary).toHaveBeenCalledTimes(3));
  expect(state.library[0].title).toBe(a);
  expect(mocks.getLibrary).toHaveBeenLastCalledWith();
  replacement.resolve(snapshot(b));
  await running;
  expect(state.library[0].title).toBe(b);
  expect(mocks.patchArtworkMetadata).not.toHaveBeenCalled();
});

it('discards a late delta after invalidation before modifying tracks or artwork', async () => {
  const { syncLibrary, invalidateLibrarySync } = await import('./library');
  const { state } = await import('./core');
  const a = 'a'.repeat(64), b = 'b'.repeat(64);
  const old = deferred<unknown>();
  mocks.getLibrary.mockResolvedValueOnce(snapshot(a)).mockReturnValueOnce(old.promise)
    .mockResolvedValueOnce(snapshot('new-account'));
  await syncLibrary();
  const pending = syncLibrary();
  await Promise.resolve();
  invalidateLibrarySync();
  await syncLibrary();
  old.resolve({ kind: 'delta', base_revision: a, revision: b,
    upserts: [{ id: a, title: 'Stale', artist: 'Artist' }], removed: [], fields: {} });
  await pending;
  expect(state.library[0].title).toBe('new-account');
  expect(mocks.patchArtworkMetadata).not.toHaveBeenCalled();
});

it('owes a sync abandoned by a local edit and runs it when the edit settles', async () => {
  const { syncLibrary, beginLibraryEdit, endLibraryEdit } = await import('./library');
  const { state } = await import('./core');
  const stale = deferred<LibrarySnapshot>();
  mocks.getLibrary.mockReturnValueOnce(stale.promise).mockResolvedValueOnce(snapshot('fresh'));
  const run = syncLibrary();
  await Promise.resolve();
  const mark = beginLibraryEdit();
  stale.resolve(snapshot('stale'));
  await run;
  // Still loading: the abandoned sync is owed, not over.
  expect(state.loading).toBe(true);
  expect(mocks.registerArtworkMetadata).not.toHaveBeenCalled();
  expect(mocks.getLibrary).toHaveBeenCalledTimes(1);
  endLibraryEdit(mark);
  await vi.waitFor(() => expect(state.loading).toBe(false));
  expect(mocks.getLibrary).toHaveBeenCalledTimes(2);
  expect(state.library[0].id).toBe('fresh');
  expect(mocks.registerArtworkMetadata).toHaveBeenCalledExactlyOnceWith(snapshot('fresh').tracks);
  expect(state.libraryReady).toBe(true);
});

it('does not make a sync started during an edit wait behind the abandoned one', async () => {
  const { syncLibrary, beginLibraryEdit, endLibraryEdit } = await import('./library');
  const { state } = await import('./core');
  const stale = deferred<LibrarySnapshot>();
  mocks.getLibrary.mockReturnValueOnce(stale.promise).mockResolvedValueOnce(snapshot('fresh'));
  void syncLibrary();
  await Promise.resolve();
  beginLibraryEdit();
  await syncLibrary();
  expect(state.library[0].id).toBe('fresh');
  // The restart paid the debt: settling the edit fetches nothing more.
  endLibraryEdit();
  stale.resolve(snapshot('stale'));
  await Promise.resolve();
  expect(mocks.getLibrary).toHaveBeenCalledTimes(2);
  expect(state.library[0].id).toBe('fresh');
});

it('keeps a scheduled refresh through a local edit', async () => {
  vi.useFakeTimers();
  const { syncLibrarySoon, beginLibraryEdit, endLibraryEdit } = await import('./library');
  mocks.getLibrary.mockResolvedValue(snapshot('downloaded'));
  syncLibrarySoon();
  endLibraryEdit(beginLibraryEdit());
  await vi.advanceTimersByTimeAsync(2000);
  expect(mocks.getLibrary).toHaveBeenCalledExactlyOnceWith(undefined);
});

it('refetches after an edit only when a reply landed while its request was out', async () => {
  const { syncLibrary, beginLibraryEdit, endLibraryEdit } = await import('./library');
  const { state } = await import('./core');
  mocks.getLibrary.mockResolvedValueOnce(snapshot('a'));
  await syncLibrary();
  let mark = beginLibraryEdit();
  endLibraryEdit(mark);
  await Promise.resolve();
  expect(mocks.getLibrary).toHaveBeenCalledTimes(1);

  mark = beginLibraryEdit();
  // Fetched while the edit was still being written: predates it.
  mocks.getLibrary.mockResolvedValueOnce(snapshot('before-write')).mockResolvedValueOnce(snapshot('after-write'));
  await syncLibrary();
  endLibraryEdit(mark);
  await vi.waitFor(() => expect(state.library[0].id).toBe('after-write'));
  expect(mocks.getLibrary).toHaveBeenCalledTimes(3);
});


it('uses the canonical snapshot as one resource and retains it on 304', async () => {
  const { syncLibrary, invalidateLibrarySync } = await import('./library');
  const { state } = await import('./core');
  const collection = {
    items: [{ id: 'video', item_id: 'stable', title: 'Song', artist: 'Artist', source: 'preview' }],
    files: [], saved: [{ item_id: 'stable', keys: ['yt:video'], favourite: true }],
    playlists: { Mix: ['stable', 'stable'] }, settings: {}, podcast_subscriptions: [],
    revision: 1, library_revision: 10, etag: 'collection-one',
  };
  mocks.getLibrary.mockResolvedValue({ tracks: [], collection_identity: true });
  mocks.getCollection.mockResolvedValueOnce(collection).mockResolvedValueOnce(null);
  await syncLibrary();
  const items = state.collectionItems;
  expect(state.playlists).toEqual({ Mix: ['stable', 'stable'] });
  await syncLibrary();
  expect(state.collectionItems).toBe(items);
  expect(mocks.getCollection.mock.calls).toEqual([[], ['collection-one']]);
  expect(mocks.getLibrary).toHaveBeenCalledTimes(1);
  expect(mocks.getSaved).toHaveBeenCalledTimes(1);
  expect(mocks.syncCatalog).toHaveBeenCalledTimes(1);
  invalidateLibrarySync();
  mocks.getCollection.mockResolvedValueOnce({ ...collection, etag: 'collection-two' });
  await syncLibrary();
  expect(mocks.getCollection).toHaveBeenLastCalledWith(undefined);
  expect(mocks.getLibrary).toHaveBeenCalledTimes(1);
});


// --- Contract v1: the Sync document ------------------------------------------------

const syncDocument = (cursor: string, title = 'Song') => ({
  v: 1, cursor, revision: 3, library_revision: 7,
  files: [{ id: 'file-1', item_id: 'item-1', title, artist: 'Artist' }],
  items: [{ ref: 'item:item-1', id: 'file-1', item_id: 'item-1', title, artist: 'Artist' },
    { ref: 'item:item-2', id: 'B1111111111', item_id: 'item-2', title: 'Saved', artist: 'Other', source: 'preview' }],
  saved: [{ item_id: 'item-2', keys: ['yt:B1111111111'], favourite: true }],
  playlists: [{ ref: 'playlist:p1', name: 'Road', items: ['item:item-2', 'item:item-1'] }],
  shows: [{ ref: 'show:s', id: 'sub-1', title: 'The Show', rss_url: 'https://feeds.example.com/a.xml' }],
  saved_entities: [{ ref: 'catalog_artist:x', id: 'b1', kind: 'artist', name: 'Björk', artist: '', cover: '',
    destination: '/artist/Bj%C3%B6rk', keys: [], added_at: '2026-12-09T00:00:00Z' }],
  settings: { playlist_ids: { Road: 'p1' } },
});

it('reads the whole collection from the Sync document when the engine serves contract v1', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  mocks.servesContract.mockReturnValue(true);
  mocks.savedEntitiesMark.mockReturnValue(4);
  mocks.getSync.mockResolvedValueOnce(syncDocument('c1')).mockResolvedValueOnce(null);

  await syncLibrary();
  expect(state.library.map(row => row.id)).toEqual(['file-1']);
  expect(state.collectionItems?.map(row => row.item_id)).toEqual(['item-1', 'item-2']);
  expect(state.playlists).toEqual({ Road: ['item-2', 'item-1'] });
  expect(state.podcastSubscriptions[0]).toMatchObject({ id: 'sub-1', title: 'The Show' });
  expect(state.saved).toEqual([{ item_id: 'item-2', keys: ['yt:B1111111111'], favourite: true }]);
  expect(mocks.applySyncedEntities).toHaveBeenCalledWith(syncDocument('c1').saved_entities, 4);

  const items = state.collectionItems;
  await syncLibrary();
  expect(mocks.getSync.mock.calls).toEqual([[undefined], ['c1']]);
  expect(state.collectionItems).toBe(items);
  expect(mocks.getLibrary).not.toHaveBeenCalled();
  expect(mocks.getCollection).not.toHaveBeenCalled();
  expect(mocks.getSaved).not.toHaveBeenCalled();
  expect(state.libraryError).toBe(false);
});

it('asks the Sync document for bookmarks only while the engine serves contract v1', async () => {
  const { syncLibrary } = await import('./library');
  mocks.servesContract.mockReturnValue(true);
  mocks.getSync.mockResolvedValue(null);
  await syncLibrary();
  const read = mocks.readSavedEntitiesFrom.mock.calls.at(-1)?.[0];
  expect(typeof read).toBe('function');

  mocks.servesContract.mockReturnValue(false);
  mocks.getLibrary.mockResolvedValueOnce(snapshot('a'));
  await syncLibrary();
  expect(mocks.readSavedEntitiesFrom).toHaveBeenLastCalledWith(undefined);
});

it('waits for the handshake once, and drops a sync the account changed under', async () => {
  const { syncLibrary, invalidateLibrarySync } = await import('./library');
  const handshake = deferred<boolean>();
  mocks.servesContract.mockReturnValueOnce(handshake.promise).mockReturnValue(true);
  mocks.getSync.mockResolvedValue(syncDocument('fresh'));
  const stale = syncLibrary();
  await vi.waitFor(() => expect(mocks.servesContract).toHaveBeenCalledOnce());
  invalidateLibrarySync();
  expect(mocks.forgetHandshake).toHaveBeenCalledOnce();
  await syncLibrary();
  handshake.resolve(true);
  await stale;
  expect(mocks.getSync).toHaveBeenCalledOnce();
});

it('keeps the last collection when a Sync document is not one', async () => {
  const { syncLibrary } = await import('./library');
  const { state } = await import('./core');
  mocks.servesContract.mockReturnValue(true);
  mocks.getSync.mockResolvedValueOnce(syncDocument('c1')).mockResolvedValueOnce({ v: 2 });
  await syncLibrary();
  await syncLibrary();
  expect(state.libraryError).toBe(true);
  expect(state.library.map(row => row.id)).toEqual(['file-1']);
});

it('holds the collection a Sync cursor names until the account changes', async () => {
  const { syncLibrary, holdsCollection, invalidateLibrarySync } = await import('./library');
  expect(holdsCollection('c1')).toBe(false);
  mocks.servesContract.mockReturnValue(true);
  mocks.getSync.mockResolvedValueOnce(syncDocument('c1'));
  await syncLibrary();
  expect(holdsCollection('c1')).toBe(true);
  expect(holdsCollection('c2')).toBe(false);
  // An engine that could not name the collection: always pull.
  expect(holdsCollection(null)).toBe(false);
  expect(holdsCollection(undefined)).toBe(false);
  invalidateLibrarySync();
  expect(holdsCollection('c1')).toBe(false);
});

it('does not acknowledge a collection whose bookmark projection was superseded by an edit', async () => {
  const { holdsCollection, syncLibrary } = await import('./library');
  mocks.servesContract.mockReturnValue(true);
  mocks.applySyncedEntities.mockReturnValueOnce(false);
  mocks.getSync.mockResolvedValue(syncDocument('new'));

  await syncLibrary();
  expect(holdsCollection('new')).toBe(false);
  await syncLibrary();
  expect(mocks.getSync.mock.calls).toEqual([[undefined], [undefined]]);
  expect(holdsCollection('new')).toBe(true);
});
