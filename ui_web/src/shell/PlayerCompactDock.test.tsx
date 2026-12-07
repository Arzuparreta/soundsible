import { cleanup, fireEvent, render, screen } from '@solidjs/testing-library';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { setPlayerCompact } from '../lib/playerDock';

const harness = vi.hoisted(() => ({
  actions: {
    startRadio: vi.fn(),
    toggleMute: vi.fn(),
    setVolume: vi.fn(),
  },
  touchFormFactor: false,
  setState: undefined as undefined | ((...args: unknown[]) => void),
}));

vi.mock('../stores', async () => {
  const { createStore } = await vi.importActual<typeof import('solid-js/store')>('solid-js/store');
  const [state, setState] = createStore({
    playback: {
      currentTrack: { id: 'track-1', title: 'Track', artist: 'Artist' } as {
        id: string;
        title: string;
        artist: string;
        podcast_episode_guid?: string;
        media_kind?: 'track' | 'podcast_episode';
      } | null,
      volume: 0.8,
      muted: false,
    },
  });
  harness.setState = setState as unknown as (...args: unknown[]) => void;
  return {
    actions: harness.actions,
    state,
  };
});
vi.mock('../lib/i18n', () => ({ t: (key: string) => key }));
vi.mock('../lib/deviceIdentity', () => ({ isTouchFormFactor: () => harness.touchFormFactor }));

import { PlayerCompactDock } from './PlayerCompactDock';
import { ShellProvider, type ShellProductConfig } from './productConfig';
import styles from './PlayerCompactDock.module.css';

const dockTestConfig: ShellProductConfig = {
  brand: { name: () => 'Soundsible' },
  navigation: { items: [], groups: [], defaultBottom: ['/'] },
  player: {
    modeLabel: () => 'nowPlaying.modeLabel',
    secondaryMode: {
      id: 'dj',
      tabLabel: () => 'autoMode.label',
      stageLabel: () => 'autoMode.panel.stage',
      available: () => true,
      active: () => false,
      onEnter: () => {},
      onExit: () => {},
      panel: () => null,
      listPanelId: 'route',
      listLabel: () => 'autoMode.panel.route',
      listCount: () => 0,
    },
    auxiliaryPanel: {
      available: () => {
        const track = harness.setState ? undefined : undefined;
        void track;
        return !isPodcast;
      },
      label: () => 'nowPlaying.showLyrics',
      activeLabel: () => 'nowPlaying.showCover',
      compactLabel: () => 'nowPlaying.lyricsLabel',
      loadingLabel: () => 'lyricsPanel.loading',
      icon: () => null,
      renderDesktop: () => null,
      renderCompact: () => null,
    },
  },
};

let isPodcast = false;

beforeEach(() => {
  setPlayerCompact(true);
  isPodcast = false;
  harness.touchFormFactor = false;
  harness.setState?.('playback', {
    currentTrack: { id: 'track-1', title: 'Track', artist: 'Artist' },
    volume: 0.8,
    muted: false,
  });
  vi.clearAllMocks();
});

afterEach(() => {
  cleanup();
  isPodcast = false;
  setPlayerCompact(false);
});

function renderDock(overrides: Partial<Parameters<typeof PlayerCompactDock>[0]> = {}) {
  return render(() => (
    <ShellProvider config={dockTestConfig}>
      <PlayerCompactDock
        auto={false}
        lyricsActive={false}
        listActive={false}
        listCount={0}
        surfaceOpen
        onToggleLyrics={vi.fn()}
        onToggleList={vi.fn()}
        {...overrides}
      />
    </ShellProvider>
  ));
}

function openDesktopPopover(volumeButton: HTMLElement) {
  const enter = new Event('pointerenter', { bubbles: true });
  Object.defineProperty(enter, 'pointerType', { value: 'mouse' });
  volumeButton.dispatchEvent(enter);
}

