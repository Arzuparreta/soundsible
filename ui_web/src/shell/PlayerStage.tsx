import { createEffect, createMemo, createSignal, Match, onCleanup, onMount, Show, Suspense, Switch, untrack, type JSX } from 'solid-js';
import { advancePlayback, isCurrentTrackPodcast, player } from '../stores/player';
import { clockTime } from '../lib/format';
import { claimHoldGesture } from '../lib/holdGesture';
import { shieldGhostClicks } from '../lib/ghostClick';
import { pageVisible } from '../lib/pageVisibility';
import { trackCoverUrl } from '../lib/media';
import { CoverImage } from './CoverImage';
import { responsiveTapConstants } from '../lib/responsiveTap';
import { createLayoutMotion } from '../design/motion/layoutMotion';
import { isEditableTextControl } from '../lib/shortcuts';
import { PODCAST_SKIP_SECONDS } from '../lib/track';
import { t } from '../lib/i18n';
import { Control } from '../design/Control';
import { isTouchFormFactor } from '../lib/deviceIdentity';
import { playerCompact } from '../lib/playerDock';
import { MoreIcon, NextFilledIcon, PauseFilledIcon, PlayFilledIcon, PrevFilledIcon, RefreshIcon, RepeatIcon, ShuffleIcon, VolumeIcon, menuIcons } from '../design/icons';
import { ProgressRing } from '../design/ProgressRing';
import { VolumeRange } from './VolumeRange';
import { isPlaybackSilent } from '../stores/player';
import type { Track } from '../types/music';
import { openActionMenu } from '../design/ActionMenu';
import { useProductConfig } from './productConfig';
import { StageByline, StageTitle } from './StageText';
import styles from './NowPlaying.module.css';

export type PlayerStageMode = 'now-playing' | 'auto';

