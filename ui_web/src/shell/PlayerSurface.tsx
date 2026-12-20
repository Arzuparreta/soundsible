import { hasPlayerFeature } from '../lib/playerPlatform';
import { createEffect, createMemo, createRenderEffect, createSignal, onCleanup, onMount, Show, Suspense, untrack } from 'solid-js';
import { Dynamic, Portal } from 'solid-js/web';
import { nowPlayingOpen, setNowPlayingOpen } from '../stores';
import { isCurrentTrackPodcast, player } from '../stores/player';
import { createEdgeSurface } from '../design/motion/edgeSurface';
import { isEditableTextControl } from '../lib/shortcuts';
import { t } from '../lib/i18n';
import {
  DOCK_WIDTH,
  PLAYER_COMPACT_BELOW,
  playerCompact,
  playerDocked,
  playerDockMaxWidth,
  playerDockWidth,
  playerDockWidthCustom,
  playerPresentation,
  setPlayerCompact,
  setPlayerDockWidth,
  setPlayerPresentation,
} from '../lib/playerDock';
import { desktopShell } from '../lib/shellLayout';
import { SeamReset } from './SeamReset';
import { Control } from '../design/Control';
import { connectLabel, openConnect } from './DeviceSheet';
import { ChevronDownIcon, OutputDeviceIcon } from '../design/icons';
import { StageBackdrop } from './StageBackdrop';
import stage from './StageSurface.module.css';
import { PlayerCompactDock } from './PlayerCompactDock';
import { PlayerMiniHeader } from './PlayerMiniHeader';
import { ProgressRing } from '../design/ProgressRing';
import { pageVisible } from '../lib/pageVisibility';
import type { NowPlayingMobilePanel } from './NowPlaying';
import { deferredPlayerView } from './deferredPlayerView';
import { recoverNowPlaying } from './nowPlayingRecovery';
import {
  ShellProvider,
  useProductConfig,
  type ShellPlayerSurfaceExtensions,
  type ShellProductConfig,
} from './productConfig';
import styles from './PlayerSurface.module.css';

function mergePlayerConfig(
  base: ShellProductConfig['player'],
  ext: ShellPlayerSurfaceExtensions | null,
): ShellProductConfig['player'] {
  if (!ext) return base;
  const merged = {} as ShellProductConfig['player'];
  Object.defineProperties(merged, Object.getOwnPropertyDescriptors(base));
  Object.defineProperties(merged, Object.getOwnPropertyDescriptors(ext));
  return merged;
}

const NowPlaying = deferredPlayerView<Parameters<typeof import('./NowPlaying').NowPlaying>[0]>(
  async () => ({ default: (await import('./NowPlaying')).NowPlaying }),
  async () => ({ default: await recoverNowPlaying() }),
);

/* Controls that own the touch themselves. Plain buttons are deliberately absent:
   in the mobile layout the queue rows *are* full-width buttons, so excluding
   them left most of the surface unswipeable. A tap never
   activates the gesture, and once it does the browser cancels the click. */
const SWIPE_EXCLUDED = 'input, textarea, select, [data-rail], [data-lyrics-scroll], [role="slider"], [role="separator"], [data-no-surface-swipe]';
/** Arrow keys move the docked column's edge by this much. */
const DOCK_KEY_STEP = 24;
type PlayerPanel = NowPlayingMobilePanel | string;

/**
 * The player environment shared by Now Playing and an optional secondary mode.
 * On a phone it is a sheet over the app; on a desktop it is docked as a column
 * beside the app, or fills the screen (lib/playerDock). Its composition follows
 * its own width, not the window's: a docked column is laid out the way a phone is.
 */
