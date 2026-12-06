import { describe, expect, it } from 'vitest';
import {
  clearRequestEntries,
  createQueueEntry,
  isPendingEntry,
  removeCollectionEntries,
  removeGeneratedEntries,
  replaceWithCollection,
  replaceWithRadioInPlace,
  shuffleCollectionEntries,
  type PlaybackContextDescriptor,
} from './playbackQueue';
import { contextContinuation } from './queueProjection';
import type { Track } from '../types/music';

const album: PlaybackContextDescriptor = { id: 'album:record', kind: 'album', label: 'Record' };
const song = (id: string): Track => ({ id, title: id, artist: 'Band' });
const context = (...ids: string[]) =>
  ids.map((id, index) => createQueueEntry(song(id), 'context', 'album', album, index));
const request = (id: string) => createQueueEntry(song(id), 'manual', 'add_to_queue');

describe('the context continuation', () => {
  it('stands for what is left of the context, behind the requests', () => {
    const [a, b, c] = context('a', 'b', 'c');
    const queue = [a, request('asked'), b, c];
    const next = contextContinuation(queue, 0, false);
    expect(next?.context).toEqual(album);
    expect(next?.remaining).toBe(2);
    expect(next?.next).toBe(b);
  });

  it('is gone once nothing of the context is left to play', () => {
    const [a, b] = context('a', 'b');
    expect(contextContinuation([a, b, request('asked')], 1, false)).toBeNull();
    // Requests and generated music are never a context.
    expect(contextContinuation([a, request('x'), createQueueEntry(song('g'), 'generated', 'autoplay')], 0, false))
      .toBeNull();
  });

  it('goes round again with repeat-all, as long as there is something to come back to', () => {
    const [a, b] = context('a', 'b');
    const next = contextContinuation([a, b], 1, true);
    expect(next?.remaining).toBe(0);
    expect(next?.next).toBe(a);
    // A context of one song repeating is the song repeating, not a continuation.
    expect(contextContinuation([b], 0, true)).toBeNull();
  });
});

describe('unmatched context songs', () => {
  it('keeps the catalog reference on the occurrence', () => {
    const entry = createQueueEntry(
      { ...song('pending:x'), source: 'preview', pendingResolve: { catalogItemId: 'deezer:x', artist: 'Band', title: 'x' } },
      'context', 'album', album, 0,
    );
    expect(isPendingEntry(entry)).toBe(true);
    expect(isPendingEntry({ ...entry, pendingResolve: undefined })).toBe(false);
    expect(isPendingEntry(null)).toBe(false);
  });
});

describe('collective queue mutations', () => {
  it('replaces a collection while preserving explicit requests', () => {
    const oldQueue = [...context('a', 'b'), request('m1')];
    const nextTracks = [song('x'), song('y'), song('z')];
    const replaced = replaceWithCollection(oldQueue, 0, nextTracks, 1, album);
    expect(replaced.map((row) => [row.id, row.queueLane])).toEqual([
      ['x', 'context'],
      ['y', 'context'],
      ['m1', 'manual'],
      ['z', 'context'],
    ]);
  });

  it('promotes the playing track to Radio in place, dropping the old collection and keeping requests', () => {
    const [a, b, c] = context('a', 'b', 'c');
    const req = request('m1');
    const oldAuto = createQueueEntry(song('g1'), 'generated', 'autoplay');
    const { queue, index } = replaceWithRadioInPlace([a, req, b, c, oldAuto], 0, song('a'));
    expect(index).toBe(0);
    expect(queue.map((row) => [row.id, row.queueLane, row.queueSource])).toEqual([
      ['a', 'context', 'radio'],
      ['m1', 'manual', 'add_to_queue'],
    ]);
    expect(queue[0].queueContext).toEqual({ id: 'radio:a', kind: 'single', label: 'a' });
  });

  it('removes collection, generated, or request entries within their own lane', () => {
    const [a, b] = context('a', 'b');
    const req = request('m1');
    const radio = createQueueEntry(song('r1'), 'generated', 'radio');
    const auto = createQueueEntry(song('a1'), 'generated', 'autoplay');
    const queue = [a, req, b, radio, auto];

    expect(removeCollectionEntries(queue, 0).queue.map((row) => row.id)).toEqual(['a', 'm1', 'r1', 'a1']);
    expect(removeGeneratedEntries(queue, 0, 'autoplay').map((row) => row.id)).toEqual(['a', 'm1', 'b', 'r1']);
    expect(removeGeneratedEntries(queue, 0).map((row) => row.id)).toEqual(['a', 'm1', 'b']);
    expect(clearRequestEntries(queue, 0).map((row) => row.id)).toEqual(['a', 'b', 'r1', 'a1']);
  });

  it('shuffles and restores collection order without disturbing requests or generated lanes', () => {
    const [a, b, c, d] = context('a', 'b', 'c', 'd');
    const req = request('m1');
    const auto = createQueueEntry(song('a1'), 'generated', 'autoplay');
    const shuffledQueue = shuffleCollectionEntries([a, req, b, c, d, auto], 0, true);
    expect(shuffledQueue[0].id).toBe('a');
    expect(shuffledQueue[1].id).toBe('m1');
    expect(shuffledQueue.at(-1)?.id).toBe('a1');

    const restored = shuffleCollectionEntries(shuffledQueue, 0, false);
    expect(restored.map((row) => row.id)).toEqual(['a', 'm1', 'b', 'c', 'd', 'a1']);
  });
});