export function PlayerStage(props: {
  mode: PlayerStageMode;
  surfaceOpen: boolean;
  onCloseSurface?: () => void;
  onTrackDragStart?: (event: DragEvent, track: Track) => void;
  onCarryTrack?: (track: Track) => void;
  /** What the stage says with no track. Auto tells the story of its opening. */
  empty?: JSX.Element;
}) {
  const config = useProductConfig();
  const aux = () => config.player.auxiliaryPanel;
  const track = createMemo(() => player().playback.currentTrack);
  const podcast = createMemo(isCurrentTrackPodcast);
  let rootEl: HTMLDivElement | undefined;
  let carryTimer: number | undefined;
  let carryStart: { x: number; y: number } | null = null;
  const cancelCarry = () => {
    if (carryTimer !== undefined) window.clearTimeout(carryTimer);
    carryTimer = undefined;
    carryStart = null;
  };
  // A held finger is never perfectly still: cancelling on any movement at all
  // made the long press a gesture only a mouse could land.
  const trackCarry = (event: PointerEvent) => {
    if (!carryStart) return;
    const slop = responsiveTapConstants.TAP_SLOP;
    if (Math.abs(event.clientX - carryStart.x) > slop || Math.abs(event.clientY - carryStart.y) > slop) {
      cancelCarry();
    }
  };

  const readDesktopLyrics = () => {
    try {
      const stored = localStorage.getItem('np:desktopLyrics');
      if (stored !== null) return stored === 'open';
      const legacy = localStorage.getItem('np:panelTab') === 'lyrics';
      localStorage.removeItem('np:panelTab');
      localStorage.setItem('np:desktopLyrics', legacy ? 'open' : 'closed');
      return legacy;
    } catch {
      return false;
    }
  };
  const [desktopLyrics, setDesktopLyrics] = createSignal(readDesktopLyrics());
  const desktopLyricsActive = createMemo(() => Boolean(aux()?.available()) && desktopLyrics());
  const loading = createMemo(() => player().playback.isLoading);
  const loadFailed = createMemo(() => player().playback.loadError);
  // Pointer drags scrub locally at display rate and commit once on release so
  // native bridge ticks and carousel/sheet gestures never fight the thumb.
  const [dragged, setDragged] = createSignal<number | null>(null);
  let seekInputEl: HTMLInputElement | undefined;
  let seekGesture: { id: number; touch: boolean } | null = null;
  let releaseSeekHold: (() => void) | undefined;
  let commitSeekTimer: number | undefined;
  const seekDuration = () => {
    const duration = player().playback.duration;
    return Number.isFinite(duration) && duration > 0 ? duration : 0;
  };
  const seekValueAt = (clientX: number, input: HTMLInputElement) => {
    const duration = seekDuration();
    if (duration <= 0) return 0;
    const rect = input.getBoundingClientRect();
    const ratio = Math.max(0, Math.min(1, (clientX - rect.left) / Math.max(1, rect.width)));
    return ratio * duration;
  };
  const endSeekGesture = (resetDragged: boolean) => {
    releaseSeekHold?.();
    releaseSeekHold = undefined;
    const active = seekGesture;
    seekGesture = null;
    if (active && seekInputEl?.hasPointerCapture?.(active.id)) {
      seekInputEl.releasePointerCapture(active.id);
    }
    if (resetDragged) {
      window.clearTimeout(commitSeekTimer);
      commitSeekTimer = undefined;
      setDragged(null);
    }
  };
  createEffect(() => {
    player().playback.currentTrack?.id;
    player().unreachable;
    pageVisible();
    props.surfaceOpen;
    endSeekGesture(true);
  });
  onCleanup(() => {
    endSeekGesture(false);
    window.clearTimeout(commitSeekTimer);
  });
  const position = createMemo<number>((previous) => {
    if (dragged() !== null) return dragged()!;
    if (!pageVisible()) return previous ?? untrack(() => player().playback.currentTime);
    return props.surfaceOpen ? player().playback.currentTime : untrack(() => player().playback.currentTime);
  });
  const seekPct = () => {
    const duration = player().playback.duration;
    return duration > 0 ? Math.min(100, (position() / duration) * 100) : 0;
  };
  const mobileWeb = isTouchFormFactor();

  const muteButton = () => (
    <Show when={player().can('transport.set_muted')}>
      <Control
        class={styles.actBtn}
        classList={{ [styles.actOn]: player().playback.muted }}
        aria-label={player().playback.muted ? t('omnibar.unmute') : t('omnibar.mute')}
        aria-pressed={player().playback.muted}
        aria-busy={player().pending('mute') || undefined}
        data-pending={player().pending('mute') || undefined}
        title={player().playback.muted ? t('omnibar.unmute') : t('omnibar.mute')}
        onClick={() => player().actions.toggleMute()}
      >
        <VolumeIcon muted={isPlaybackSilent()} size={20} />
      </Control>
    </Show>
  );

  const animateLayout = createLayoutMotion(() => rootEl?.querySelectorAll<HTMLElement>('[data-lyrics-morph]') ?? []);

  const toggleDesktopLyrics = () => {
    if (!aux()?.available()) return;
    const next = !desktopLyrics();
    animateLayout(() => setDesktopLyrics(next));
    try {
      localStorage.setItem('np:desktopLyrics', next ? 'open' : 'closed');
    } catch {
      /* storage disabled/full */
    }
  };

  onMount(() => {
    // See lib/shortcuts.ts for player Escape layering; range sliders are skipped so Escape folds desktop lyrics.
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isEditableTextControl(event.target as HTMLElement | null)) return;
      if (event.key === 'Escape' && props.surfaceOpen && !playerCompact() && desktopLyricsActive()) {
        event.preventDefault();
        event.stopPropagation();
        toggleDesktopLyrics();
      }
    };
    document.addEventListener('keydown', onKeyDown);
    onCleanup(() => document.removeEventListener('keydown', onKeyDown));
  });

  const openStageTrackMenu = (item: Track) => {
    config.player.openStageTrackMenu?.(item);
  };

  const openLyricsOverflow = () => {
    const current = track();
    if (!current) return;
    openActionMenu({
      title: current.title,
      subtitle: current.artist,
      actions: [
        ...(props.mode === 'now-playing' ? [
          {
            icon: menuIcons.shuffle(),
            label: t('nowPlaying.shuffle'),
            selected: player().playback.shuffle,
            onSelect: () => player().actions.toggleShuffle(),
          },
          {
            icon: menuIcons.repeat(),
            label: t('nowPlaying.repeat'),
            selected: player().playback.repeat !== 'off',
            onSelect: () => player().actions.cycleRepeat(),
          },
        ] : []),
        ...(aux()?.overflowActions?.(current, props.mode) ?? config.player.buildTrackMenu?.(current, { auto: props.mode === 'auto' }) ?? []),
      ],
    });
  };

  return (
    <>
      <div
        ref={rootEl}
        class={styles.body}
        classList={{ [styles.desktopLyricsStage]: desktopLyricsActive() }}
        data-player-stage-mode={props.mode}
        data-lyrics-stage={desktopLyricsActive() ? '' : undefined}
      >
        <Show when={track()} fallback={props.empty ?? <div class={styles.empty}>{t('nowPlaying.nothingPlaying')}</div>}>
          {(current) => (
            <>
              <div class={styles.media}>
                <div class={styles.visualFrame}>
                  <div
                    class={styles.visualSlot}
                    data-player-cover-slot=""
                    data-now-playing-cover-slot={props.mode === 'now-playing' ? '' : undefined}
                    data-auto-cover-slot={props.mode === 'auto' ? '' : undefined}
                    data-lyrics-morph=""
                  >
                    <div
                      class={styles.art}
                      style={{ position: 'relative', background: 'var(--bg-raised)' }}
                      role="img"
                      aria-label={current().title}
                      draggable={Boolean(props.onTrackDragStart)}
                      onDragStart={(event) => props.onTrackDragStart?.(event, current())}
                      onPointerDown={(event) => {
                        if (!props.onCarryTrack) return;
                        cancelCarry();
                        carryStart = { x: event.clientX, y: event.clientY };
                        carryTimer = window.setTimeout(() => props.onCarryTrack?.(current()), 460);
                      }}
                      onPointerMove={trackCarry}
                      onPointerUp={cancelCarry}
                      onPointerCancel={cancelCarry}
                    >
                      <CoverImage src={trackCoverUrl(current())} eager={props.surfaceOpen} />
                    </div>
                    <Show when={desktopLyricsActive() && aux()}>
                      {panel => (
                        <div class={styles.desktopLyrics}>
                          <Suspense fallback={
                            <div class={styles.lyricsPending}>
                              <ProgressRing size={22} label={panel().loadingLabel()} />
                            </div>
                          }>
                            {panel().renderDesktop()}
                          </Suspense>
                        </div>
                      )}
                    </Show>
                  </div>
                </div>
              </div>

              <div class={styles.controlsPanel}>
                <div class={styles.info} data-lyrics-morph="">
                  <div class={styles.meta}>
                    {config.player.renderStageMeta
                      ? config.player.renderStageMeta(current(), { onCloseSurface: props.onCloseSurface })
                      : (
                        <>
                          <StageTitle text={current().title} />
                          <StageByline>{current().artist}</StageByline>
                        </>
                      )}
                  </div>
                  <div class={styles.infoActions}>
                    {config.player.renderStageInfoActions?.(current(), { compact: playerCompact() })}
                    <Show when={playerCompact() && config.player.openStageTrackMenu}>
                      <Control
                        class={styles.actBtn}
                        aria-label={t('common.more')}
                        title={t('common.more')}
                        onClick={() => openStageTrackMenu(current())}
                      >
                        <MoreIcon size={20} />
                      </Control>
                    </Show>
                  </div>
                </div>

                <div
                  class={styles.seekWrap}
                  data-lyrics-morph=""
                  data-no-surface-swipe=""
                  data-seeking={dragged() !== null ? '' : undefined}
                  onPointerDown={(event) => event.stopPropagation()}
                  onTouchStart={(event) => event.stopPropagation()}
                  onTouchMove={(event) => {
                    if (event.cancelable) event.preventDefault();
                    event.stopPropagation();
                  }}
                >
                  <input
                    ref={seekInputEl}
                    class={styles.seek}
                    type="range"
                    min={0}
                    max={Math.max(1, seekDuration() || Math.floor(player().playback.duration))}
                    value={dragged() !== null ? position() : Math.floor(position())}
                    step={dragged() !== null ? 'any' : 1}
                    style={{ '--fill': `${seekPct()}%` }}
                    aria-label={t('nowPlaying.seekLabel')}
                    aria-busy={player().pending('seek') || undefined}
                    disabled={player().unreachable}
                    onPointerDown={(event) => {
                      event.stopPropagation();
                      if (!event.isPrimary || seekGesture || player().unreachable || seekDuration() <= 0) return;
                      if (event.pointerType === 'mouse' && event.button !== 0) return;
                      event.preventDefault();
                      if (event.pointerType === 'mouse') event.currentTarget.focus({ preventScroll: true });
                      else {
                        releaseSeekHold?.();
                        releaseSeekHold = claimHoldGesture();
                      }
                      window.clearTimeout(commitSeekTimer);
                      commitSeekTimer = undefined;
                      event.currentTarget.setPointerCapture?.(event.pointerId);
                      seekGesture = { id: event.pointerId, touch: event.pointerType !== 'mouse' };
                      setDragged(seekValueAt(event.clientX, event.currentTarget));
                    }}
                    onPointerMove={(event) => {
                      if (!seekGesture || event.pointerId !== seekGesture.id) return;
                      event.stopPropagation();
                      setDragged(seekValueAt(event.clientX, event.currentTarget));
                    }}
                    onPointerUp={(event) => {
                      if (!seekGesture || event.pointerId !== seekGesture.id) return;
                      event.stopPropagation();
                      const target = seekValueAt(event.clientX, event.currentTarget);
                      const isTouch = seekGesture.touch;
                      endSeekGesture(false);
                      if (isTouch) shieldGhostClicks();
                      if (!player().unreachable && seekDuration() > 0) {
                        setDragged(target);
                        player().actions.seek(target);
                        commitSeekTimer = window.setTimeout(() => {
                          commitSeekTimer = undefined;
                          setDragged(null);
                        }, 150);
                      } else {
                        setDragged(null);
                      }
                    }}
                    onPointerCancel={(event) => {
                      if (!seekGesture || event.pointerId !== seekGesture.id) return;
                      event.stopPropagation();
                      endSeekGesture(true);
                    }}
                    onLostPointerCapture={(event) => {
                      if (!seekGesture || event.pointerId !== seekGesture.id) return;
                      endSeekGesture(true);
                    }}
                    onInput={(event) => {
                      if (seekGesture) return;
                      const value = Number(event.currentTarget.value);
                      if (player().remote) setDragged(value);
                      else player().actions.seek(value);
                    }}
                    onChange={(event) => {
                      if (seekGesture || !player().remote) return;
                      setDragged(null);
                      player().actions.seek(Number(event.currentTarget.value));
                    }}
                  />
                  <div class={styles.times}>
                    <span>{clockTime(position())}</span>
                    <span>{clockTime(player().playback.duration)}</span>
                  </div>
                </div>

                <div class={styles.controls} data-lyrics-morph="">
                  <Show when={props.mode === 'now-playing'}>
                    <button
                      classList={{ [styles.toggle]: true, [styles.on]: player().playback.shuffle }}
                      type="button"
                      aria-label={t('nowPlaying.shuffle')}
                      aria-pressed={player().playback.shuffle}
                      aria-busy={player().pending('shuffle') || undefined}
                      data-pending={player().pending('shuffle') || undefined}
                      onClick={() => player().actions.toggleShuffle()}
                    >
                      <ShuffleIcon size={20} />
                    </button>
                  </Show>

                  <button
                    class={styles.ctrl}
                    type="button"
                    aria-label={podcast() ? t('podcasts.skipBack') : t('common.prev')}
                    aria-busy={player().pending('prev') || undefined}
                    data-pending={player().pending('prev') || undefined}
                    onClick={() => podcast() ? player().actions.seekBy(-PODCAST_SKIP_SECONDS) : player().actions.prev()}
                  >
                    {config.player.renderSkipIcon?.({ backward: true, size: 30 }) ?? <PrevFilledIcon size={30} />}
                  </button>

                  <button
                    class={styles.play}
                    type="button"
                    aria-label={loadFailed() ? t('common.retry') : player().playback.isPlaying ? t('common.pause') : t('common.play')}
                    aria-busy={loading() || player().pending('play')}
                    data-pending={player().pending('play') || undefined}
                    onClick={() => player().actions.togglePlay()}
                  >
                    <Switch>
                      <Match when={loadFailed()}>
                        <RefreshIcon size={30} />
                      </Match>
                      <Match when={loading()}>
                        <ProgressRing size={26} tone="on-accent" />
                      </Match>
                      <Match when={player().playback.isPlaying}>
                        <PauseFilledIcon size={32} />
                      </Match>
                      <Match when={true}>
                        <PlayFilledIcon size={32} />
                      </Match>
                    </Switch>
                  </button>

                  <button
                    class={styles.ctrl}
                    type="button"
                    aria-label={podcast() ? t('podcasts.skipForward') : t('common.next')}
                    aria-busy={player().pending('next') || undefined}
                    data-pending={player().pending('next') || undefined}
                    onClick={() => advancePlayback()}
                  >
                    {config.player.renderSkipIcon?.({ size: 30 }) ?? <NextFilledIcon size={30} />}
                  </button>

                  <Show when={props.mode === 'now-playing'}>
                    <button
                      classList={{ [styles.toggle]: true, [styles.on]: player().playback.repeat !== 'off' }}
                      type="button"
                      aria-label={t('nowPlaying.repeat')}
                      aria-busy={player().pending('repeat') || undefined}
                      data-pending={player().pending('repeat') || undefined}
                      onClick={() => player().actions.cycleRepeat()}
                    >
                      <RepeatIcon size={20} />
                      <Show when={player().playback.repeat === 'one'}>
                        <span class={styles.repeatOne}>1</span>
                      </Show>
                    </button>
                  </Show>
                </div>

                {/* Wide full-screen actions bar. Compact layouts own lyrics,
                    queue/route, radio and volume in PlayerSurface's persistent
                    bottom dock so they stay reachable across every view. */}
                <div class={styles.actionsBar} data-stage-actions="" data-lyrics-morph="">
                  <Show when={aux()?.available() ? aux() : undefined}>
                    {panel => (
                      <Control
                        class={`${styles.actBtn} ${styles.desktopLyricsToggle}`}
                        classList={{ [styles.actOn]: desktopLyricsActive() }}
                        aria-label={desktopLyricsActive() ? panel().activeLabel() : panel().label()}
                        title={desktopLyricsActive() ? panel().activeLabel() : panel().label()}
                        aria-pressed={desktopLyricsActive()}
                        onClick={toggleDesktopLyrics}
                      >
                        {panel().icon()}
                      </Control>
                    )}
                  </Show>

                  <Show when={player().can('transport.set_volume') && (!mobileWeb || player().can('transport.set_muted'))}>
                    <div
                      class={styles.volume}
                      data-no-surface-swipe=""
                      data-volume-control=""
                    >
                      {muteButton()}
                      <Show when={!mobileWeb}>
                        <span class={styles.volumePopover}><VolumeRange class={styles.volRange} /></span>
                      </Show>
                    </div>
                  </Show>

                  <Show when={config.player.openStageTrackMenu || (desktopLyricsActive() && config.player.buildTrackMenu)}>
                    <Control
                      class={styles.actBtn}
                      aria-label={t('common.more')}
                      title={t('common.more')}
                      onClick={() => desktopLyricsActive()
                        ? openLyricsOverflow()
                        : openStageTrackMenu(current())}
                    >
                      <MoreIcon size={20} />
                    </Control>
                  </Show>
                </div>
              </div>
            </>
          )}
        </Show>
      </div>
    </>
  );
}