export function PlayerSurface() {
  const outerConfig = useProductConfig();
  const [surfaceExt, setSurfaceExt] = createSignal<ShellPlayerSurfaceExtensions | null>(null);
  onMount(() => {
    let cancelled = false;
    onCleanup(() => { cancelled = true; });
    void outerConfig.player.loadSurfaceExtensions?.().then(
      (ext) => { if (!cancelled) setSurfaceExt(ext); },
      () => {},
    );
  });
  const config = createMemo<ShellProductConfig>(() => ({
    ...outerConfig,
    player: mergePlayerConfig(outerConfig.player, surfaceExt()),
  }));
  const secondary = () => config().player.secondaryMode;
  const auxiliary = () => config().player.auxiliaryPanel;
  const [opened, setOpened] = createSignal(nowPlayingOpen());
  createEffect(() => { if (nowPlayingOpen()) setOpened(true); });
  let firstOpenNotified = false;
  createEffect(() => {
    const onFirstOpen = config().player.onFirstOpen;
    if (opened() && onFirstOpen && !firstOpenNotified) {
      firstOpenNotified = true;
      onFirstOpen();
    }
  });
  const current = createMemo(() => player().playback.currentTrack);
  const podcast = createMemo(isCurrentTrackPodcast);
  const auto = createMemo(() => Boolean(secondary()?.active()));
  const autoAvailable = createMemo(() => Boolean(secondary()?.available() && !podcast()));
  const auxAvailable = createMemo(() => Boolean(auxiliary()?.available() && current()));
  const [mobilePanel, setMobilePanel] = createSignal<PlayerPanel>('stage');
  const [compactLyrics, setCompactLyrics] = createSignal(false);
  const docked = playerDocked;
  let surfaceEl: HTMLDivElement | undefined;
  let lyricsToggleEl: HTMLButtonElement | undefined;
  let restoreFocus: HTMLElement | null = null;
  let wasAuto = auto();
  let focusFrame: number | undefined;

  const listPanel = createMemo<PlayerPanel>(() => (auto() ? (secondary()?.listPanelId ?? 'queue') : 'queue'));
  const isListPanel = createMemo(() => mobilePanel() === listPanel());
  const routeCount = createMemo(() => (auto() ? (secondary()?.listCount() ?? 0) : 0));

  const setPanel = (panel: PlayerPanel) => {
    setCompactLyrics(false);
    setMobilePanel(panel);
  };

  const restoreCompactLyricsFocus = () => {
    // Unmounting the compact lyrics overlay would drop focus to <body>; return
    // focus to its dock toggle (or Stage/surface when unmounted) so keyboard
    // navigation keeps its place.
    queueMicrotask(() => {
      const target = (lyricsToggleEl?.isConnected ? lyricsToggleEl : null)
        ?? surfaceEl?.querySelector<HTMLElement>('[data-player-tile="stage"]')
        ?? surfaceEl;
      target?.focus({ preventScroll: true });
    });
  };

  const closeCompactLyrics = () => {
    const active = document.activeElement;
    const focusOutsidePlayer = Boolean(
      active instanceof Node && active !== document.body && surfaceEl && !surfaceEl.contains(active),
    );
    setPanel('stage');
    if (!focusOutsidePlayer) restoreCompactLyricsFocus();
  };

  const toggleCompactLyrics = () => {
    if (!playerCompact() || !auxAvailable()) return;
    if (compactLyrics()) closeCompactLyrics();
    else setCompactLyrics(true);
  };

  const toggleListPanel = () => {
    const target = listPanel();
    setPanel(compactLyrics() || mobilePanel() !== target ? target : 'stage');
  };

  // Single source of truth for compact auxiliary view: leaving compact widths (e.g.
  // docked -> full screen) or losing availability clears it so narrowing again
  // later never unexpectedly reveals a stale panel.
  createEffect(() => {
    if ((!playerCompact() || !auxAvailable()) && untrack(compactLyrics)) {
      const lyricsEl = surfaceEl?.querySelector('[data-compact-lyrics]');
      const focusedInside = Boolean(
        document.activeElement instanceof Node && lyricsEl?.contains(document.activeElement),
      );
      setCompactLyrics(false);
      if (focusedInside && untrack(nowPlayingOpen)) restoreCompactLyricsFocus();
    }
  });

  createEffect(() => {
    const active = auto();
    requestAnimationFrame(() => {
      if (!surfaceEl) return;
      surfaceEl.scrollLeft = 0;
      surfaceEl.scrollTop = 0;
    });
    // Landing on the stage card, not opening the surface: what raises the
    // surface is the listener asking for Auto (`actions.enterAutoMode`), so a
    // session put back on boot — this device's own, or one picked up from
    // another — restores the workspace behind the collapsed shell instead of
    // throwing the player up over whatever they opened the app to do.
    if (active !== wasAuto) setPanel('stage');
    wasAuto = active;
  });

  const closeSurface = () => {
    if (!nowPlayingOpen()) return;
    setNowPlayingOpen(false);
  };

  const cancelFocusFrame = () => {
    if (focusFrame !== undefined) {
      cancelAnimationFrame(focusFrame);
      focusFrame = undefined;
    }
  };

  const surface = createEdgeSurface({
    edge: 'down',
    open: nowPlayingOpen,
    swipeExcluded: SWIPE_EXCLUDED,
    swipeDistance: 80,
    onEnterStart: () => {
      cancelFocusFrame();
      const active = document.activeElement;
      if (active instanceof HTMLElement && !surfaceEl?.contains(active) && active !== document.body) {
        restoreFocus = active;
      }
      setPanel('stage');
    },
    onEntered: () => {
      const active = document.activeElement;
      // Transfer focus before the fullscreen player stops painting the app.
      // Keep focus in the player, in a portal or next to a docked player.
      const covered = !docked() && active?.closest('#app');
      if (!active || active === document.body || active === restoreFocus || covered) {
        surfaceEl?.focus({ preventScroll: true });
      }
    },
    onExitStart: cancelFocusFrame,
    onExited: () => {
      setPanel('stage');
      focusFrame = requestAnimationFrame(() => {
        focusFrame = undefined;
        if (nowPlayingOpen()) return;
        const active = document.activeElement;
        if (active && active !== document.body && !surfaceEl?.contains(active)) return;
        restoreFocus?.focus({ preventScroll: true });
      });
    },
    onDragChange: (dragging) => {
      // Reveal the app before a fullscreen drag uncovers it.
      document.documentElement.toggleAttribute('data-player-swiping', dragging);
    },
    onDismiss: closeSurface,
  });

  const showNowPlaying = () => {
    if (auto()) secondary()?.onExit();
    setPanel('stage');
  };

  const showAuto = () => {
    if (!autoAvailable() || auto()) return;
    secondary()?.onEnter();
  };

  /** Arrow keys, Home and End walk the mode tabs without choosing one. */
  const moveModeFocus = (event: KeyboardEvent & { currentTarget: HTMLDivElement }) => {
    const tabs = [...event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]:not(:disabled)')];
    const from = tabs.indexOf(document.activeElement as HTMLButtonElement);
    if (from < 0 || tabs.length === 0) return;
    const to = event.key === 'ArrowRight' || event.key === 'ArrowDown' ? (from + 1) % tabs.length
      : event.key === 'ArrowLeft' || event.key === 'ArrowUp' ? (from - 1 + tabs.length) % tabs.length
        : event.key === 'Home' ? 0
          : event.key === 'End' ? tabs.length - 1
            : -1;
    if (to < 0) return;
    event.preventDefault();
    tabs[to].focus();
  };

  /** Docked beside the app, or over all of it. */
  const togglePresentation = () => setPlayerPresentation(playerPresentation() === 'docked' ? 'full' : 'docked');

  /** Drag the docked column's left edge to give it more room or less. */
  const startDockResize = (event: PointerEvent & { currentTarget: HTMLElement }) => {
    if (event.button !== 0) return;
    event.preventDefault();
    const handle = event.currentTarget;
    handle.setPointerCapture(event.pointerId);
    const move = (next: PointerEvent) => setPlayerDockWidth(window.innerWidth - next.clientX);
    const end = () => {
      handle.removeEventListener('pointermove', move);
      handle.removeEventListener('pointerup', end);
      handle.removeEventListener('pointercancel', end);
      delete document.documentElement.dataset.playerResizing;
    };
    document.documentElement.dataset.playerResizing = '';
    handle.addEventListener('pointermove', move);
    handle.addEventListener('pointerup', end);
    handle.addEventListener('pointercancel', end);
  };

  let dockEdgeEl: HTMLDivElement | undefined;
  const resizeDockByKey = (event: KeyboardEvent) => {
    if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
    event.preventDefault();
    setPlayerDockWidth(playerDockWidth() + (event.key === 'ArrowLeft' ? DOCK_KEY_STEP : -DOCK_KEY_STEP));
  };

  onMount(() => {
    if (!surfaceEl) return;
    // The surface measures itself: its own width, not the window's, decides
    // between the one-panel and the side-by-side composition.
    const measure = () => setPlayerCompact((surfaceEl?.getBoundingClientRect().width || window.innerWidth) < PLAYER_COMPACT_BELOW);
    const observer = typeof ResizeObserver === 'function' ? new ResizeObserver(measure) : null;
    observer?.observe(surfaceEl);
    measure();
    // See lib/shortcuts.ts for player Escape layering; external editable text controls keep Escape.
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isEditableTextControl(event.target as HTMLElement | null)) return;
      if (event.key === 'Escape' && nowPlayingOpen() && compactLyrics()) {
        event.preventDefault();
        event.stopPropagation();
        closeCompactLyrics();
      }
    };
    document.addEventListener('keydown', onKeyDown);
    onCleanup(() => {
      cancelFocusFrame();
      document.removeEventListener('keydown', onKeyDown);
      observer?.disconnect();
      delete document.documentElement.dataset.playerDocked;
      document.documentElement.style.removeProperty('--player-dock-width');
      delete document.documentElement.dataset.playerSurface;
      delete document.documentElement.dataset.playerSettled;
      delete document.documentElement.dataset.playerSwiping;
    });
  });

  // Mirror the surface state onto the app before motion measures the page.
  createRenderEffect(() => {
    if (typeof document === 'undefined') return;
    const root = document.documentElement;
    const open = nowPlayingOpen();
    if (open) root.dataset.playerSurface = auto() ? 'auto' : 'now-playing';
    else delete root.dataset.playerSurface;
    root.toggleAttribute('data-player-settled', open && surface.settled());
    root.toggleAttribute('data-player-docked', open && docked());
    root.style.setProperty('--player-dock-width', `${playerDockWidth()}px`);
  });

  const normalHidden = () => auto() || !nowPlayingOpen() || compactLyrics();
  const autoHidden = () => !auto() || !nowPlayingOpen() || compactLyrics();

  return (
    <Portal mount={typeof document !== 'undefined' ? document.body : undefined}>
      <ShellProvider config={config()}>
      {/* `data-player-stage` hands the whole room its material palette: the
          wallpaper filter, the glass, the lines and the rails all come from the
          --stage-* tokens, which flip with the theme (tokens.css). Now Playing,
          Auto and the browser panel are descendants, so they inherit it. */}
      <div
        ref={(el) => {
          surfaceEl = el;
          surface.ref(el);
        }}
        classList={{
          [stage.surface]: true,
          [styles.surface]: true,
          [styles.open]: nowPlayingOpen(),
          [styles.closing]: surface.closing() && !nowPlayingOpen(),
          [styles.auto]: auto(),
        }}
        data-player-surface-open={nowPlayingOpen() ? '' : undefined}
        data-docked={docked() ? '' : undefined}
        data-desktop-chrome={desktopShell() ? '' : undefined}
        data-compact={playerCompact() ? '' : undefined}
        data-surface-animating={surface.animating() ? '' : undefined}
        data-remote={player().remote ? '' : undefined}
        data-player-stage=""
        inert={!nowPlayingOpen()}
        aria-hidden={!nowPlayingOpen()}
        tabIndex={-1}
      >
        <Show when={docked()}>
          <div
            ref={dockEdgeEl}
            class={styles.dockEdge}
            role="separator"
            tabIndex={0}
            aria-orientation="vertical"
            aria-label={t('nowPlaying.resizeDock')}
            aria-valuemin={DOCK_WIDTH.min}
            aria-valuemax={playerDockMaxWidth()}
            aria-valuenow={playerDockWidth()}
            onPointerDown={startDockResize}
            onKeyDown={resizeDockByKey}
            onDblClick={() => setPlayerDockWidth(DOCK_WIDTH.default)}
          />
        </Show>
        <StageBackdrop
          visible={pageVisible() && (nowPlayingOpen() || surface.closing())}
          drift={nowPlayingOpen()}
          hideLayers={!nowPlayingOpen() && !surface.closing()}
          auto={auto()}
          autoWide={auto() && !docked()}
          playerMarks
        />

        <div class={styles.floatingChrome} data-no-surface-swipe="">
          <div class={styles.chromeLeft}>
            <Show when={hasPlayerFeature('remote')}>
            <Control
              class={styles.deviceButton}
              classList={{ [styles.deviceButtonActive]: player().remote, [styles.deviceButtonError]: player().unreachable }}
              aria-label={connectLabel()}
              title={connectLabel()}
              data-device-trigger="player-header"
              onClick={openConnect}
            >
              <OutputDeviceIcon size={18} />
              <Show when={player().remote}>
                <span class={styles.deviceButtonLabel}>{connectLabel()}</span>
              </Show>
            </Control>
            </Show>
            {/* Sits in the reserved second chromeLeft slot beside the device button
                so it stays in the top bar without overlapping PlayerMiniHeader. */}
            <Show when={docked() && playerDockWidthCustom()}>
              <SeamReset
                class={styles.dockReset}
                label={t('nowPlaying.resetDock')}
                onReset={() => {
                  setPlayerDockWidth(DOCK_WIDTH.default);
                  dockEdgeEl?.focus({ preventScroll: true });
                }}
              />
            </Show>
          </div>

          {/* Choosing a mode starts or ends the secondary mode, so the arrows only
            * move focus between the two (manual activation); Enter, Space or a
            * click makes the choice. Only the chosen one is in the Tab order. */}
          <Show when={secondary()}>
            {sec => (
              <div class={styles.modePill} role="tablist" aria-label={t('nowPlaying.modeSelector')} onKeyDown={moveModeFocus}>
                <button
                  id="now-playing-mode-normal"
                  classList={{ [styles.modeOption]: true, [styles.modeSelected]: !auto() }}
                  type="button"
                  role="tab"
                  aria-selected={!auto()}
                  aria-controls="now-playing-view"
                  tabIndex={auto() && autoAvailable() ? -1 : 0}
                  onClick={showNowPlaying}
                >
                  {t('nowPlaying.modeLabel')}
                </button>
                <button
                  id="now-playing-mode-dj"
                  classList={{ [styles.modeOption]: true, [styles.modeSelected]: auto() }}
                  type="button"
                  role="tab"
                  aria-selected={auto()}
                  aria-controls="auto-mode-view"
                  tabIndex={auto() ? 0 : -1}
                  disabled={!autoAvailable()}
                  onClick={showAuto}
                >
                  {sec().tabLabel()}
                  <Show when={sec().badge}>
                    {badge => <span class={styles.betaTag} aria-hidden="true">{badge()}</span>}
                  </Show>
                </button>
              </div>
            )}
          </Show>

          <div class={styles.chromeRight}>
            <Show when={desktopShell()}>
              <button
                class={styles.chromeButton}
                type="button"
                aria-label={t(playerPresentation() === 'docked' ? 'nowPlaying.fillScreen' : 'nowPlaying.dockBeside')}
                title={t(playerPresentation() === 'docked' ? 'nowPlaying.fillScreen' : 'nowPlaying.dockBeside')}
                onClick={togglePresentation}
              >
                <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                  <Show when={playerPresentation() === 'docked'} fallback={<path d="M9 4v5H4m11-5v5h5M4 15h5v5m11-5h-5v5" />}>
                    <path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5" />
                  </Show>
                </svg>
              </button>
            </Show>
            <button
              class={styles.chromeButton}
              type="button"
              aria-label={t('common.close')}
              onClick={() => closeSurface()}
            >
              <ChevronDownIcon />
            </button>
          </div>
        </div>

        {/* The phone header has no room for the device's name: it gets a line of its own. */}
        <Show when={playerCompact() && player().remote}>
          <Control
            class={styles.remoteBanner}
            classList={{ [styles.deviceButtonError]: player().unreachable }}
            data-no-surface-swipe=""
            data-device-trigger="player-banner"
            onClick={openConnect}
          >
            <OutputDeviceIcon size={14} />
            <span class={styles.deviceButtonLabel}>{connectLabel()}</span>
          </Control>
        </Show>

        <div
          id="now-playing-view"
          classList={{ [styles.view]: true, [styles.viewActive]: !auto() && !compactLyrics() }}
          role={!secondary() ? 'region' : 'tabpanel'}
          aria-label={!secondary() ? config().player.modeLabel() : undefined}
          aria-labelledby={!secondary() ? undefined : 'now-playing-mode-normal'}
          aria-hidden={normalHidden()}
          inert={normalHidden() ? true : undefined}
        >
          <Show when={opened()}>
            <NowPlaying
              mobilePanel={mobilePanel() as NowPlayingMobilePanel}
              onMobilePanelChange={setPanel}
              surfaceOpen={!normalHidden()}
              panelsReady={surface.settled()}
              onCloseSurface={closeSurface}
            />
          </Show>
        </div>

        <Show when={secondary()}>
          {sec => (
            <div
              id="auto-mode-view"
              classList={{ [styles.view]: true, [styles.viewActive]: auto() && !compactLyrics() }}
              role="tabpanel"
              aria-labelledby="now-playing-mode-dj"
              aria-hidden={autoHidden()}
              inert={autoHidden() ? true : undefined}
            >
              <Show when={auto()}>
                <Dynamic
                  component={sec().panel}
                  panel={mobilePanel()}
                  onPanelChange={setPanel}
                  surfaceOpen={!autoHidden()}
                  panelsReady={surface.settled()}
                />
              </Show>
            </div>
          )}
        </Show>

        <Show when={opened() && playerCompact() && compactLyrics() && auxiliary()}>
          {aux => (
            <section
              class={styles.compactLyricsView}
              aria-label={aux().compactLabel()}
              data-compact-lyrics=""
            >
              <PlayerMiniHeader mode={auto() ? 'auto' : 'now-playing'} onBack={closeCompactLyrics} />
              <div class={styles.compactLyricsBody}>
                {/* deferredPlayerView handles chunk fetch; Suspense covers async lookup. */}
                <Suspense fallback={
                  <div class={styles.autoLoading}>
                    <ProgressRing size={22} label={aux().loadingLabel()} />
                  </div>
                }>
                  {aux().renderCompact()}
                </Suspense>
              </div>
            </section>
          )}
        </Show>

        <Show when={playerCompact() && (current() || auto())}>
          <PlayerCompactDock
            auto={auto()}
            lyricsActive={compactLyrics()}
            listActive={!compactLyrics() && isListPanel()}
            listCount={routeCount()}
            surfaceOpen={nowPlayingOpen()}
            onToggleLyrics={toggleCompactLyrics}
            onToggleList={toggleListPanel}
            lyricsButtonRef={(element) => { lyricsToggleEl = element; }}
          />
        </Show>
      </div>
      </ShellProvider>
    </Portal>
  );
}
