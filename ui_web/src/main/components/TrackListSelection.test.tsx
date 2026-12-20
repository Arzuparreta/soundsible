import { fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '../../types/music';
import { createTrackSelection } from '../lib/trackSelection';

Object.defineProperty(HTMLElement.prototype, 'offsetWidth', { configurable: true, get: () => 400 });
Object.defineProperty(HTMLElement.prototype, 'offsetHeight', { configurable: true, get: () => 560 });

const addToPlaylist = vi.fn().mockResolvedValue(undefined);
const addTracksToPlaylist = vi.fn().mockResolvedValue(undefined);
const createPlaylist = vi.fn().mockResolvedValue(true);

vi.mock('@solidjs/router', () => ({
  useNavigate: () => vi.fn(),
  A: (props: { children: unknown; href: string }) => <a href={props.href}>{props.children as never}</a>,
}));

vi.mock('../../stores', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../stores')>();
  return {
    ...actual,
    state: {
      ...actual.state,
      playlists: { Mix: ['existing'] },
      librarySettings: {},
    },
    actions: {
      ...actual.actions,
      addToPlaylist: (...args: unknown[]) => addToPlaylist(...args),
      addTracksToPlaylist: (...args: unknown[]) => addTracksToPlaylist(...args),
      createPlaylist: (...args: unknown[]) => createPlaylist(...args),
    },
    isPlayingTrack: () => false,
    isSavedKeys: () => false,
    ownedTrackForKeys: () => undefined,
    downloadForKeys: () => undefined,
    favouriteRows: () => [],
    musicLibrary: () => [],
  };
});

vi.mock('../../stores/player', () => ({
  player: () => ({
    playback: { isLoading: false, currentTrack: null },
    autoMode: { active: false },
    actions: { playFrom: vi.fn() },
  }),
}));

vi.mock('../../lib/playerPlatform', () => ({
  playerPlatform: () => undefined,
  hasPlayerFeature: () => false,
}));

import TrackList from './TrackList';

const song = (id: string, title: string): Track => ({
  id,
  title,
  artist: 'Artist',
  album: 'Album',
  duration: 180,
});

describe('TrackList multi-select playlist addition', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('selects multiple songs without an extra selection bar line on screen', async () => {
    const tracks = [song('t1', 'First Song'), song('t2', 'Second Song'), song('t3', 'Third Song')];
    let selection!: ReturnType<typeof createTrackSelection>;

    const { container } = render(() => {
      selection = createTrackSelection(() => tracks);
      return <TrackList tracks={tracks} selection={selection} />;
    });

    selection.enter();
    expect(container.querySelector('[data-selection-bar]')).toBeNull();

    fireEvent.click(screen.getByRole('checkbox', { name: 'Select First Song' }));
    fireEvent.click(screen.getByRole('checkbox', { name: 'Select Third Song' }));

    expect(selection.selectedTracks()).toEqual([tracks[0], tracks[2]]);
    expect(selection.selectedCount()).toBe(2);

    selection.exit();
    await waitFor(() => expect(selection.active()).toBe(false));
  });

  it('enters selection mode and selects the pressed song on touch long press', async () => {
    vi.useFakeTimers();
    try {
      const tracks = [song('t1', 'First Song'), song('t2', 'Second Song')];
      let selection!: ReturnType<typeof createTrackSelection>;

      render(() => {
        selection = createTrackSelection(() => tracks);
        return <TrackList tracks={tracks} selection={selection} />;
      });

      expect(selection.active()).toBe(false);
      const rowTarget = screen.getByText('Second Song').closest('button, [data-row-main], [role="button"]') ?? screen.getByText('Second Song');
      rowTarget.dispatchEvent(new MouseEvent('pointerdown', { bubbles: true, cancelable: true }));
      const touchDown = new Event('pointerdown', { bubbles: true, cancelable: true }) as PointerEvent;
      Object.assign(touchDown, { pointerType: 'touch', isPrimary: true, pointerId: 1, clientX: 20, clientY: 20 });
      rowTarget.dispatchEvent(touchDown);

      await vi.advanceTimersByTimeAsync(500);
      expect(selection.active()).toBe(true);
      expect(selection.selectedTracks()).toEqual([tracks[1]]);
    } finally {
      vi.useRealTimers();
    }
  });
});
