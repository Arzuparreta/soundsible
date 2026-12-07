import { cleanup, fireEvent, render, screen } from '@solidjs/testing-library';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { setPlayerCompact } from '../lib/playerDock';

const harness = vi.hoisted(() => ({
  actions: {
    enterAutoMode: vi.fn(),
    exitAutoMode: vi.fn(),
  },
  setOpen: undefined as undefined | ((open: boolean) => void),
  setState: undefined as undefined | ((...args: unknown[]) => void),
  mobileViewport: false,
  desktop: false,
}));

vi.mock('../lib/shellLayout', () => ({ desktopShell: () => harness.desktop }));

vi.mock('../stores', async () => {
  const { createSignal } = await vi.importActual<typeof import('solid-js')>('solid-js');
  const { createStore } = await vi.importActual<typeof import('solid-js/store')>('solid-js/store');
  const [open, setOpen] = createSignal(true);
  const [state, setState] = createStore({
    playback: {
      currentTrack: { id: 'current', title: 'Current', artist: 'Artist', cover: '/current.jpg' } as {
        id: string;
        title: string;
        artist: string;
        cover?: string;
        podcast_guid?: string;
      } | null,
      queue: [],
      index: 0,
    },
    autoMode: { active: false },
  });
  harness.setOpen = setOpen;
  harness.setState = setState as unknown as (...args: unknown[]) => void;
  harness.actions.enterAutoMode.mockImplementation(() => setState('autoMode', 'active', true));
  harness.actions.exitAutoMode.mockImplementation(() => setState('autoMode', 'active', false));
  return {
    actions: harness.actions,
    nowPlayingOpen: open,
    setNowPlayingOpen: setOpen,
    state,
  };
});

vi.mock('../lib/config', () => ({ apiOrigin: () => '', mediaOrigin: () => '', artworkUrl: (url?: string | null) => url || undefined }));
vi.mock('../lib/track', () => ({
  PODCAST_SKIP_SECONDS: 15,
  isPodcastTrack: (track: { podcast_guid?: string }) => Boolean(track.podcast_guid),
}));
vi.mock('../lib/i18n', () => ({ t: (key: string) => key }));
vi.mock('./NowPlaying', () => ({
  NowPlaying: (props: {
    mobilePanel: string;
    onMobilePanelChange: (panel: string) => void;
  }) => (
    <div data-testid="now-playing-view">
      {props.mobilePanel}
      <button type="button" onClick={() => props.onMobilePanelChange('queue')}>
        simulate swipe
      </button>
    </div>
  ),
}));
import { player, isCurrentTrackPodcast } from '../stores/player';
import { PlayerSurface as BasePlayerSurface } from './PlayerSurface';
import { ShellProvider, type ShellProductConfig } from './productConfig';

const surfaceTestConfig: ShellProductConfig = {
  brand: { name: () => 'Soundsible' },
  navigation: { items: [], groups: [], defaultBottom: ['/'] },
  player: {
    modeLabel: () => 'nowPlaying.modeLabel',
    secondaryMode: {
      id: 'dj',
      tabLabel: () => 'autoMode.label',
      badge: 'BETA',
      stageLabel: () => 'autoMode.panel.stage',
      available: () => !isCurrentTrackPodcast(),
      active: () => player().autoMode.active,
      onEnter: () => harness.actions.enterAutoMode(),
      onExit: () => harness.actions.exitAutoMode(),
      panel: (props) => (
        <div data-testid="auto-mode-view">
          {props.panel}
          <button type="button" onClick={() => props.onPanelChange('route')}>
            simulate auto swipe
          </button>
        </div>
      ),
      listPanelId: 'route',
      listLabel: () => 'autoMode.panel.route',
      listCount: () => 0,
      compactLabel: () => 'autoMode.mobile.controls',
    },
    auxiliaryPanel: {
      available: () => !isCurrentTrackPodcast(),
      label: () => 'nowPlaying.showLyrics',
      activeLabel: () => 'nowPlaying.showCover',
      compactLabel: () => 'nowPlaying.lyricsLabel',
      loadingLabel: () => 'lyricsPanel.loading',
      icon: () => null,
      renderDesktop: () => <div data-testid="lyrics-panel" />,
      renderCompact: () => <div data-testid="lyrics-panel" />,
    },
  },
};

