import { Show } from 'solid-js';
import { IconAction } from '../design/ActionButton';
import Button from '../design/Button';
import { Control } from '../design/Control';
import { menuIcons, ShuffleIcon } from '../design/icons';
import { Notice } from '../design/Notice';
import { Tag } from '../design/Tag';
import { navigateMusic } from '../lib/musicNavigation';
import { futureEntries, groupPlaybackUnits, type PlaybackQueueEntry } from '../lib/playbackQueue';
import type { ShellPlayerSurfaceExtensions } from '../shell/productConfig';
import type { PlayerTrackListCard, PlayerTrackListEntry, PlayerTrackListSection } from '../shell/PlayerTrackList';
import { actions, state } from '../stores';
import type { Track } from '../types/music';
import { developerTracesEnabled } from './api';
import { ct } from './i18n';
import { formatTime } from './playback';
import { openTraceInspector } from './TraceInspector';

function trackWorkDestination(track: Track): string | null {
  return track.workId ? `/work/${encodeURIComponent(track.workId)}` : null;
}

export function renderClassicMiniTitle(track: Track) {
  const heading = track.workTitle && track.movementLabel && track.workTitle !== track.movementLabel
    ? `${track.workTitle} — ${track.movementLabel}`
    : track.title;
  return <span>{heading}</span>;
}

export function renderClassicMiniSubtitle(track: Track) {
  return <span>{track.performersSummary || track.composer || track.artist}</span>;
}

export const classicPlayerExtensions: ShellPlayerSurfaceExtensions = {
  renderStageMeta: (track) => {
    const dest = trackWorkDestination(track);
    const catSuffix = track.catalogueNumber && !track.workTitle?.includes(track.catalogueNumber)
      ? track.catalogueNumber
      : undefined;
    const workLine = [track.composer, track.workTitle, catSuffix].filter(Boolean).join(' · ');
    const movementLine = track.movementLabel || track.title;
    const isWholeWork = track.sourceKind === 'whole_work_video';
    const isMixed = track.sourceKind === 'movement_by_movement';
    const isLocal = track.sourceKind === 'local';
    const unverified = track.verified === false;

    return (
      <div
        data-testid="classic-stage-meta"
        style={{
          display: 'flex',
          'flex-direction': 'column',
          gap: 'var(--space-xs)',
          'min-width': 0,
          'max-width': '100%',
        }}
      >
        <Show when={workLine}>
          <Show
            when={dest}
            fallback={
              <span
                style={{
                  'font-size': 'var(--text-label)',
                  color: 'var(--ink-secondary)',
                  'overflow-wrap': 'anywhere',
                }}
              >
                {workLine}
              </span>
            }
          >
            {(href) => (
              <Control
                onClick={() => navigateMusic(href())}
                style={{
                  padding: 0,
                  border: 'none',
                  background: 'transparent',
                  color: 'var(--accent-ink)',
                  'font-size': 'var(--text-label)',
                  'font-weight': 'var(--fw-semibold)',
                  'text-align': 'start',
                  'overflow-wrap': 'anywhere',
                  cursor: 'pointer',
                }}
              >
                {workLine}
              </Control>
            )}
          </Show>
        </Show>

        <h1
          style={{
            margin: 0,
            'font-size': 'var(--text-h2)',
            'font-weight': 'var(--fw-bold)',
            color: 'var(--ink-primary)',
            'overflow-wrap': 'anywhere',
          }}
        >
          {movementLine}
        </h1>

        <p style={{ margin: 0, 'font-size': 'var(--text-label)', color: 'var(--ink-secondary)', 'overflow-wrap': 'anywhere' }}>
          {track.performersSummary || track.artist}
        </p>

        <Show when={isLocal || unverified || isWholeWork || isMixed}>
          <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-2xs)' }}>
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
          </div>
        </Show>

        <Show when={track.sourceWarning}>
          {(warning) => (
            <Notice tone="warning" title={ct('player.provenanceWarning')} data-testid="classic-stage-warning">
              {warning()}
            </Notice>
          )}
        </Show>
      </div>
    );
  },

  renderStageInfoActions: (track) => {
    const dest = trackWorkDestination(track);
    return (
      <>
        <Show when={dest}>
          {(href) => (
            <IconAction label={ct('work.inspect')} onClick={() => navigateMusic(href())}>
              {menuIcons.open()}
            </IconAction>
          )}
        </Show>
        <Show when={developerTracesEnabled()}>
          <IconAction
            label={ct('work.inspectTraces')}
            onClick={() => openTraceInspector({ workId: track.workId, recordingId: track.recordingId })}
          >
            {menuIcons.info()}
          </IconAction>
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
      const movementRows: PlayerTrackListEntry[] = currentWorkMovements.map(({ entry, idx }) => {
        const metaParts = [
          entry.duration ? formatTime(entry.duration) : '',
          entry.verified === false ? ct('player.unverifiedBadge') : '',
          entry.attaccaNext ? ct('work.attacca') : '',
        ].filter(Boolean);
        return {
          id: entry.queueId,
          title: entry.movementLabel || entry.title,
          artist: metaParts.join(' · ') || entry.artist,
          position: (entry.unitIndex ?? idx) + 1,
          cover: entry.cover,
          onActivate: () => actions.jumpTo(idx),
        };
      });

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
      artist: entry.duration ? formatTime(entry.duration) : entry.artist,
      position: (entry.unitIndex ?? 0) + 1,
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
