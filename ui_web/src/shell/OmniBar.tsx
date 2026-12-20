import { hasPlayerFeature } from '../lib/playerPlatform';
import { createMemo, createSignal, onCleanup, Match, Show, Switch, type JSX } from 'solid-js';
import { state, setNowPlayingOpen } from '../stores';
import { advancePlayback, isPlaybackSilent, player } from '../stores/player';
import { isPodcastTrack } from '../lib/track';
import { trackCoverUrl } from '../lib/media';
import { desktopShell } from '../lib/shellLayout';
import { CoverGlass } from './CoverGlass';
import { OmniSeek } from './OmniSeek';
import { useProductConfig } from './productConfig';
import { t } from '../lib/i18n';
import { linkFits, linkReading, mbps, trackKbps } from '../lib/linkQuality';
import { gainToVolumePosition, nudgeVolumeGain, volumePositionToGain } from '../lib/volumeScale';
import { VOLUME_STEP } from '../lib/shortcuts';
import { Control } from '../design/Control';
import { connectLabel, openConnect } from './DeviceSheet';
import { NextFilledIcon, OutputDeviceIcon, PauseFilledIcon, PlayFilledIcon, RefreshIcon, VolumeIcon } from '../design/icons';
import { ProgressRing } from '../design/ProgressRing';
import { AmbientStageBackdrop } from './StageSurface';
import stage from './StageSurface.module.css';
import styles from './OmniBar.module.css';

