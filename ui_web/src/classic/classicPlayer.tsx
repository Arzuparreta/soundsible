import { createResource, Show } from 'solid-js';
import Button from '../design/Button';
import { Control } from '../design/Control';
import { menuIcons, ShuffleIcon } from '../design/icons';
import { Notice } from '../design/Notice';
import { Cluster, Stack } from '../design/Stack';
import { Tag } from '../design/Tag';
import { navigateMusic } from '../lib/musicNavigation';
import { futureEntries, groupPlaybackUnits, type PlaybackQueueEntry } from '../lib/playbackQueue';
import { StageAction, StageByline, StageTitle, stageText } from '../shell/StageText';
import { openActionMenu } from '../design/ActionMenu';
import type { ShellPlayerSurfaceExtensions } from '../shell/productConfig';
import type { PlayerTrackListEntry, PlayerTrackListSection } from '../shell/PlayerTrackList';
import { actions, state } from '../stores';
import type { Track } from '../types/music';
import { developerTracesEnabled } from './api';
import { recordingMenuActions } from './actions';
import { RecordingHolding } from './components';
import { performersLine, workTitle } from './labels';
import { knownPlayedRecording, playedRecording } from './playback';
import styles from './classicPlayer.module.css';
import { ct } from './i18n';
import { formatClassicWorkLine } from './units';
import { openTraceInspector } from './TraceInspector';
import { formatDuration } from '../lib/format';

/** The current recording's ＋/✓, as Soundsible's stage shows the current song's. */
function PlayingRecordingHolding(props: { track: Track }) {
  const [played] = createResource(
    () => (props.track.recordingId ? { recordingId: props.track.recordingId, workId: props.track.workId } : null),
    ({ recordingId, workId }) => playedRecording(recordingId, workId),
  );
  return (
    <Show when={played()}>
      {(found) => <RecordingHolding work={found().work} recording={found().recording} tooltip class={stageText.action} />}
    </Show>
  );
}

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

        <StageTitle text={movementLine} />

        <StageByline>{track.performersSummary || track.artist}</StageByline>

        <Show when={isLocal || unverified || isWholeWork || isMixed}>
          <Cluster gap="2xs">
            <Show when={isLocal}>
              <Tag tone="info">{ct('recording.fromLibrary')}</Tag>
            </Show>
            <Show when={unverified}>
              <Tag tone="warning">{ct('recording.unverified')}</Tag>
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

  renderStageInfoActions: (track) => (
    <>
      <PlayingRecordingHolding track={track} />
      <Show when={developerTracesEnabled()}>
        <StageAction
          aria-label={ct('work.traces')}
          title={ct('work.traces')}
          onClick={() => openTraceInspector({ workId: track.workId, recordingId: track.recordingId })}
        >
          {menuIcons.info()}
        </StageAction>
      </Show>
    </>
  ),

  openStageTrackMenu: (track) => {
    if (!track.recordingId) return;
    void playedRecording(track.recordingId, track.workId).then((played) => {
      if (!played) return;
      openActionMenu({
        title: performersLine(played.recording),
        subtitle: workTitle(played.work),
        actions: recordingMenuActions(played.work, played.recording, navigateMusic, { inPlayer: true }),
      });
    });
  },

  buildTrackMenu: (track) => {
    const played = track.recordingId ? knownPlayedRecording(track.recordingId) : undefined;
    return played ? recordingMenuActions(played.work, played.recording, navigateMusic, { inPlayer: true }) : [];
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

    const upcomingRaw = futureEntries(pb.queue, pb.index);
    const upcomingInFutureWorks = activeUnitId
      ? upcomingRaw.filter((entry) => entry.unitId !== activeUnitId)
      : upcomingRaw;
    const upcomingUnits = groupPlaybackUnits(upcomingInFutureWorks);

    if (currentWorkMovements.length <= 1 && upcomingUnits.length === 0) {
      return [];
    }

    const currentWorkHeading =
      current.unitLabel ||
      [current.composer, current.workTitle].filter(Boolean).join(' — ') ||
      current.workTitle ||
      current.title;

    if (currentWorkMovements.length > 0) {
      const movementRows: PlayerTrackListEntry[] = currentWorkMovements.map(({ entry, idx }) => ({
        id: entry.queueId,
        title: entry.movementLabel || entry.title,
        artist: entry.duration ? formatDuration(entry.duration) : '',
        cover: entry.cover,
        onActivate: () => actions.jumpTo(idx),
      }));

      sections.push({
        id: 'current-work',
        label: currentWorkHeading,
        entries: movementRows,
      });
    }

    const buildUnitRow = (entry: PlaybackQueueEntry): PlayerTrackListEntry => ({
      id: entry.queueId,
      title: entry.movementLabel || entry.title,
      artist: entry.duration ? formatDuration(entry.duration) : '',
      cover: entry.cover,
      onActivate: () => actions.playQueueEntry(entry.queueId),
    });

    for (const unit of upcomingUnits) {
      const lead = unit[0];
      const unitId = lead.unitId;
      const unitHeading =
        lead.unitLabel ||
        [lead.composer, lead.workTitle].filter(Boolean).join(' — ') ||
        lead.workTitle ||
        lead.title;
      sections.push({
        id: `upcoming-work:${unitId || lead.queueId}`,
        label: unitHeading,
        action: {
          label: ct('player.removeUnit'),
          onClick: () => {
            if (unitId) actions.removeUnit(unitId);
            else actions.removeQueueEntry(lead.queueId);
          },
        },
        entries: unit.map(buildUnitRow),
      });
    }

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
