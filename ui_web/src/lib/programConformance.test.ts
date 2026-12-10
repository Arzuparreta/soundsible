import { readFileSync } from 'node:fs';
import { URL as NodeURL } from 'node:url';
import { describe, expect, it } from 'vitest';
import { createQueueEntry, manualInsertIndex, withoutUpcoming } from './playbackQueue';

interface QueueVector {
  name: string;
  context: string[];
  generated: string[];
  queued: string[];
  next: string[];
  advance: number;
  beforeStop: string[];
  afterStop: string[];
}

const vectors: { version: number; cases: QueueVector[] } = JSON.parse(readFileSync(
  new NodeURL('../../../shared/contracts/program/queue-vectors.json', import.meta.url),
  'utf8',
));

describe('shared queue vectors', () => {
  for (const vector of vectors.cases) {
    it(vector.name, () => {
      const track = (id: string) => ({ id, title: id, artist: '', album: '', duration: 0 });
      const queue = [
        ...vector.context.map(id => createQueueEntry(track(id), 'context', 'album')),
        ...vector.generated.map(id => createQueueEntry(track(id), 'generated', 'radio')),
      ];
      const at = (position: 'next' | 'last') => manualInsertIndex(queue, 0, position);
      queue.splice(at('last'), 0, ...vector.queued.map(id =>
        createQueueEntry(track(id), 'manual', 'add_to_queue')));
      queue.splice(at('next'), 0, ...vector.next.map(id =>
        createQueueEntry(track(id), 'manual', 'play_next')));
      expect(queue.map(entry => entry.id)).toEqual(vector.beforeStop);
      expect(new Set(queue.map(entry => entry.queueId)).size).toBe(queue.length);
      expect(withoutUpcoming(queue, vector.advance, ['radio']).map(entry => entry.id)).toEqual(vector.afterStop);
    });
  }
});