const PlayerSurface = () => (
  <ShellProvider config={surfaceTestConfig}>
    <BasePlayerSurface />
  </ShellProvider>
);

beforeEach(() => {
  vi.stubGlobal('matchMedia', vi.fn((query: string) => ({
    matches: !query.includes('pointer: coarse') && !query.includes('prefers-reduced-motion') && harness.mobileViewport,
    media: query,
    onchange: null,
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
    addListener: vi.fn(),
    removeListener: vi.fn(),
    dispatchEvent: vi.fn(),
  })));
});

afterEach(() => {
  cleanup();
  harness.setOpen?.(true);
  harness.setState?.('autoMode', 'active', false);
  harness.setState?.('playback', 'currentTrack', {
    id: 'current',
    title: 'Current',
    artist: 'Artist',
    cover: '/current.jpg',
    podcast_guid: undefined,
  });
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  harness.mobileViewport = false;
  harness.desktop = false;
  Object.defineProperty(window, 'innerWidth', { value: 1024, configurable: true });
  setPlayerCompact(false);
  localStorage.clear();
  delete document.documentElement.dataset.playerSurface;
  delete document.documentElement.dataset.playerDocked;
});

function setCompactViewport(width = 390) {
  harness.mobileViewport = true;
  Object.defineProperty(window, 'innerWidth', { value: width, configurable: true });
  setPlayerCompact(true);
}

/** jsdom has no touch input, so the gesture is fed the shape it reads: an
    identified touch on `touches`, and the same one on `changedTouches`. */
function touch(type: 'touchstart' | 'touchmove' | 'touchend', x: number, y: number) {
  const event = new Event(type, { bubbles: true, cancelable: true });
  const point = { clientX: x, clientY: y, identifier: 1 };
  const list = { length: 1, item: () => point };
  Object.defineProperty(event, 'touches', {
    value: type === 'touchend' ? { length: 0, item: () => null } : list,
  });
  Object.defineProperty(event, 'changedTouches', { value: list });
  return event;
}

function swipeDown(target: Element) {
  target.dispatchEvent(touch('touchstart', 100, 100));
  target.dispatchEvent(touch('touchmove', 100, 140));
  target.dispatchEvent(touch('touchmove', 100, 240));
  target.dispatchEvent(touch('touchend', 100, 240));
}

function mockExit() {
  const surface = screen.getByTestId('now-playing-view').closest<HTMLElement>('[data-player-stage]')!;
  Object.defineProperty(surface, 'offsetHeight', { value: 800 });
  surface.style.setProperty('--motion-surface-exit-duration', '260ms');
  surface.style.setProperty('--motion-surface-exit-easing', 'ease-out');
  let finish!: () => void;
  const finished = new Promise<void>((resolve) => { finish = resolve; });
  const cancel = vi.fn();
  const animate = vi.fn(() => ({ cancel, finished }));
  surface.animate = animate as unknown as typeof surface.animate;
  return { surface, animate, finish, cancel };
}

