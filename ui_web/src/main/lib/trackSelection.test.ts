import { createRoot, createSignal } from 'solid-js';
import { describe, expect, it } from 'vitest';
import type { Track } from '../../types/music';
import { createTrackSelection } from './trackSelection';

const track = (id: string, extra?: Partial<Track>): Track => ({
  id,
  title: `Track ${id}`,
  artist: 'Artist',
  album: 'Album',
  ...extra,
});

describe('createTrackSelection', () => {
  it('toggles mode, individual tracks, selectAll, and exit cleanup', () => {
    const [list, setList] = createSignal<Track[]>([
      track('a'),
      track('b', { item_id: 'item-b' }),
      track('c', { unavailable: true }),
    ]);
    let selection!: ReturnType<typeof createTrackSelection>;
    const dispose = createRoot((dispose) => {
      selection = createTrackSelection(list);
      return dispose;
    });

    expect(selection.active()).toBe(false);
    expect(selection.selectedCount()).toBe(0);

    selection.enter();
    expect(selection.active()).toBe(true);

    selection.toggle(list()[0]);
    selection.toggle(list()[1]);
    selection.toggle(list()[2]);
    expect(selection.isSelected(list()[0])).toBe(true);
    expect(selection.isSelected(list()[1])).toBe(true);
    expect(selection.isSelected(list()[2])).toBe(false);
    expect(selection.selectedTracks().map((t) => t.id)).toEqual(['a', 'b']);

    // Survives list resort/filtering using visible order.
    setList([list()[1], list()[0]]);
    expect(selection.selectedTracks().map((t) => t.id)).toEqual(['b', 'a']);

    selection.toggle(list()[0]);
    expect(selection.selectedTracks().map((t) => t.id)).toEqual(['a']);

    selection.selectAll();
    expect(selection.selectedCount()).toBe(2);

    selection.clear();
    expect(selection.selectedCount()).toBe(0);

    selection.selectAll();
    selection.exit();
    expect(selection.active()).toBe(false);
    expect(selection.selectedCount()).toBe(0);
    dispose();
  });
});
