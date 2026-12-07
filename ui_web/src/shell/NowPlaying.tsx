import { navigateMusic, trackMusic } from '../lib/musicNavigation';
import { Control } from '../design/Control';
import { ProgressRing } from '../design/ProgressRing';
import { menuIcons } from '../design/icons';
import { savedFromTrack } from '../lib/saved';
import { createEffect, createSignal, onCleanup, Show } from 'solid-js';
import { createActivityMemo } from '../lib/activityMemo';
import { playerCompact } from '../lib/playerDock';
import { pageVisible } from '../lib/pageVisibility';
import { player } from '../stores/player';
import { trackCoverUrl } from '../lib/media';
import {
  DEFAULT_NOW_PLAYING_LAYOUT,
  NOW_PLAYING_PANELS,
  NOW_PLAYING_LAYOUT_KEY,
  parseNowPlayingLayout,
  type NowPlayingPanelId,
} from '../lib/nowPlayingLayout';
import { sameQueueSection, type PlaybackQueueEntry } from '../lib/playbackQueue';
import { projectNormalQueue, type QueueCollective } from '../lib/queueProjection';
import { contextDestination } from '../lib/playbackContext';
import { dropIndex, type DropSlot } from '../lib/dragReorder';
import { trackCount } from '../lib/format';
import { t } from '../lib/i18n';
import { hasPlayerFeature } from '../lib/playerPlatform';
import { isPodcastTrack } from '../lib/track';
import { PlayerStage } from './PlayerStage';
import { PlayerMiniHeader } from './PlayerMiniHeader';
import {
  PlayerTrackList,
  TrackListAction,
  type PlayerTrackListCard,
  type PlayerTrackListEntry,
  type PlayerTrackListSection,
} from './PlayerTrackList';
import { PlayerWorkspace } from './PlayerWorkspace';
import { useProductConfig } from './productConfig';
import styles from './NowPlaying.module.css';

export type NowPlayingMobilePanel = NowPlayingPanelId;

