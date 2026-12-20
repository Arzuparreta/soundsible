import { createMemo, createSignal, type Accessor } from 'solid-js';
import type { Track } from '../../types/music';

export const selectableTrackKey = (track: Track): string => track.item_id ?? track.id;

export interface TrackSelectionController {
  active: Accessor<boolean>;
  enter: () => void;
  exit: () => void;
  toggleMode: () => void;
  isSelected: (track: Track) => boolean;
  select: (track: Track) => void;
  toggle: (track: Track) => void;
  selectAll: () => void;
  clear: () => void;
  selectedCount: Accessor<number>;
  selectedTracks: Accessor<Track[]>;
}

/** Manages multi-select state over a song list, retaining selections across sorts and filters. */
export function createTrackSelection(tracks: Accessor<readonly Track[]>): TrackSelectionController {
  const [active, setActive] = createSignal(false);
  const [selectedKeys, setSelectedKeys] = createSignal<ReadonlySet<string>>(new Set());

  const playableTracks = createMemo(() => tracks().filter((track) => !track.unavailable));
  const selectedTracks = createMemo(() => {
    const chosen = selectedKeys();
    return chosen.size ? playableTracks().filter((track) => chosen.has(selectableTrackKey(track))) : [];
  });
  const selectedCount = createMemo(() => selectedTracks().length);

  return {
    active,
    enter() {
      setActive(true);
    },
    exit() {
      setActive(false);
      setSelectedKeys(new Set<string>());
    },
    toggleMode() {
      if (active()) {
        setActive(false);
        setSelectedKeys(new Set<string>());
      } else {
        setActive(true);
      }
    },
    isSelected: (track) => selectedKeys().has(selectableTrackKey(track)),
    select(track) {
      if (track.unavailable) return;
      setActive(true);
      const key = selectableTrackKey(track);
      setSelectedKeys((prev) => {
        if (prev.has(key)) return prev;
        const next = new Set(prev);
        next.add(key);
        return next;
      });
    },
    toggle(track) {
      if (track.unavailable) return;
      const key = selectableTrackKey(track);
      setSelectedKeys((prev) => {
        const next = new Set(prev);
        if (next.has(key)) next.delete(key);
        else next.add(key);
        return next;
      });
    },
    selectAll() {
      setActive(true);
      setSelectedKeys(new Set(playableTracks().map(selectableTrackKey)));
    },
    clear() {
      setSelectedKeys(new Set<string>());
    },
    selectedCount,
    selectedTracks,
  };
}
