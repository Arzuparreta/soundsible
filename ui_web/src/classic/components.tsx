import { A, useNavigate } from '@solidjs/router';
import { IconAction } from '../design/ActionButton';
import { MoreIcon, PinIcon } from '../design/icons';
import { mediaCard, MediaCardContent } from '../design/MediaCard';
import { MediaRow } from '../design/MediaRow';
import { t } from '../lib/i18n';
import type { MenuEvent } from '../lib/menuEvent';
import { state } from '../stores';
import type { ClassicPeriod } from './api';
import { classicPaths, openComposerMenu, openPerformerMenu, openRecordingMenu, openWorkMenu } from './actions';
import { ct } from './i18n';
import {
  audioStatusLabel,
  epochLabel,
  lifespan,
  performersLine,
  recordingFacts,
  roleLabel,
  workFacts,
  workTitle,
} from './labels';
import { isSaved, toggleSaved, type SavedKind } from './library';
import { isPending, knownResolution, performRecording } from './playback';
import type { ClassicComposer, ClassicHistoryEntry, ClassicPerformerCredit, ClassicRecording, ClassicResolution, ClassicWork } from './types';

/**
 * Classic's things drawn with Soundsible's primitives: a work, a recording and
 * a performer are `MediaRow`s, a composer, a period and a recent listen are
 * `MediaCardContent` cards. Each one carries its menu (actions.tsx), so a row
 * offers the same verbs on every screen.
 */

const playingWork = () => state.playback.currentTrack?.workId;
const playingRecording = () => state.playback.currentTrack?.recordingId;

/** A work in a list. Opens its page; the menu plays, queues, saves it. */
export function WorkRow(props: {
  work: ClassicWork;
  /** False on the composer's page, where every row is by the same composer. */
  composer?: boolean;
  /** Show the composer's portrait; lists of one composer's works leave it out. */
  artwork?: boolean;
  index?: number;
}) {
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  return (
    <MediaRow
      seed={props.work.id}
      title={workTitle(props.work)}
      subtitle={workFacts(props.work, { composer: props.composer })}
      cover={props.work.composer?.portrait_url}
      artwork={props.artwork ?? props.composer !== false}
      index={props.index}
      active={playingWork() === props.work.id}
      busy={isPending(props.work.id)}
      onActivate={() => go(classicPaths.work(props.work.id))}
      onMenu={(event?: MenuEvent) => openWorkMenu(props.work, go, { event, onComposerPage: props.composer === false })}
    />
  );
}

/**
 * A recording of a work. Pressing it plays it; when its audio needs the
 * listener's choice, `onNeedsChoice` receives the resolution to show it.
 */
export function RecordingRow(props: {
  work: ClassicWork;
  recording: ClassicRecording;
  /** On the work's own page the row names its performers only. */
  onWorkPage?: boolean;
  onNeedsChoice?: (resolution: ClassicResolution) => void;
}) {
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  const status = () => knownResolution(props.recording.id)?.status ?? props.recording.audio_status?.status;
  const play = async () => {
    const resolution = await performRecording(props.work, props.recording, 'play');
    if (resolution && resolution.status !== 'resolved' && resolution.status !== 'playable') props.onNeedsChoice?.(resolution);
  };
  return (
    <MediaRow
      playback
      playbackTrack={state.playback.currentTrack}
      seed={props.recording.id}
      title={props.onWorkPage ? performersLine(props.recording) : workTitle(props.work)}
      subtitle={props.onWorkPage
        ? recordingFacts(props.recording)
        : [performersLine(props.recording), recordingFacts(props.recording)].filter(Boolean).join(' · ')}
      cover={props.recording.cover ?? props.work.composer?.portrait_url}
      annotation={audioStatusLabel(status()) || undefined}
      keepAnnotationVisible
      active={playingRecording() === props.recording.id}
      busy={isPending(props.recording.id)}
      busyLabel={ct('recording.finding')}
      onActivate={() => void play()}
      onMenu={(event?: MenuEvent) => openRecordingMenu(props.work, props.recording, go, { event, onWorkPage: props.onWorkPage })}
    />
  );
}

export function PerformerRow(props: { performer: ClassicPerformerCredit }) {
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  return (
    <MediaRow
      round
      seed={props.performer.id}
      title={props.performer.name}
      subtitle={[roleLabel(props.performer.role), props.performer.instrument].filter(Boolean).join(' · ')}
      onActivate={() => go(classicPaths.performer(props.performer.id))}
      onMenu={(event?: MenuEvent) => openPerformerMenu(props.performer, go, { event })}
    />
  );
}

export function ComposerCard(props: { composer: ClassicComposer }) {
  const navigate = useNavigate();
  const menu = (event: MouseEvent) => {
    event.preventDefault();
    openComposerMenu(props.composer, (path) => navigate(path), { event });
  };
  return (
    <A href={classicPaths.composer(props.composer.id)} class={mediaCard.card} onContextMenu={menu}>
      <MediaCardContent
        round
        title={props.composer.short_name || props.composer.name}
        subtitle={epochLabel(props.composer.epoch)}
        note={lifespan(props.composer) || undefined}
        cover={props.composer.portrait_url}
        seed={props.composer.id}
      />
    </A>
  );
}

/** A period of music history; opens the composers of that period. */
export function PeriodCard(props: { period: ClassicPeriod }) {
  return (
    <A href={`/composers?epoch=${encodeURIComponent(props.period.epoch)}`} class={mediaCard.card}>
      <MediaCardContent
        title={epochLabel(props.period.epoch)}
        subtitle={ct('home.composerCount', { count: props.period.composer_count })}
        cover={props.period.portrait_url}
        seed={props.period.epoch}
      />
    </A>
  );
}

/** Something listened to recently; opens the work. */
export function HistoryCard(props: { entry: ClassicHistoryEntry }) {
  return (
    <A href={classicPaths.work(props.entry.work_id)} class={mediaCard.card}>
      <MediaCardContent
        title={props.entry.title || props.entry.work_id}
        subtitle={props.entry.composer_name || undefined}
        note={props.entry.performers_summary || undefined}
        cover={props.entry.cover}
        seed={props.entry.work_id}
      />
    </A>
  );
}

/** The bookmark of an entity header, as Soundsible's: a pin that is filled once the thing is in the library. */
export function SaveToggle(props: { kind: SavedKind; item: ClassicWork | ClassicRecording | ClassicComposer | ClassicPerformerCredit }) {
  const saved = () => isSaved(props.kind, props.item.id);
  return (
    <IconAction label={saved() ? ct('library.remove') : ct('library.save')} aria-pressed={saved()}
      onClick={() => void toggleSaved(props.kind, props.item)}>
      <PinIcon size={18} filled={saved()} />
    </IconAction>
  );
}

/** The options of an entity header: the same menu its rows open. */
export function OptionsAction(props: { onOpen: () => void }) {
  return (
    <IconAction label={t('savedEntities.options')} aria-haspopup="dialog" onClick={() => props.onOpen()}>
      <MoreIcon size={18} />
    </IconAction>
  );
}