describe('PlayerSurface', () => {
  it('uses the pill as the real Auto Mode switch', async () => {
    render(() => <PlayerSurface />);

    fireEvent.click(screen.getByRole('tab', { name: 'autoMode.label' }));
    expect(harness.actions.enterAutoMode).toHaveBeenCalledOnce();
    expect(await screen.findByTestId('auto-mode-view')).toBeInTheDocument();
    expect(document.documentElement).toHaveAttribute('data-player-surface', 'auto');

    fireEvent.click(screen.getByRole('tab', { name: 'nowPlaying.modeLabel' }));
    expect(harness.actions.exitAutoMode).toHaveBeenCalledOnce();
    expect(screen.queryByTestId('auto-mode-view')).not.toBeInTheDocument();
  });

  it('hides the surface without stopping a running Auto session', async () => {
    render(() => <PlayerSurface />);
    fireEvent.click(screen.getByRole('tab', { name: 'autoMode.label' }));
    await screen.findByTestId('auto-mode-view');

    fireEvent.click(screen.getByRole('button', { name: 'common.close' }));

    expect(harness.actions.exitAutoMode).not.toHaveBeenCalled();
    expect(screen.getByTestId('auto-mode-view')).toBeInTheDocument();
    expect(screen.getByTestId('auto-mode-view').closest('[aria-hidden]')).toHaveAttribute('aria-hidden', 'true');
    expect(document.documentElement).not.toHaveAttribute('data-player-surface');
  });

  it('stays out of the way when a restored session turns Auto on', async () => {
    // A session put back on boot flips the same flag a listener asking for Auto
    // does. Only the asking raises the surface, so the restore has to leave the
    // shell collapsed rather than covering whatever the app opened onto.
    harness.setOpen?.(false);
    render(() => <PlayerSurface />);

    harness.setState?.('autoMode', 'active', true);
    const view = await screen.findByTestId('auto-mode-view');

    expect(document.documentElement).not.toHaveAttribute('data-player-surface');
    expect(view.closest('[aria-hidden]')).toHaveAttribute('aria-hidden', 'true');
  });

  it('walks the mode tabs with the keyboard without switching modes', () => {
    render(() => <PlayerSurface />);
    const normal = screen.getByRole('tab', { name: 'nowPlaying.modeLabel' });
    const dj = screen.getByRole('tab', { name: 'autoMode.label' });

    // Only the chosen mode sits in the Tab order; its panel is named by it.
    expect(normal).toHaveAttribute('tabindex', '0');
    expect(dj).toHaveAttribute('tabindex', '-1');
    expect(document.getElementById('now-playing-view')).toHaveAttribute('aria-labelledby', normal.id);
    expect(document.getElementById('auto-mode-view')).toHaveAttribute('aria-labelledby', dj.id);

    normal.focus();
    fireEvent.keyDown(normal, { key: 'ArrowRight' });
    expect(dj).toHaveFocus();
    fireEvent.keyDown(dj, { key: 'ArrowRight' });
    expect(normal).toHaveFocus();
    fireEvent.keyDown(normal, { key: 'End' });
    expect(dj).toHaveFocus();
    fireEvent.keyDown(dj, { key: 'Home' });
    expect(normal).toHaveFocus();
    fireEvent.keyDown(normal, { key: 'ArrowLeft' });
    expect(dj).toHaveFocus();

    // Starting DJ is a decision with consequences for what plays: focus alone
    // never makes it.
    expect(harness.actions.enterAutoMode).not.toHaveBeenCalled();
    expect(normal).toHaveAttribute('aria-selected', 'true');

    fireEvent.click(dj);
    expect(harness.actions.enterAutoMode).toHaveBeenCalledOnce();
    expect(dj).toHaveAttribute('tabindex', '0');
    expect(normal).toHaveAttribute('tabindex', '-1');
  });

  it('claims the arrow keys on the mode tabs so they do not also seek', () => {
    render(() => <PlayerSurface />);
    const normal = screen.getByRole('tab', { name: 'nowPlaying.modeLabel' });
    normal.focus();

    const event = new KeyboardEvent('keydown', { key: 'ArrowRight', code: 'ArrowRight', bubbles: true, cancelable: true });
    normal.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(true);
  });

  it('keeps the Auto half visible but disabled for podcasts', () => {
    harness.setState?.('playback', 'currentTrack', {
      id: 'episode',
      title: 'Episode',
      artist: 'Show',
      podcast_guid: 'guid',
    });
    render(() => <PlayerSurface />);

    expect(screen.getByRole('tab', { name: 'autoMode.label' })).toBeDisabled();
    expect(screen.getByRole('tab', { name: 'nowPlaying.modeLabel' })).toHaveAttribute('aria-selected', 'true');

    const normal = screen.getByRole('tab', { name: 'nowPlaying.modeLabel' });
    normal.focus();
    fireEvent.keyDown(normal, { key: 'ArrowRight' });
    expect(normal).toHaveFocus();
  });

  it('toggles between Stage, Queue and Lyrics symmetrically through the compact bottom dock', () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('stage');

    const queueToggle = screen.getByRole('button', { name: 'nowPlaying.panel.queue' });
    expect(queueToggle).toHaveAttribute('aria-pressed', 'false');
    expect(queueToggle).not.toHaveAttribute('aria-current');

    fireEvent.click(queueToggle);
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('queue');
    expect(queueToggle).toHaveAttribute('aria-pressed', 'true');
    expect(queueToggle).not.toHaveAttribute('aria-current');

    // Pressing the active toggle returns straight to Stage.
    fireEvent.click(queueToggle);
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('stage');
    expect(queueToggle).toHaveAttribute('aria-pressed', 'false');
    expect(screen.queryByRole('button', { name: 'nowPlaying.panel.browser' })).toBeNull();
  });

  it('keeps the bottom dock toggle synced when the carousel reports a user swipe', () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const queueToggle = screen.getByRole('button', { name: 'nowPlaying.panel.queue' });

    expect(queueToggle).toHaveAttribute('aria-pressed', 'false');
    fireEvent.click(screen.getByRole('button', { name: 'simulate swipe' }));

    expect(queueToggle).toHaveAttribute('aria-pressed', 'true');
  });

  it('uses the same symmetric bottom dock toggle in Auto Mode', async () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    fireEvent.click(screen.getByRole('tab', { name: 'autoMode.label' }));
    await screen.findByTestId('auto-mode-view');
    const routeToggle = screen.getByRole('button', { name: 'autoMode.panel.route' });

    expect(routeToggle).toHaveAttribute('aria-pressed', 'false');
    fireEvent.click(screen.getByRole('button', { name: 'simulate auto swipe' }));
    expect(screen.getByTestId('auto-mode-view')).toHaveTextContent('route');
    expect(routeToggle).toHaveAttribute('aria-pressed', 'true');

    fireEvent.click(routeToggle);
    expect(screen.getByTestId('auto-mode-view')).toHaveTextContent('stage');
    expect(routeToggle).toHaveAttribute('aria-pressed', 'false');
  });

  it('resets the compact carousel only once the surface has animated out', async () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const { finish } = mockExit();

    fireEvent.click(screen.getByRole('button', { name: 'nowPlaying.panel.queue' }));
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('queue');

    fireEvent.click(screen.getByRole('button', { name: 'common.close' }));
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('queue');

    finish();
    await Promise.resolve();
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('stage');

    harness.setOpen?.(true);
    expect(screen.getByTestId('now-playing-view')).toHaveTextContent('stage');
  });

  it('gives a button close the whole travel to animate', () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const { animate } = mockExit();

    fireEvent.click(screen.getByRole('button', { name: 'common.close' }));

    expect(animate).toHaveBeenCalledWith(
      [{ transform: 'translateY(0px)' }, { transform: 'translateY(100%)' }],
      expect.objectContaining({ duration: 260 }),
    );
  });

  it('continues a released drag from where the finger left it', () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const { animate } = mockExit();

    swipeDown(screen.getByRole('button', { name: 'simulate swipe' }));

    expect(animate).toHaveBeenCalledWith(
      [{ transform: 'translateY(140px)' }, { transform: 'translateY(100%)' }],
      expect.objectContaining({ duration: expect.any(Number) }),
    );
  });

  it('drops the exit effect once the surface is off screen', async () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const { surface, finish, cancel } = mockExit();

    fireEvent.click(screen.getByRole('button', { name: 'common.close' }));
    finish();
    await Promise.resolve();

    expect(surface).not.toHaveAttribute('data-surface-animating');
    expect(cancel).toHaveBeenCalledOnce();
  });

  it('closes on a swipe that starts on a button', () => {
    // The queue rows and the browser cards are full-width buttons, so excluding
    // buttons from the gesture left most of the surface unswipeable.
    setCompactViewport();
    render(() => <PlayerSurface />);
    const surface = screen.getByTestId('now-playing-view').closest('[data-player-stage]')!;

    swipeDown(screen.getByRole('button', { name: 'simulate swipe' }));

    expect(surface).not.toHaveAttribute('data-player-surface-open');
  });

  it('leaves the gesture alone on controls that opted out', () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const surface = screen.getByTestId('now-playing-view').closest('[data-player-stage]')!;

    swipeDown(screen.getByRole('button', { name: 'nowPlaying.panel.queue' }));

    expect(surface).toHaveAttribute('data-player-surface-open');
  });

  it('ignores a swipe that reads as a horizontal panel change', () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const surface = screen.getByTestId('now-playing-view').closest('[data-player-stage]')!;
    const target = screen.getByRole('button', { name: 'simulate swipe' });

    target.dispatchEvent(touch('touchstart', 200, 100));
    target.dispatchEvent(touch('touchmove', 180, 104));
    target.dispatchEvent(touch('touchmove', 60, 240));
    target.dispatchEvent(touch('touchend', 60, 240));

    expect(surface).toHaveAttribute('data-player-surface-open');
  });

  it('inherits the surface swipe-down gesture in Auto Mode', async () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    fireEvent.click(screen.getByRole('tab', { name: 'autoMode.label' }));
    const target = await screen.findByRole('button', { name: 'simulate auto swipe' });
    const surface = target.closest('[data-player-stage]')!;

    swipeDown(target);

    expect(surface).not.toHaveAttribute('data-player-surface-open');
    expect(harness.actions.exitAutoMode).not.toHaveBeenCalled();
  });

  it('lets Escape close only compact lyrics and returns focus to the lyrics toggle', async () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const lyricsToggle = screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' });
    lyricsToggle.focus();
    fireEvent.click(lyricsToggle);

    const lyricsView = await screen.findByRole('region', { name: 'nowPlaying.lyricsLabel' });
    expect(lyricsView).toBeInTheDocument();

    const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    lyricsToggle.dispatchEvent(event);
    await Promise.resolve();

    expect(event.defaultPrevented).toBe(true);
    expect(screen.queryByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeNull();
    expect(lyricsView.closest('[data-player-stage]') ?? document.querySelector('[data-player-surface-open]')).not.toBeNull();
    expect(lyricsToggle).toHaveFocus();
  });

  it('lets Escape close the compact volume popover before closing compact lyrics', async () => {
    setCompactViewport(420);
    render(() => <PlayerSurface />);
    const lyricsToggle = screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' });
    fireEvent.click(lyricsToggle);
    expect(await screen.findByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeInTheDocument();

    const volumeButton = screen.getByRole('button', { name: 'omnibar.volume' });
    const enter = new Event('pointerenter', { bubbles: true });
    Object.defineProperty(enter, 'pointerType', { value: 'mouse' });
    volumeButton.dispatchEvent(enter);

    const slider = await screen.findByRole('slider', { name: 'omnibar.volume' });
    slider.focus();
    const firstEscape = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    slider.dispatchEvent(firstEscape);

    expect(firstEscape.defaultPrevented).toBe(true);
    expect(screen.queryByRole('slider', { name: 'omnibar.volume' })).toBeNull();
    expect(screen.getByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeInTheDocument();
    expect(volumeButton).toHaveFocus();

    const secondEscape = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    volumeButton.dispatchEvent(secondEscape);
    await Promise.resolve();

    expect(secondEscape.defaultPrevented).toBe(true);
    expect(screen.queryByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeNull();
    expect(lyricsToggle).toHaveFocus();
  });

  it('keeps the compact volume popover open on sibling lyrics scroll and restores trigger focus on ancestor scroll', async () => {
    harness.desktop = true;
    setCompactViewport(420);
    render(() => <PlayerSurface />);
    fireEvent.click(screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' }));
    const lyricsView = await screen.findByRole('region', { name: 'nowPlaying.lyricsLabel' });

    const volumeButton = screen.getByRole('button', { name: 'omnibar.volume' });
    const enter = new Event('pointerenter', { bubbles: true });
    Object.defineProperty(enter, 'pointerType', { value: 'mouse' });
    volumeButton.dispatchEvent(enter);

    const slider = await screen.findByRole('slider', { name: 'omnibar.volume' });
    slider.focus();
    expect(slider).toHaveFocus();

    // Browser scroll events do not bubble; document's capture listener still receives them.
    lyricsView.dispatchEvent(new Event('scroll'));
    await Promise.resolve();
    expect(screen.getByRole('slider', { name: 'omnibar.volume' })).toBeInTheDocument();
    expect(slider).toHaveFocus();

    document.dispatchEvent(new Event('scroll'));
    await Promise.resolve();
    expect(screen.queryByRole('slider', { name: 'omnibar.volume' })).toBeNull();
    expect(volumeButton).toHaveFocus();
  });

  it('ignores Escape while typing in a text field beside the docked player', async () => {
    harness.desktop = true;
    setCompactViewport(420);
    const input = document.createElement('input');
    input.type = 'search';
    document.body.appendChild(input);
    try {
      render(() => <PlayerSurface />);
      const lyricsToggle = screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' });
      fireEvent.click(lyricsToggle);
      expect(await screen.findByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeInTheDocument();

      input.focus();
      const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
      input.dispatchEvent(event);
      await Promise.resolve();

      expect(event.defaultPrevented).toBe(false);
      expect(screen.getByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeInTheDocument();
      expect(input).toHaveFocus();
    } finally {
      input.remove();
    }
  });

  it('leaves focus on an external button when Escape closes docked compact lyrics', async () => {
    harness.desktop = true;
    setCompactViewport(420);
    const externalButton = document.createElement('button');
    externalButton.type = 'button';
    externalButton.textContent = 'Library action';
    document.body.appendChild(externalButton);
    try {
      render(() => <PlayerSurface />);
      fireEvent.click(screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' }));
      expect(await screen.findByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeInTheDocument();

      externalButton.focus();
      const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
      externalButton.dispatchEvent(event);
      await Promise.resolve();

      expect(event.defaultPrevented).toBe(true);
      expect(screen.queryByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeNull();
      expect(externalButton).toHaveFocus();
    } finally {
      externalButton.remove();
    }
  });

  it('moves focus back inside the player when a podcast replaces compact lyrics', async () => {
    setCompactViewport();
    render(() => <PlayerSurface />);
    const surface = screen.getByTestId('now-playing-view').closest('[data-player-stage]')!;
    const lyricsToggle = screen.getByRole('button', { name: 'nowPlaying.lyricsLabel' });
    fireEvent.click(lyricsToggle);

    const lyricsView = await screen.findByRole('region', { name: 'nowPlaying.lyricsLabel' });
    const insideButton = lyricsView.querySelector('button')!;
    insideButton.focus();
    expect(insideButton).toHaveFocus();

    harness.setState?.('playback', 'currentTrack', {
      id: 'ep-1',
      title: 'Episode',
      artist: 'Show',
      podcast_guid: 'guid-1',
    });
    await Promise.resolve();

    expect(screen.queryByRole('region', { name: 'nowPlaying.lyricsLabel' })).toBeNull();
    expect(surface.contains(document.activeElement)).toBe(true);
    expect(document.activeElement).not.toBe(document.body);
  });

  it('opens docked beside the app on a desktop, and gives the app back its room', () => {
    harness.desktop = true;
    render(() => <PlayerSurface />);
    const surface = screen.getByTestId('now-playing-view').closest('[data-player-stage]')!;

    expect(surface).toHaveAttribute('data-docked');
    expect(document.documentElement).toHaveAttribute('data-player-docked');
    expect(screen.getByRole('separator', { name: 'nowPlaying.resizeDock' })).toBeInTheDocument();

    // Full screen is the other presentation, chosen from the header and kept.
    fireEvent.click(screen.getByRole('button', { name: 'nowPlaying.fillScreen' }));
    expect(surface).not.toHaveAttribute('data-docked');
    expect(document.documentElement).not.toHaveAttribute('data-player-docked');
    expect(localStorage.getItem('player:presentation:v1')).toBe('full');
    fireEvent.click(screen.getByRole('button', { name: 'nowPlaying.dockBeside' }));
    expect(surface).toHaveAttribute('data-docked');
  });

  it('resizes the docked column from the keyboard, within its bounds', () => {
    harness.desktop = true;
    render(() => <PlayerSurface />);
    const edge = screen.getByRole('separator', { name: 'nowPlaying.resizeDock' });
    const before = Number(edge.getAttribute('aria-valuenow'));

    fireEvent.keyDown(edge, { key: 'ArrowLeft' });
    expect(Number(edge.getAttribute('aria-valuenow'))).toBe(before + 24);
    for (let step = 0; step < 40; step += 1) fireEvent.keyDown(edge, { key: 'ArrowRight' });
    expect(Number(edge.getAttribute('aria-valuenow'))).toBe(360);
  });

  it('dismisses by dragging down when docked and leaves the resize edge alone', () => {
    harness.desktop = true;
    render(() => <PlayerSurface />);
    const target = screen.getByRole('button', { name: 'simulate swipe' });
    const surface = target.closest('[data-player-stage]');

    swipeDown(screen.getByRole('separator', { name: 'nowPlaying.resizeDock' }));
    expect(surface).toHaveAttribute('data-player-surface-open');
    swipeDown(target);
    expect(surface).not.toHaveAttribute('data-player-surface-open');
  });

  it('reserves and releases the docked column symmetrically before enter and exit settle', async () => {
    harness.desktop = true;
    harness.setOpen?.(false);
    render(() => <PlayerSurface />);
    const surface = document.querySelector<HTMLElement>('[data-player-stage]')!;
    surface.style.setProperty('--motion-surface-enter-duration', '300ms');
    surface.style.setProperty('--motion-surface-enter-easing', 'ease-out');
    surface.style.setProperty('--motion-surface-exit-duration', '260ms');
    surface.style.setProperty('--motion-surface-exit-easing', 'ease-out');
    const finishes: Array<() => void> = [];
    surface.animate = vi.fn(() => {
      let finish!: () => void;
      const finished = new Promise<void>((resolve) => { finish = resolve; });
      finishes.push(finish);
      return { cancel: vi.fn(), finished };
    }) as unknown as typeof surface.animate;

    // Opening reserves the docked column immediately while entrance is still animating.
    harness.setOpen?.(true);
    expect(document.documentElement).toHaveAttribute('data-player-docked');
    expect(document.documentElement).not.toHaveAttribute('data-player-settled');
    expect(surface).toHaveAttribute('data-surface-animating');

    finishes[0]();
    await Promise.resolve();
    expect(document.documentElement).toHaveAttribute('data-player-docked');
    expect(document.documentElement).toHaveAttribute('data-player-settled');
    expect(surface).not.toHaveAttribute('data-surface-animating');

    // Closing releases the docked column immediately at the start of the exit too.
    harness.setOpen?.(false);
    expect(document.documentElement).not.toHaveAttribute('data-player-docked');
    expect(document.documentElement).not.toHaveAttribute('data-player-settled');
    expect(surface).toHaveAttribute('data-surface-animating');

    finishes[1]();
    await Promise.resolve();
    expect(surface).not.toHaveAttribute('data-surface-animating');
  });

  it('never offers the docked or full-screen choice on a phone', () => {
    render(() => <PlayerSurface />);
    expect(screen.queryByRole('button', { name: 'nowPlaying.fillScreen' })).toBeNull();
    expect(screen.queryByRole('separator')).toBeNull();
  });
});
