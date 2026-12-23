import { fireEvent, render, screen } from '@solidjs/testing-library';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { RemotePlaybackState } from '../lib/api';
import { buildPlaybackSession } from '../lib/playbackSession';
import type { AutoModeState } from '../lib/generatedQueue';
import type { PlaybackQueueEntry } from '../lib/playbackQueue';

const store = vi.hoisted(() => ({ offered: null as unknown }));
const mockActions = vi.hoisted(() => ({ resumeHere: vi.fn(), dismissResume: vi.fn() }));
vi.mock('../stores', () => ({
  resumeState: () => store.offered,
  actions: mockActions,
}));

import { ResumeBanner } from './ResumeBanner';

const entry: PlaybackQueueEntry = {
  id: 't1',
  title: 'Hyperballad',
  artist: 'Björk',
  queueId: 'q1',
  queueLane: 'generated',
  queueSource: 'auto_mode',
};

const auto: AutoModeState = {
  active: true,
  profile: 'balanced',
  sources: [],
  heard: [],
  avoidedIdentities: [],
  transition: { status: 'idle' },
  pendingDirection: false,
  repairing: false,
  phase: 'ready',
  activity: null,
  plan: {},
  staleSeams: [],
};

function offer(active: boolean): RemotePlaybackState {
  return {
    device_id: 'dev2',
    device_name: 'Phone',
    track_id: 't1',
    track: entry,
    position_sec: 30,
    session: buildPlaybackSession({
      queue: [entry],
      index: 0,
      shuffle: false,
      repeat: 'off',
      auto: { ...auto, active },
    }),
  };
}

beforeEach(() => {
  store.offered = null;
  mockActions.resumeHere.mockReset();
  mockActions.dismissResume.mockReset();
});

describe('resume banner', () => {
  it('offers a DJ session as the DJ session it is', async () => {
    store.offered = offer(true);

    render(() => <ResumeBanner />);

    expect(await screen.findByText('Resume your DJ session?')).toBeVisible();
    expect(screen.getByText(/DJ session · from Phone/)).toBeVisible();
  });

  it('offers ordinary playback as ordinary playback', async () => {
    store.offered = offer(false);

    render(() => <ResumeBanner />);

    expect(await screen.findByText('Resume playback?')).toBeVisible();
    expect(screen.queryByText(/DJ session/)).not.toBeInTheDocument();
  });

  it('still offers a state published without a session at all', async () => {
    store.offered = { device_name: 'Phone', track_id: 't1', track: entry, position_sec: 30 };

    render(() => <ResumeBanner />);

    expect(await screen.findByText('Resume playback?')).toBeVisible();
    expect(screen.getByText(/Hyperballad/)).toBeVisible();
  });

  it('dismisses on close button, Escape key, swipe up, and horizontal swipe', async () => {
    store.offered = offer(false);
    render(() => <ResumeBanner />);
    const banner = await screen.findByRole('dialog');

    fireEvent.click(screen.getByRole('button', { name: 'Close' }));
    expect(mockActions.dismissResume).toHaveBeenCalledTimes(1);

    fireEvent.keyDown(window, { key: 'Escape' });
    expect(mockActions.dismissResume).toHaveBeenCalledTimes(2);

    // Short upward drag snaps back without dismissing.
    fireEvent.pointerDown(banner, { pointerId: 1, isPrimary: true, clientX: 180, clientY: 80 });
    fireEvent.pointerMove(banner, { pointerId: 1, isPrimary: true, clientX: 180, clientY: 60 });
    fireEvent.pointerUp(banner, { pointerId: 1, isPrimary: true, clientX: 180, clientY: 60 });
    expect(mockActions.dismissResume).toHaveBeenCalledTimes(2);

    // Full swipe up dismisses.
    fireEvent.pointerDown(banner, { pointerId: 2, isPrimary: true, clientX: 180, clientY: 100 });
    fireEvent.pointerMove(banner, { pointerId: 2, isPrimary: true, clientX: 180, clientY: 40 });
    fireEvent.pointerUp(banner, { pointerId: 2, isPrimary: true, clientX: 180, clientY: 40 });
    expect(mockActions.dismissResume).toHaveBeenCalledTimes(3);

    // Horizontal swipe dismisses.
    fireEvent.pointerDown(banner, { pointerId: 3, isPrimary: true, clientX: 100, clientY: 80 });
    fireEvent.pointerMove(banner, { pointerId: 3, isPrimary: true, clientX: 200, clientY: 82 });
    fireEvent.pointerUp(banner, { pointerId: 3, isPrimary: true, clientX: 200, clientY: 82 });
    expect(mockActions.dismissResume).toHaveBeenCalledTimes(4);
  });
});
