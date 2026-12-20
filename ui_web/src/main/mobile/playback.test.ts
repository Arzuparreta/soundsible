import { expect, it, vi } from 'vitest';
import { createNativeTransport, mixedProgram, type NativePlaybackPlugin } from './playback';
import { programTrack } from '../lib/program/tracks';
import type { Track } from '../../types/music';
const one = { id: 'one', title: 'one', artist: 'artist' } as Track;
const preview = { ...one, id: 'A1111111111', source: 'preview', youtube_id: 'B1111111111' } as Track;
it('preserves mixed order, duplicates and selected index while excluding unresolved entries', () => {
  const unresolved = { ...preview, id: 'yt:pending' };
  const queue = mixedProgram([unresolved, preview, one, preview], 3);
  expect(queue.tracks.map(t => [t.source, t.id])).toEqual([['preview', preview.id], ['local', 'one'], ['preview', preview.id]]);
  expect(queue.index).toBe(2);
  expect(mixedProgram([unresolved, one], 0).index).toBe(-1);
});
it('rejects podcast previews and unsafe ids without trusting URLs or youtube_id', () => {
  for (const id of ['', '../escape', 'A111111111é', 'a'.repeat(12)]) expect(programTrack({ ...preview, id })).toBeNull();
  expect(programTrack({ ...preview, podcast_episode_guid: 'episode' })).toBeNull();
  expect(programTrack({ ...preview, source: 'unknown' } as unknown as Track)).toBeNull();
  expect(programTrack({ ...one, id: '   ' })).toBeNull();
  expect(programTrack(preview)?.id).toBe(preview.id);
});
it('rehydrates compact position ticks from the last full queue snapshot', async () => {
  let emit!: (payload: Record<string, unknown>) => void;
  const plugin = {
    state: vi.fn().mockResolvedValue({
      generation: 2, sequence: 3, ready: true, playing: true, playWhenReady: true, errorKind: '', state: 3,
      index: 0, id: 'two', title: 'Two', artist: 'Artist', queueToken: 'q2', programToken: 'p2', queueRevision: 2,
      items: [{ key: 'k2', source: 'local', id: 'two', title: 'Two', artist: 'Artist' }], queue: ['two'],
      positionMs: 0, durationMs: 1000, error: 0, errorStatus: 0, shuffle: false, repeat: 0, hasNext: false, hasPrevious: false,
    }),
    command: vi.fn(),
    addListener: vi.fn(async (_event, cb) => {
      emit = cb as unknown as (payload: Record<string, unknown>) => void;
      return { remove: vi.fn().mockResolvedValue(undefined) };
    }),
  } as unknown as NativePlaybackPlugin;
  const transport = createNativeTransport(plugin);

  const received: Array<{ queue: string[]; positionMs: number; index: number }> = [];
  const stop = await transport.listen(next => {
    received.push({ queue: next.queue, positionMs: next.positionMs, index: next.index });
  });

  emit({
    generation: 1, sequence: 1, ready: true, playing: true, playWhenReady: true, errorKind: '', state: 3,
    index: 0, id: 'one', title: 'One', artist: 'Artist', queueToken: 'q1', programToken: 'p1', queueRevision: 1,
    items: [{ key: 'k1', source: 'local', id: 'one', title: 'One', artist: 'Artist' }], queue: ['one'],
    positionMs: 100, durationMs: 1000, error: 0, errorStatus: 0, shuffle: false, repeat: 0, hasNext: false, hasPrevious: false,
  });
  emit({
    generation: 1, sequence: 2, ready: true, playing: true, playWhenReady: true, errorKind: '', state: 3,
    index: 0, id: 'one', title: 'One', artist: 'Artist', queueToken: 'q1', programToken: 'p1', queueRevision: 1,
    positionMs: 600, durationMs: 1000, error: 0, errorStatus: 0, shuffle: false, repeat: 0, hasNext: false, hasPrevious: false,
  });
  expect(received).toEqual([
    { queue: ['one'], positionMs: 100, index: 0 },
    { queue: ['one'], positionMs: 600, index: 0 },
  ]);

  emit({
    generation: 2, sequence: 3, ready: true, playing: true, playWhenReady: true, errorKind: '', state: 3,
    index: 0, id: 'two', title: 'Two', artist: 'Artist', queueToken: 'q2', programToken: 'p2', queueRevision: 2,
    positionMs: 0, durationMs: 1000, error: 0, errorStatus: 0, shuffle: false, repeat: 0, hasNext: false, hasPrevious: false,
  });
  await vi.waitFor(() => expect(plugin.state).toHaveBeenCalledTimes(1));
  expect(received.at(-1)).toEqual({ queue: ['two'], positionMs: 0, index: 0 });
  await stop();
});
