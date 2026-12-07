import { Show } from 'solid-js';
import Button from '../design/Button';
import { Control } from '../design/Control';
import { menuIcons, ShuffleIcon } from '../design/icons';
import { Notice } from '../design/Notice';
import { Cluster, Stack } from '../design/Stack';
import { Tag } from '../design/Tag';
import { navigateMusic } from '../lib/musicNavigation';
import { futureEntries, groupPlaybackUnits, type PlaybackQueueEntry } from '../lib/playbackQueue';
import nowPlayingStyles from '../shell/NowPlaying.module.css';
import type { ShellPlayerSurfaceExtensions } from '../shell/productConfig';
import type { PlayerTrackListCard, PlayerTrackListEntry, PlayerTrackListSection } from '../shell/PlayerTrackList';
import { actions, state } from '../stores';
import type { Track } from '../types/music';
import { developerTracesEnabled } from './api';
import styles from './classicPlayer.module.css';
import { ct } from './i18n';
import { formatClassicWorkLine, formatTime } from './playback';
import { openTraceInspector } from './TraceInspector';

function trackWorkDestination(track: Track): string | null {
  return track.workId ? `/work/${encodeURIComponent(track.workId)}` : null;
}

export const classicPlayerExtensions: ShellPlayerSurfaceExtensions = {
  renderStageMeta: (track) => {
    const dest = trackWorkDestination(track);
    const workLine = formatClassicWorkLine(track.composer, track.workTitle, track.catalogueNumber);
    const movementLine = track.movementLabel || track.title;
    const isWholeWork = track.sourceKind === 'whole_work_video';
    const isMixed = track.sourceKind === 'movement_by_movement';
    const isLocal = track.sourceKind === 'local';
    const unverified = track.verified === false;

    return (
      <Stack gap="xs" class={styles.meta} data-testid="classic-stage-meta">
        <Show when={workLine}>
          <Show
            when={dest}
            fallback={<span class={styles.workText}>{workLine}</span>}
          >
            {(href) => (
              <Control class={styles.workLink} onClick={() => navigateMusic(href())}>
                {workLine}
              </Control>
            )}
          </Show>
        </Show>

        <h1 class={nowPlayingStyles.title} title={movementLine}>{movementLine}</h1>

        <p class={nowPlayingStyles.byline}>{track.performersSummary || track.artist}</p>

        <Show when={isLocal || unverified || isWholeWork || isMixed}>
          <Cluster gap="2xs">
            <Show when={isLocal}>
              <Tag tone="info">{ct('player.localBadge')}</Tag>
            </Show>
            <Show when={unverified}>
              <Tag tone="warning">{ct('player.unverifiedBadge')}</Tag>
            </Show>
            <Show when={isWholeWork}>
              <Tag tone="warning">{ct('recording.wholeWorkSource')}</Tag>
            </Show>
            <Show when={isMixed}>
              <Tag tone="warning">{ct('recording.mixedSource')}</Tag>
            </Show>
          </Cluster>
        </Show>

        <Show when={track.sourceWarning}>
          {(warning) => (
            <Notice tone="warning" title={ct('player.provenanceWarning')} data-testid="classic-stage-warning">
              {warning()}
            </Notice>
          )}
        </Show>
      </Stack>
    );
  },

  renderStageInfoActions: (track) => {
    const dest = trackWorkDestination(track);
    return (
      <>
        <Show when={dest}>
          {(href) => (
            <Control
              class={nowPlayingStyles.actBtn}
              aria-label={ct('work.inspect')}
              title={ct('work.inspect')}
              onClick={() => navigateMusic(href())}
            >
              {menuIcons.open()}
            </Control>
          )}
        </Show>
        <Show when={developerTracesEnabled()}>
          <Control
            class={nowPlayingStyles.actBtn}
            aria-label={ct('work.inspectTraces')}
            title={ct('work.inspectTraces')}
            onClick={() => openTraceInspector({ workId: track.workId, recordingId: track.recordingId })}
          >
            {menuIcons.info()}
          </Control>
        </Show>
      </>
    );
  },

  buildQueueSections: (): PlayerTrackListSection[] => {
    const pb = state.playback;
    const current = pb.currentTrack;
    if (!current) return [];

    const activeEntry = pb.queue[pb.index];
    const activeUnitId = activeEntry?.unitId ?? current.unitId;
    const sections: PlayerTrackListSection[] = [];

    const indexedEntries = pb.queue.map((entry, idx) => ({ entry, idx }));
    const currentWorkMovements = activeUnitId
      ? indexedEntries.filter((item) => item.entry.unitId === activeUnitId)
      : activeEntry
        ? [{ entry: activeEntry, idx: pb.index }]
        : [];

    if (currentWorkMovements.length > 0) {
      const movementRows: PlayerTrackListEntry[] = currentWorkMovements.map(({ entry, idx }) => ({
        id: entry.queueId,
        title: entry.movementLabel || entry.title,
        artist: entry.duration ? formatTime(entry.duration) : '',
        cover: entry.cover,
        onActivate: () => actions.jumpTo(idx),
      }));

      sections.push({
        id: 'current-work',
        label: ct('player.movementsHeading'),
        note: current.unitLabel || current.workTitle || undefined,
        entries: movementRows,
      });
    }

    const upcomingRaw = futureEntries(pb.queue, pb.index);
    const upcomingInFutureWorks = activeUnitId
      ? upcomingRaw.filter((entry) => entry.unitId !== activeUnitId)
      : upcomingRaw;
    const upcomingUnits = groupPlaybackUnits(upcomingInFutureWorks);

    const buildUnitRow = (entry: PlaybackQueueEntry): PlayerTrackListEntry => ({
      id: entry.queueId,
      title: entry.movementLabel || entry.title,
      artist: entry.duration ? formatTime(entry.duration) : '',
      cover: entry.cover,
      onActivate: () => actions.playQueueEntry(entry.queueId),
    });

    const unitCards: PlayerTrackListCard[] = upcomingUnits.map((unit) => {
      const lead = unit[0];
      const unitId = lead.unitId;
      const workHref = lead.workId ? `/work/${encodeURIComponent(lead.workId)}` : null;
      return {
        id: unitId || lead.queueId,
        title: lead.workTitle || lead.unitLabel || lead.title,
        detail: [
          lead.performersSummary || lead.composer || lead.artist,
          unit.length > 1 ? ct('player.movementCount', { count: unit.length }) : undefined,
        ]
          .filter(Boolean)
          .join(' · '),
        seed: unitId || lead.id,
        cover: lead.cover,
        songs: {
          count: unit.length,
          rows: (limit) => unit.slice(0, limit).map(buildUnitRow),
        },
        menu: () => [
          {
            icon: menuIcons.play(),
            label: ct('work.play'),
            onSelect: () => actions.playQueueEntry(lead.queueId),
          },
          ...(workHref
            ? [
                {
                  icon: menuIcons.open(),
                  label: ct('work.inspect'),
                  onSelect: () => navigateMusic(workHref),
                },
              ]
            : []),
          {
            icon: menuIcons.remove(),
            label: ct('player.removeUnit'),
            danger: true,
            onSelect: () => {
              if (unitId) actions.removeUnit(unitId);
              else actions.removeQueueEntry(lead.queueId);
            },
          },
        ],
      };
    });

    sections.push({
      id: 'upcoming-works',
      label: ct('player.queueHeading'),
      note: unitCards.length === 0 ? ct('player.queueEmpty') : undefined,
      entries: [],
      cards: unitCards,
    });

    return sections;
  },

  queueHeaderActions: () => (
    <Button
      size="sm"
      variant={state.playback.shuffle ? 'secondary' : 'ghost'}
      aria-pressed={state.playback.shuffle}
      onClick={() => actions.toggleShuffle()}
    >
      <ShuffleIcon size={16} />
      <span>{ct('player.shuffleWorks')}</span>
    </Button>
  ),
};
