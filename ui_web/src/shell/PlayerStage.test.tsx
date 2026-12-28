import { fireEvent, render, screen } from '@solidjs/testing-library';
import { createResource, Suspense } from 'solid-js';
import { afterEach, describe, expect, it, vi } from 'vitest';

const { actions, state } = vi.hoisted(() => ({
  actions: {
    autoSkip: vi.fn(), cycleRepeat: vi.fn(), next: vi.fn(), prev: vi.fn(),
    seekBy: vi.fn(), seek: vi.fn(), setVolume: vi.fn(), startRadio: vi.fn(), toggleMute: vi.fn(),
    togglePlay: vi.fn(), toggleShuffle: vi.fn(),
  },
  state: {
    library: [],
    saved: [],
    playback: {
      currentTrack: { id: 'track-1', title: 'Still visible', artist: 'Artist', source: 'preview' as const },
      currentTime: 0,
      duration: 180,
      isLoading: false,
      loadError: false,
      isPlaying: true,
      muted: false,
      volume: 0.8,
      queue: [{ id: 'track-1' }],
      repeat: 'off' as const,
      shuffle: false,
    },
  },
}));

vi.mock('@solidjs/router', () => ({ useNavigate: () => vi.fn() }));
vi.mock('../stores', () => ({ actions, state, isSavedTrack: () => false }));
vi.mock('../lib/config', () => ({ apiOrigin: () => '', mediaOrigin: () => '', artworkUrl: (url?: string | null) => url || undefined }));
vi.mock('../lib/i18n', () => ({ t: (key: string) => key }));
vi.mock('../design/ActionMenu', () => ({ openActionMenu: vi.fn() }));

import { PlayerStage as BasePlayerStage } from './PlayerStage';
import { ShellProvider, type ShellProductConfig } from './productConfig';
import { setPlayerCompact } from '../lib/playerDock';

function PendingLyrics() {
  const [pending] = createResource(() => new Promise<string>(() => {}));
  return <div>{pending()}</div>;
}

const stageTestConfig: ShellProductConfig = {
  brand: { name: () => 'Soundsible' },
  navigation: { items: [], groups: [], defaultBottom: ['/'] },
  player: {
    modeLabel: () => 'nowPlaying.modeLabel',
    openStageTrackMenu: () => {},
    buildTrackMenu: () => [],
    auxiliaryPanel: {
      available: () => !((state.playback.currentTrack as { media_kind?: string } | null)?.media_kind === 'podcast_episode'),
      label: () => 'nowPlaying.showLyrics',
      activeLabel: () => 'nowPlaying.showCover',
      compactLabel: () => 'nowPlaying.lyricsLabel',
      loadingLabel: () => 'lyricsPanel.loading',
      icon: () => null,
      renderDesktop: () => <PendingLyrics />,
      renderCompact: () => <PendingLyrics />,
    },
  },
};

const PlayerStage: typeof BasePlayerStage = (props) => (
  <ShellProvider config={stageTestConfig}>
    <BasePlayerStage {...props} />
  </ShellProvider>
);

afterEach(() => {
  setPlayerCompact(false);
  localStorage.clear();
});

describe('PlayerStage lyrics transition', () => {
  it('keeps the stage mounted while lyrics are still loading inside Auto', () => {
    render(() => (
      <Suspense fallback={<div data-testid="auto-fallback" />}>
        <PlayerStage mode="auto" surfaceOpen />
      </Suspense>
    ));

    const toggles = screen.getAllByRole('button', { name: 'nowPlaying.showLyrics' });
    fireEvent.click(toggles[toggles.length - 1]);

    expect(screen.queryByTestId('auto-fallback')).not.toBeInTheDocument();
    expect(screen.getByText('Still visible')).toBeInTheDocument();
    expect(screen.getByRole('status', { name: 'lyricsPanel.loading' })).toBeInTheDocument();
  });

  it('uses perceptual position while sending linear gain to playback', () => {
    state.playback.volume = 0.1;
    actions.setVolume.mockClear();
    render(() => <PlayerStage mode="now-playing" surfaceOpen />);

    const slider = screen.getByRole('slider', { name: 'omnibar.volume' });
    expect(slider).toHaveValue('50');
    expect(slider).toHaveAttribute('aria-valuetext', '50%');

    fireEvent.input(slider, { target: { value: '50' } });
    expect(actions.setVolume).toHaveBeenCalledWith(expect.closeTo(0.1, 10));
  });

  it('keeps the Mute label and unpressed state when volume is 0 but playback is not muted', () => {
    const previousVolume = state.playback.volume;
    const previousMuted = state.playback.muted;
    state.playback.volume = 0;
    state.playback.muted = false;
    try {
      const first = render(() => <PlayerStage mode="now-playing" surfaceOpen />);
      const muteButton = screen.getByRole('button', { name: 'omnibar.mute' });
      expect(muteButton).toHaveAttribute('aria-pressed', 'false');
      expect(screen.queryByRole('button', { name: 'omnibar.unmute' })).toBeNull();
      first.unmount();

      state.playback.muted = true;
      render(() => <PlayerStage mode="now-playing" surfaceOpen />);
      expect(screen.getByRole('button', { name: 'omnibar.unmute' })).toHaveAttribute('aria-pressed', 'true');
    } finally {
      state.playback.volume = previousVolume;
      state.playback.muted = previousMuted;
    }
  });
});


