import { afterEach, expect, it } from 'vitest';
import { collectionItemId } from './collection';
import { resetAccountState, setState } from './core';

afterEach(() => resetAccountState());

it('finds a search row’s library item through the entry it was just saved as', () => {
  setState('saved', [{ item_id: 'item-7', keys: ['yt:A1111111111'], title: 'Song', artist: 'Artist' }]);
  expect(collectionItemId({ id: 'A1111111111', source: 'preview', title: 'Song', artist: 'Artist' })).toBe('item-7');
});

it('prefers the item the song carries, then the file the library holds', () => {
  setState('library', [{ id: 'file-1', item_id: 'item-1', title: 'Song', artist: 'Artist' }]);
  expect(collectionItemId({ id: 'file-1', title: 'Song', artist: 'Artist', item_id: 'own' })).toBe('own');
  expect(collectionItemId({ id: 'file-1', title: 'Song', artist: 'Artist' })).toBe('item-1');
  expect(collectionItemId({ id: 'B1111111111', source: 'preview', title: 'Other', artist: 'Artist' })).toBeUndefined();
});
