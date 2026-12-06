import { describe, expect, it } from 'vitest';
import { fixedContinuation } from './continuation';
import { createQueueEntry, type PlaybackContextDescriptor } from './playbackQueue';
import { projectNormalQueue } from './queueProjection';
import type { Track } from '../types/music';

const album: PlaybackContextDescriptor = { id: 'album:trip', kind: 'album', label: 'Trip' };
const song = (id: string): Track => ({ id, title: id, artist: 'Band' });
const [playing, next] = ['now', 'next'].map((id, index) => createQueueEntry(song(id), 'context', 'album', album, index));
const request = createQueueEntry(song('asked'), 'manual', 'add_to_queue');
const suggestion = createQueueEntry(song('similar'), 'generated', 'autoplay');
const project = (overrides: Partial<Parameters<typeof projectNormalQueue>[0]> = {}) => projectNormalQueue({
  queue: [playing, request, next, suggestion],
  index: 0,
  repeat: 'off',
  continuation: null,
  autoplayEnabled: true,
  planning: false,
  music: true,
  ...overrides,
});

describe('projectNormalQueue', () => {
  it('reads in play order and names what Autoplay follows', () => {
    const sections = project();
    expect(sections.map((section) => section.kind)).toEqual(['requests', 'collection', 'autoplay']);
    expect(sections[2]).toMatchObject({ on: true, after: 'Trip', entries: [suggestion] });
  });

  it('keeps the end of the queue visible when Autoplay is off, naming where playback stops', () => {
    const tail = project({ queue: [playing, request], continuation: { kind: 'off' } }).at(-1);
    expect(tail).toMatchObject({ kind: 'autoplay', on: false, after: 'asked', entries: [] });
    expect(project({ queue: [playing], autoplayEnabled: false }).at(-1)).toMatchObject({ after: 'now' });
  });

  it('shows Radio instead of Autoplay', () => {
    const radio = createQueueEntry(song('mix'), 'generated', 'radio');
    const sections = project({ queue: [playing, radio], continuation: fixedContinuation(song('now')), planning: true });
    expect(sections).toEqual([{ kind: 'radio', entries: [radio], seed: expect.objectContaining({ id: 'now' }), planning: true }]);
  });

  it('has no Autoplay end while a repeat or a podcast decides what follows', () => {
    expect(project({ repeat: 'all' }).map((section) => section.kind)).toEqual(['requests', 'collection']);
    expect(project({ music: false }).map((section) => section.kind)).toEqual(['requests', 'collection']);
  });
});