/** Persistent mini-player. Progress line + tap-to-expand + play/pause + next. */
export function OmniBar() {
  const current = createMemo(() => player().playback.currentTrack);
  const podcast = createMemo(() => Boolean(current() && isPodcastTrack(current()!)));
  const [swipeOffset, setSwipeOffset] = createSignal(0);
  let swipe: { id: number; x: number; y: number; captured: boolean } | null = null;
  let suppressClick = false;
  const mobile = () => !desktopShell();
  const isRemote = () => player().remote;
  const unreachable = () => player().unreachable;
  const resetSwipe = () => { swipe = null; setSwipeOffset(0); };
  const startSwipe: JSX.EventHandler<HTMLDivElement, PointerEvent> = event => {
    suppressClick = false;
    if (swipe || !event.isPrimary) { resetSwipe(); return; }
    if (!mobile() || event.pointerType !== 'touch' || !current() || isRemote()) return;
    swipe = { id: event.pointerId, x: event.clientX, y: event.clientY, captured: false };
  };
  const moveSwipe: JSX.EventHandler<HTMLDivElement, PointerEvent> = event => {
    if (!swipe || event.pointerId !== swipe.id) return;
    const dx = event.clientX - swipe.x;
    const dy = Math.abs(event.clientY - swipe.y);
    if (!swipe.captured) {
      if (Math.max(Math.abs(dx), dy) < 10) return;
      if (dx >= 0 || -dx < dy * 1.5) { resetSwipe(); return; }
      swipe.captured = true;
      suppressClick = true;
      event.currentTarget.setPointerCapture?.(event.pointerId);
    }
    setSwipeOffset(Math.min(0, dx));
  };
  const endSwipe: JSX.EventHandler<HTMLDivElement, PointerEvent> = event => {
    if (!swipe || event.pointerId !== swipe.id) return;
    const dismiss = swipe.captured && swipeOffset() <= -72 && mobile();
    resetSwipe();
    if (dismiss) player().actions.dismissPlayback();
  };
  const config = useProductConfig();
  const secondaryActive = createMemo(() => Boolean(config.player.secondaryMode?.active()));
  const loading = createMemo(() => player().playback.isLoading);
  const failed = createMemo(() => player().playback.loadError);
  const modeLabel = createMemo(() => config.player.modeLabel());
  const openLabel = createMemo(() => {
    if (isRemote() && unreachable()) return t('deviceSheet.offline', { device: player().deviceName });
    const track = current();
    if (!track && isRemote()) return t('deviceSheet.playingOnDevice', { device: player().deviceName });
    if (track) return `${modeLabel()}: ${track.title} — ${track.artist}`;
    return config.player.emptyBar?.actionLabel() ?? t('nowPlaying.nothingPlaying');
  });
  const handleOpen = () => {
    if (isRemote() && (unreachable() || (!current() && !secondaryActive()))) {
      openConnect();
      return;
    }
    if (current() || secondaryActive()) setNowPlayingOpen(true);
    else config.player.emptyBar?.onOpen?.();
  };
  /** What the second line says: the artist normally, the playback state when
   * there is something more urgent to report. */
  const subtitle = createMemo(() => {
    if (isRemote() && unreachable()) return t('deviceSheet.offline', { device: player().deviceName });
    if (failed()) return t('omnibar.unavailable');
    if (player().playback.needsGesture) return isRemote() ? t('deviceSheet.needsGesture', { device: player().deviceName }) : t('omnibar.needsGesture');
    if (player().playback.phase === 'starved') return t('omnibar.findingMore');
    if (player().playback.phase === 'recovering') return t('omnibar.reconnecting');
    if (player().playback.phase === 'buffering') return bufferingLine();
    if (loading()) {
      const prep = player().playback.previewPreparation;
      if (prep && (prep.state === 'pending' || prep.state === 'streamable')) {
        const pct = prep.progress == null ? null : Math.round(prep.progress * 100);
        const eta = prep.eta_seconds == null ? null : Math.max(0, Math.round(prep.eta_seconds));
        if (pct !== null && eta !== null) return t('common.preparingProgressEta', { progress: pct, eta });
        if (pct !== null) return t('common.preparingProgress', { progress: pct });
      }
      return t('omnibar.loading');
    }
    return current()?.artist ?? '';
  });
  /** "Buffering…" is true and useless. When the engine has measured the link and
   * the track plainly does not fit through it, say that instead: a listener who
   * can see 0,7 Mbps against a track that needs 1,5 knows what to do, and a
   * listener watching a spinner does not. Silent when nothing was measured —
   * "not measured" and "slow" are different answers. */
  const bufferingLine = () => {
    // The link reading is this device's.
    if (isRemote()) return t('omnibar.buffering');
    const reading = linkReading();
    const needed = trackKbps(current());
    if (reading?.kbps && needed && linkFits(reading, current()) === false) {
      return t('omnibar.bufferingSlow', { link: mbps(reading.kbps), needed: mbps(needed) });
    }
    return t('omnibar.buffering');
  };
  // While another device is controlled the pill names it where the artist was,
  // unless the second line has something more urgent to say. The desktop bar
  // names it on the device button instead.
  const deviceLine = createMemo(() => isRemote() && (mobile() || !current()) && subtitle() === (current()?.artist ?? ''));
  const audibleVolume = createMemo(() => (player().playback.muted ? 0 : player().playback.volume));
  const volumePct = createMemo(() => Math.round(gainToVolumePosition(audibleVolume()) * 100));

  const coverBg = (): JSX.CSSProperties | undefined => {
    const c = current();
    if (!c) return undefined;
    const url = trackCoverUrl(c, 'thumb');
    return url
      ? { background: `url("${url}") center / cover no-repeat, var(--bg-raised)` }
      : { background: 'var(--bg-raised)' };
  };

  const volumeStyle = (): JSX.CSSProperties => ({ '--level': `${volumePct()}%` } as JSX.CSSProperties);

  const adjustVolumeByWheel = (e: WheelEvent) => {
    e.preventDefault();
    const step = e.deltaY < 0 ? VOLUME_STEP : -VOLUME_STEP;
    player().actions.setVolume(nudgeVolumeGain(audibleVolume(), step));
  };

  return (
    <div
      classList={{
        [styles.omni]: true,
        [styles.empty]: !current() && !isRemote(),
        [styles.pill]: mobile(),
        [stage.surface]: mobile(),
      }}
      data-omni-player=""
      data-stage-surface={mobile() ? '' : undefined}
      style={{
        display: config.player.emptyBar?.hidden?.() && !current() && !isRemote() ? 'none' : undefined,
        transform: swipeOffset() ? `translateX(${swipeOffset()}px)` : undefined,
      }}
      onPointerDown={startSwipe} onPointerMove={moveSwipe} onPointerUp={endSwipe}
      onPointerCancel={resetSwipe}
      onLostPointerCapture={event => {
        // A child's implicit touch capture is released when the bar takes over.
        if (event.target === event.currentTarget) resetSwipe();
      }}
      ref={element => {
        const consumeSwipeClick = (event: MouseEvent) => {
          if (suppressClick) { event.preventDefault(); event.stopPropagation(); suppressClick = false; }
        };
        element.addEventListener('click', consumeSwipeClick, true);
        onCleanup(() => element.removeEventListener('click', consumeSwipeClick, true));
      }}>
      <Show when={!mobile() && state.theme === 'custom' && current()}><CoverGlass artwork={coverBg()} /></Show>
      <Show when={mobile() && (current() || isRemote())}>
        <AmbientStageBackdrop auto={secondaryActive()} />
      </Show>
      <OmniSeek onClaim={resetSwipe} onOpen={handleOpen} />

      <div class={styles.openArea}><button
        class={styles.openButton}
        type="button"
        aria-label={openLabel()}
        onClick={handleOpen}
      />
        <div class={styles.cover} style={coverBg()} data-omni-cover="">
          {config.player.renderCoverBadge?.()}
        </div>
        <div class={styles.meta} data-omni-meta="">
          <span class={styles.title}>
            {current()
              ? (config.player.renderMiniTitle ? config.player.renderMiniTitle(current()!) : current()!.title)
              : (isRemote() ? t('nowPlaying.nothingPlaying') : (config.player.emptyBar?.title() ?? t('nowPlaying.nothingPlaying')))}
          </span>
          <span classList={{ [styles.sub]: true, [styles.subAlert]: failed() || unreachable(), [styles.subRemote]: deviceLine() }}>
            <Switch fallback={subtitle()}>
              <Match when={deviceLine()}>
                <OutputDeviceIcon size={14} />
                <span class={styles.subName}>{player().deviceName}</span>
              </Match>
              <Match when={!current() && !isRemote()}>
                {state.online ? (config.player.emptyBar?.hint() ?? '') : t('common.offline')}
              </Match>
              <Match when={current() && subtitle() === current()!.artist && config.player.renderMiniSubtitle}>
                {config.player.renderMiniSubtitle!(current()!, { mobile: mobile() })}
              </Match>
            </Switch>
          </span>
        </div>
      </div>


      <button
        class={styles.ctrl}
        type="button"
        aria-label={failed()
          ? t('common.retry')
          : loading()
            ? t('common.cancel')
            : player().playback.isPlaying ? t('common.pause') : t('common.play')}
        aria-busy={loading() || player().pending('play')}
        data-pending={player().pending('play') || undefined}
        disabled={!current() || unreachable()}
        onClick={() => player().actions.togglePlay()}
      >
        <Switch>
          <Match when={failed()}>
            <RefreshIcon size={22} />
          </Match>
          <Match when={loading()}>
            <ProgressRing size={20} />
          </Match>
          <Match when={player().playback.isPlaying}>
            <PauseFilledIcon size={22} />
          </Match>
          <Match when={true}>
            <PlayFilledIcon size={22} />
          </Match>
        </Switch>
      </button>

      <button
        class={styles.ctrl}
        type="button"
        aria-label={podcast() ? t('podcasts.skipForward') : t('common.next')}
        aria-busy={player().pending('next') || undefined}
        data-pending={player().pending('next') || undefined}
        disabled={!current() || unreachable()}
        onClick={() => advancePlayback()}
      >
        {config.player.renderSkipIcon?.({ size: 22 }) ?? <NextFilledIcon size={22} />}
      </button>

      <Show when={hasPlayerFeature('remote')}>
      <Control
        class={styles.deviceBtn}
        classList={{ [styles.deviceBtnActive]: isRemote(), [styles.deviceBtnError]: isRemote() && unreachable() }}
        aria-label={connectLabel()}
        title={connectLabel()}
        data-device-trigger="omnibar"
        onClick={openConnect}
      >
        <OutputDeviceIcon size={18} />
        <Show when={isRemote()}>
          <span class={styles.deviceLabel}>{player().deviceName}</span>
        </Show>
      </Control>
      </Show>

      <Show when={player().can('transport.set_volume')}>
        <div class={styles.soundBlade} style={volumeStyle()} onWheel={adjustVolumeByWheel} data-volume-control="">
          <Show when={player().can('transport.set_muted')}>
            <button
              class={styles.soundBtn}
              type="button"
              aria-label={player().playback.muted ? t('omnibar.unmute') : t('omnibar.mute')}
              aria-pressed={player().playback.muted}
              aria-busy={player().pending('mute') || undefined}
              data-pending={player().pending('mute') || undefined}
              onClick={() => player().actions.toggleMute()}
            >
              <VolumeIcon muted={isPlaybackSilent()} size={19} />
            </button>
          </Show>

          <div class={styles.soundRail}>
            <div class={styles.soundFill} />
            <input
              class={styles.soundRange}
              type="range"
              min={0}
              max={100}
              value={volumePct()}
              aria-label={t('omnibar.volume')}
              aria-valuetext={`${volumePct()}%`}
              onInput={(e) => player().actions.setVolume(volumePositionToGain(Number(e.currentTarget.value) / 100))}
            />
          </div>

          <span class={styles.soundValue} aria-hidden="true">
            {volumePct()}
          </span>
        </div>
      </Show>
    </div>
  );
}