describe('podcast transport', () => {
  it('uses time jumps for episodes and track navigation for music', () => {
    const original = state.playback.currentTrack;
    state.playback.currentTrack = { ...original, media_kind: 'podcast_episode' } as typeof original;
    actions.seekBy.mockClear();
    const view = render(() => <PlayerStage mode="now-playing" surfaceOpen />);
    fireEvent.click(screen.getByRole('button', { name: 'podcasts.skipBack' }));
    fireEvent.click(screen.getByRole('button', { name: 'podcasts.skipForward' }));
    expect(actions.seekBy.mock.calls).toEqual([[-15], [15]]);
    expect(screen.queryByRole('button', { name: 'common.next' })).not.toBeInTheDocument();
    view.unmount();
    state.playback.currentTrack = original;
    render(() => <PlayerStage mode="now-playing" surfaceOpen />);
    fireEvent.click(screen.getByRole('button', { name: 'common.next' }));
    expect(actions.next).toHaveBeenCalled();
  });

  it('omits the compact info overflow button for podcasts at wide fullscreen', () => {
    const original = state.playback.currentTrack;
    state.playback.currentTrack = { ...original, media_kind: 'podcast_episode' } as typeof original;
    try {
      setPlayerCompact(false);
      const { container, unmount } = render(() => <PlayerStage mode="now-playing" surfaceOpen />);
      expect(screen.getAllByRole('button', { name: 'common.more' })).toHaveLength(1);
      const infoButtons = container.querySelectorAll('[data-player-stage-mode="now-playing"] button');
      const compactMoreCount = Array.from(infoButtons).filter(
        (btn) => btn.getAttribute('aria-label') === 'common.more' && !btn.closest('[data-stage-actions]'),
      ).length;
      expect(compactMoreCount).toBe(0);
      unmount();

      setPlayerCompact(true);
      const compact = render(() => <PlayerStage mode="now-playing" surfaceOpen />);
      const compactBtns = Array.from(
        compact.container.querySelectorAll('[data-player-stage-mode="now-playing"] button'),
      ).filter(
        (btn) => btn.getAttribute('aria-label') === 'common.more' && !btn.closest('[data-stage-actions]'),
      );
      expect(compactBtns).toHaveLength(1);
    } finally {
      state.playback.currentTrack = original;
    }
  });
});

describe('PlayerStage touch seek isolation', () => {
  it('drags smoothly without leaking pointerdown/touchstart to parent carousels and commits once on release', () => {
    actions.seek.mockClear();
    const parentPointerDown = vi.fn();
    const parentTouchStart = vi.fn();
    const view = render(() => (
      <div onPointerDown={parentPointerDown} onTouchStart={parentTouchStart}>
        <PlayerStage mode="now-playing" surfaceOpen />
      </div>
    ));

    const slider = screen.getByRole('slider', { name: 'nowPlaying.seekLabel' });
    expect(slider.closest('[data-no-surface-swipe]')).not.toBeNull();
    vi.spyOn(slider, 'getBoundingClientRect').mockReturnValue({ left: 0, top: 0, width: 180, height: 44 } as DOMRect);

    const dispatchPointer = (type: string, clientX: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true });
      Object.assign(event, { pointerId: 1, pointerType: 'touch', isPrimary: true, clientX, clientY: 22, button: 0 });
      fireEvent(slider, event);
    };
    const touchStart = new Event('touchstart', { bubbles: true, cancelable: true });
    fireEvent(slider, touchStart);
    expect(parentTouchStart).not.toHaveBeenCalled();

    dispatchPointer('pointerdown', 45);
    expect(parentPointerDown).not.toHaveBeenCalled();
    expect(slider).toHaveValue('45');
    expect(actions.seek).not.toHaveBeenCalled();

    dispatchPointer('pointermove', 90);
    expect(slider).toHaveValue('90');
    expect(actions.seek).not.toHaveBeenCalled();

    dispatchPointer('pointerup', 90);
    expect(actions.seek).toHaveBeenCalledExactlyOnceWith(90);
    view.unmount();
  });

  it('aborts the seek on pointercancel without committing', () => {
    actions.seek.mockClear();
    render(() => <PlayerStage mode="now-playing" surfaceOpen />);
    const slider = screen.getByRole('slider', { name: 'nowPlaying.seekLabel' });
    vi.spyOn(slider, 'getBoundingClientRect').mockReturnValue({ left: 0, top: 0, width: 180, height: 44 } as DOMRect);

    const dispatchPointer = (type: string, clientX: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true });
      Object.assign(event, { pointerId: 1, pointerType: 'touch', isPrimary: true, clientX, clientY: 22, button: 0 });
      fireEvent(slider, event);
    };

    dispatchPointer('pointerdown', 45);
    dispatchPointer('pointermove', 120);
    dispatchPointer('pointercancel', 120);
    expect(actions.seek).not.toHaveBeenCalled();
    expect(slider).toHaveValue('0');
  });
});