export function NowPlaying(props: {
  mobilePanel: NowPlayingMobilePanel;
  onMobilePanelChange: (panel: NowPlayingMobilePanel) => void;
  surfaceOpen: boolean;
  panelsReady?: boolean;
  onCloseSurface?: () => void;
}) {
  const config = useProductConfig();
  const [desktopLayout, setDesktopLayout] = createSignal(
    parseNowPlayingLayout(localStorage.getItem(NOW_PLAYING_LAYOUT_KEY)),
  );
  // Optional alternate view (e.g. a host's live room chat) shares the queue's panel.
  const [alternateView, setAlternateView] = createSignal(false);
  const [queueMounted, setQueueMounted] = createSignal(props.panelsReady ?? true);
  // The queue mounts a frame after the stage, so opening the player paints the
  // song first.
  createEffect(() => {
    if (!props.panelsReady || queueMounted()) return;
    if (typeof requestAnimationFrame !== 'function') { setQueueMounted(true); return; }
    const frame = requestAnimationFrame(() => setQueueMounted(true));
    onCleanup(() => cancelAnimationFrame(frame));
  });
  let queueScrollport: HTMLDivElement | undefined;

  const panelActive = (panel: NowPlayingPanelId) => props.surfaceOpen && (props.panelsReady ?? true) && pageVisible()
    && (!playerCompact() || props.mobilePanel === panel);
  const queueActive = () => panelActive('queue');
  // Presentation projections sleep with their panel; transport scheduling stays
  // in the stores and continues even while the whole workspace is hidden.
  const queuePositions = createActivityMemo(
    queueActive,
    () => new Map(player().playback.queue.map((entry, index) => [entry.queueId, index])),
    new Map<string, number>(),
    () => [player().playback.queue],
  );
  const collectives = createActivityMemo<QueueCollective[]>(
    queueActive,
    () => {
      const playback = player().playback;
      const track = playback.currentTrack;
      return projectNormalQueue({
        queue: playback.queue,
        index: playback.index,
        repeat: playback.repeat,
        continuation: playback.continuation,
        autoplayEnabled: playback.autoplayEnabled,
        planning: playback.continuationPlanning,
        music: Boolean(track) && !isPodcastTrack(track!),
      });
    },
    [],
    () => [
      player().playback.queue,
      player().playback.index,
      player().playback.repeat,
      player().playback.continuation,
      player().playback.autoplayEnabled,
      player().playback.continuationPlanning,
    ],
  );
  // The two minimums and the seam between them fit a 1024px window.
  const panelMinimum: Record<NowPlayingPanelId, number> = { stage: 330, queue: 280 };

  createEffect(() => {
    try {
      localStorage.setItem(NOW_PLAYING_LAYOUT_KEY, JSON.stringify(desktopLayout()));
    } catch {
      /* storage disabled/full */
    }
  });

  // Rewind the queue offscreen after the exit finishes.
  createEffect(() => {
    if (props.surfaceOpen || !queueScrollport) return;
    const timer = window.setTimeout(() => {
      if (!queueScrollport || props.surfaceOpen) return;
      queueScrollport.scrollTop = 0;
    }, 320);
    onCleanup(() => window.clearTimeout(timer));
  });

  const queueRow = (entry: PlaybackQueueEntry): PlayerTrackListEntry => {
    const queueIndex = () => queuePositions().get(entry.queueId) ?? -1;
    return {
      id: entry.queueId,
      title: entry.title,
      artist: entry.artist,
      get music() { return trackMusic(entry, 'discover'); },
      get cover() { return trackCoverUrl(entry, 'thumb'); },
      onActivate: () => player().actions.playQueueEntry(entry.queueId),
      get entry() { return savedFromTrack(entry); },
      menu: () => [
        ...(config.player.buildTrackMenu?.(entry, { auto: false }) ?? []),
        { icon: menuIcons.remove(), label: t('nowPlaying.removeFromQueue'), danger: true,
          onSelect: () => player().actions.removeQueueEntry(entry.queueId) },
      ],
      // Songs move within their lane; collection headers stay in place.
      get canMoveUp() {
        const above = player().playback.queue[queueIndex() - 1];
        return queueIndex() > player().playback.index + 1 && !!above && sameQueueSection(entry, above);
      },
      get canMoveDown() {
        const below = player().playback.queue[queueIndex() + 1];
        return queueIndex() > player().playback.index && !!below && sameQueueSection(entry, below);
      },
      onMove: (direction) => {
        const from = queueIndex(); const to = from + direction;
        if (from > player().playback.index && to > player().playback.index && to < player().playback.queue.length) player().actions.moveInQueue(from, to);
      },
      draggable: true,
    };
  };

  /** A song dragged within its lane, or within an expanded collection, to the
   * seam the list shows. The list keeps the drag inside the lane it started
   * in; `moveInQueue` still refuses anything that would cross into another. */
  const reorderQueue = (queueId: string, slot: DropSlot) => {
    if (config.player.onReorderQueue) {
      config.player.onReorderQueue(queueId, slot);
      return;
    }
    const ids = player().playback.queue.map((entry) => entry.queueId);
    const from = ids.indexOf(queueId);
    const to = dropIndex(ids, queueId, slot);
    if (from > player().playback.index && to > player().playback.index) player().actions.moveInQueue(from, to);
  };

  /** A collection occupies one row in playback order. The library opens its
   * page; finite collections can reveal their upcoming occurrences inline. */
  const collectionCard = (
    collective: Extract<QueueCollective, { kind: 'collection' }>,
  ): PlayerTrackListCard => {
    const { context, entries, next, expands } = collective;
    const remaining = entries.length;
    const title = context.label || t('nowPlaying.contextUntitled');
    const destination = contextDestination(context, next);
    const open = destination ? () => navigateMusic(destination) : undefined;
    const canRemove = !player().remote;
    const artworkFromSongs = context.kind === 'album' || context.kind === 'playlist' || context.kind === 'artist';
    return {
      id: 'context',
      songs: expands ? {
        count: remaining,
        rows: (limit) => entries.slice(0, limit).map(queueRow),
      } : undefined,
      onOpen: expands ? undefined : open,
      openLabel: !expands && open ? t('nowPlaying.contextOpen', { name: title }) : undefined,
      title,
      detail: remaining > 0 ? trackCount(remaining) : t(`nowPlaying.contextKind.${context.kind}`),
      seed: context.id,
      cover: context.cover || (artworkFromSongs ? trackCoverUrl(next, 'thumb') : undefined),
      menu: (open && expands) || canRemove ? () => [
        ...(open && expands ? [{ icon: menuIcons.open(), label: t('nowPlaying.contextOpen', { name: title }), onSelect: open }] : []),
        ...(canRemove ? [{ icon: menuIcons.remove(), label: t('nowPlaying.contextRemove', { name: title }), danger: true,
          onSelect: () => player().actions.removeContext() }] : []),
      ] : undefined,
    };
  };

  const defaultQueueSections = createActivityMemo<PlayerTrackListSection[]>(queueActive, () => {
    const canClearRequests = !player().remote || player().can('queue.remove');
    const canStopRadio = !player().remote || player().can('radio.stop');
    // Another device keeps its own Autoplay setting; only this one's can change here.
    const canSwitchAutoplay = !player().remote && hasPlayerFeature('autoplay');
    const planningStatus = () => (
      <>
        <ProgressRing size={16} />
        <span>{t('nowPlaying.findingSimilar')}</span>
      </>
    );

    return collectives().map(section).filter((value): value is PlayerTrackListSection => value !== null);

    function section(collective: QueueCollective): PlayerTrackListSection | null {
      switch (collective.kind) {
        case 'requests':
          return {
            id: 'manual',
            label: t('nowPlaying.manualQueue'),
            action: canClearRequests
              ? {
                label: t('nowPlaying.clearRequestsAction'),
                accessibleLabel: t('nowPlaying.clearManualQueue'),
                onClick: () => player().actions.clearManualQueue(),
              }
              : undefined,
            entries: collective.entries.map(queueRow),
          };
        case 'collection':
          return {
            id: 'collection',
            entries: [],
            cards: [collectionCard(collective)],
          };
        case 'radio':
          return {
            id: 'radio',
            label: t('nowPlaying.radioQueue'),
            note: collective.seed.title
              ? t('nowPlaying.radioBasedOn', { title: collective.seed.title })
              : undefined,
            action: canStopRadio
              ? {
                label: t('nowPlaying.stopRadioAction'),
                accessibleLabel: t('nowPlaying.stopRadio'),
                onClick: () => player().actions.stopRadio(),
              }
              : undefined,
            entries: collective.entries.map(queueRow),
            status: collective.planning && collective.entries.length === 0 ? planningStatus : undefined,
          };
        case 'autoplay': {
          if (!canSwitchAutoplay && !collective.on) return null;
          const after = collective.after || t('nowPlaying.contextUntitled');
          return {
            id: 'autoplay',
            label: t('nowPlaying.autoplay'),
            note: t(collective.on ? 'nowPlaying.autoplayAfter' : 'nowPlaying.autoplayStops', { name: after }),
            action: canSwitchAutoplay
              ? {
                label: t(collective.on ? 'nowPlaying.turnOff' : 'nowPlaying.turnOn'),
                accessibleLabel: t(collective.on ? 'nowPlaying.autoplayTurnOff' : 'nowPlaying.autoplayTurnOn'),
                onClick: () => player().actions.setContinuation({ kind: collective.on ? 'off' : 'follow' }),
              }
              : undefined,
            entries: collective.entries.map(queueRow),
            status: collective.planning && collective.entries.length === 0 ? planningStatus : undefined,
          };
        }
      }
    }
  }, [], () => [
    collectives(),
    player().remote,
    player().playback.currentTrack,
  ]);

  const queueSections = () => config.player.buildQueueSections ? config.player.buildQueueSections() : defaultQueueSections();
  const altView = () => config.player.queueAlternateView;

  return (
    <Show
      when={player().playback.currentTrack}
      fallback={<section class={styles.emptyWorkspace}><div class={styles.empty}>{t('nowPlaying.nothingPlaying')}</div></section>}
    >
      <PlayerWorkspace<NowPlayingPanelId>
        panels={NOW_PLAYING_PANELS}
        activePanel={props.mobilePanel}
        onActivePanelChange={props.onMobilePanelChange}
        surfaceOpen={props.surfaceOpen}
        layout={desktopLayout()}
        onLayoutChange={setDesktopLayout}
        minimums={panelMinimum}
        defaults={DEFAULT_NOW_PLAYING_LAYOUT.ratios}
        panelLabel={(panel) => t(`nowPlaying.panel.${panel}`)}
        ariaLabel={t('nowPlaying.playing')}
        dataScope="now-playing"
        renderPanel={(panel) => {
          if (panel === 'stage') {
            return (
              <PlayerStage
                mode="now-playing"
                surfaceOpen={props.surfaceOpen}
                onCloseSurface={props.onCloseSurface}
              />
            );
          }
          return (
            <Show when={queueMounted()}>
              <div class={styles.queuePanel}>
                <Show when={playerCompact()}>
                  <PlayerMiniHeader mode="now-playing" onBack={() => props.onMobilePanelChange('stage')} />
                </Show>
                <div class={styles.queueBody}>
                  <Show when={altView()?.available() && alternateView()} fallback={
                    <PlayerTrackList
                      title={t('nowPlaying.queue')}
                      sections={queueSections()}
                      queue
                      empty={t('nowPlaying.queueEmpty')}
                      onReorder={reorderQueue}
                      headerActions={
                        (config.player.queueHeaderActions || altView()?.available()) ? (
                          <>
                            {config.player.queueHeaderActions?.()}
                            <Show when={altView()?.available()}>
                              <TrackListAction label={altView()!.label()} onClick={() => setAlternateView(true)} />
                            </Show>
                          </>
                        ) : undefined
                      }
                      setScrollerRef={(element) => { queueScrollport = element; }}
                    />
                  }>
                    <section class={styles.liveChat}>
                      <header>
                        <Control onClick={() => setAlternateView(false)}>
                          {t('nowPlaying.queue')}
                        </Control>
                        <strong>{altView()!.label()}</strong>
                      </header>
                      {altView()!.render()}
                    </section>
                  </Show>
                </div>
              </div>
            </Show>
          );
        }}
      />
    </Show>
  );
}