describe('PlayerCompactDock', () => {
  it('keeps the Lyrics accessible name stable across active and inactive states', () => {
    const first = renderDock({ lyricsActive: false });
    const inactive = screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' });
    expect(inactive).toHaveAttribute('aria-pressed', 'false');
    expect(inactive).toHaveAttribute('title', 'nowPlaying.showLyrics');
    first.unmount();

    renderDock({ lyricsActive: true });
    const active = screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' });
    expect(active).toHaveAttribute('aria-pressed', 'true');
    expect(active).toHaveAttribute('title', 'nowPlaying.showCover');
    expect(screen.queryByRole('button', { name: 'nowPlaying.showCover' })).toBeNull();
  });

  it('opens the desktop volume popover on hover/Tab, scopes scroll, and lets external text inputs keep Escape', async () => {
    const siblingScroller = document.createElement('div');
    const externalInput = document.createElement('input');
    externalInput.type = 'search';
    document.body.append(siblingScroller, externalInput);
    try {
      renderDock();
      const volumeButton = screen.getByRole('button', { name: 'omnibar.volume' });
      expect(volumeButton).toHaveAttribute('aria-expanded', 'false');

      openDesktopPopover(volumeButton);
      const slider = await screen.findByRole('slider', { name: 'omnibar.volume' });
      expect(volumeButton).toHaveAttribute('aria-expanded', 'true');

      fireEvent.keyDown(volumeButton, { key: 'Tab' });
      expect(slider).toHaveFocus();

      siblingScroller.dispatchEvent(new Event('scroll'));
      await Promise.resolve();
      expect(screen.getByRole('slider', { name: 'omnibar.volume' })).toBeInTheDocument();
      expect(slider).toHaveFocus();

      const onSliderEscape = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
      slider.dispatchEvent(onSliderEscape);
      expect(onSliderEscape.defaultPrevented).toBe(true);
      expect(screen.queryByRole('slider', { name: 'omnibar.volume' })).toBeNull();
      expect(volumeButton).toHaveFocus();

      // Ancestor scroll dismisses and restores trigger focus.
      openDesktopPopover(volumeButton);
      const sliderAgain = await screen.findByRole('slider', { name: 'omnibar.volume' });
      sliderAgain.focus();
      document.dispatchEvent(new Event('scroll'));
      await Promise.resolve();
      expect(screen.queryByRole('slider', { name: 'omnibar.volume' })).toBeNull();
      expect(volumeButton).toHaveFocus();

      // Hover-opened popover while typing outside closes passively without stealing Escape.
      openDesktopPopover(volumeButton);
      await screen.findByRole('slider', { name: 'omnibar.volume' });
      externalInput.focus();
      const externalEscape = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
      externalInput.dispatchEvent(externalEscape);
      expect(externalEscape.defaultPrevented).toBe(false);
      expect(screen.queryByRole('slider', { name: 'omnibar.volume' })).toBeNull();
      expect(externalInput).toHaveFocus();
    } finally {
      siblingScroller.remove();
      externalInput.remove();
    }
  });

  it('acts as a direct mute toggle on mobile web and keeps Mute at volume 0', () => {
    harness.touchFormFactor = true;
    harness.setState?.('playback', 'volume', 0);
    harness.setState?.('playback', 'muted', false);

    const zeroUnmuted = renderDock();
    const muteBtn = screen.getByRole('button', { name: 'omnibar.mute' });
    expect(muteBtn).toHaveAttribute('aria-pressed', 'false');
    expect(muteBtn).not.toHaveClass(styles.dockIconOn);
    fireEvent.click(muteBtn);
    expect(harness.actions.toggleMute).toHaveBeenCalledOnce();
    expect(screen.queryByRole('slider', { name: 'omnibar.volume' })).toBeNull();
    zeroUnmuted.unmount();

    harness.setState?.('playback', 'muted', true);
    renderDock();
    const unmuteBtn = screen.getByRole('button', { name: 'omnibar.unmute' });
    expect(unmuteBtn).toHaveAttribute('aria-pressed', 'true');
    expect(unmuteBtn).toHaveClass(styles.dockIconOn);
  });

  it('hides Lyrics and Radio for podcasts and includes the Route count in its accessible name', () => {
    for (const episode of [
      { id: 'ep-1', title: 'Episode', artist: 'Show', podcast_episode_guid: 'guid-1' },
      { id: 'ep-2', title: 'Episode', artist: 'Show', media_kind: 'podcast_episode' as const },
    ]) {
      isPodcast = true;
      harness.setState?.('playback', 'currentTrack', episode);
      const podcastView = renderDock();
      expect(screen.queryByRole('button', { name: 'nowPlaying.lyricsLabel' })).toBeNull();
      expect(screen.queryByRole('button', { name: 'trackActions.startRadio' })).toBeNull();
      expect(screen.getByRole('button', { name: 'nowPlaying.panel.queue' })).toBeInTheDocument();
      podcastView.unmount();
    }

    isPodcast = false;
    harness.setState?.('playback', 'currentTrack', { id: 'track-1', title: 'Track', artist: 'Artist' });
    renderDock({ auto: true, listCount: 4 });
    expect(screen.getByRole('button', { name: 'autoMode.panel.route 4' })).toHaveTextContent('4');
    expect(screen.queryByRole('button', { name: 'trackActions.startRadio' })).toBeNull();
  });
});
