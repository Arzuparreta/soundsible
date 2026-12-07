import { openActionMenu, type MenuAction } from '../design/ActionMenu';
import { menuIcons } from '../design/icons';
import { openContextMenu } from '../lib/contextMenu';
import type { MenuEvent } from '../lib/menuEvent';
import { promptDialog } from '../lib/prompt';
import { ct } from './i18n';
import { epochLabel, lifespan, performersLine, recordingFacts, roleLabel, workFacts, workTitle } from './labels';
import { addToPlaylist, classicLibrary, createPlaylist, isSaved, toggleSaved } from './library';
import { performRecording, playWork, startClassicRadio, type UnitAction } from './playback';
import type { ClassicComposer, ClassicPerformerCredit, ClassicRecording, ClassicWork } from './types';

/**
 * The commands on Classic's things, in one place. A row's overflow menu, a
 * long press, a right click and an entity header's options all open these, so
 * a work offers the same verbs wherever it is shown — the way a song does in
 * Soundsible (main/components/trackActions.tsx).
 */

type Go = (path: string) => void;

export const classicPaths = {
  composer: (id: string) => `/composer/${encodeURIComponent(id)}`,
  work: (id: string) => `/work/${encodeURIComponent(id)}`,
  recording: (id: string, workId: string) => `/recording/${encodeURIComponent(id)}?workId=${encodeURIComponent(workId)}`,
  performer: (id: string) => `/performer/${encodeURIComponent(id)}`,
  playlist: (id: string) => `/playlist/${encodeURIComponent(id)}`,
};

/** Asks for a playlist — an existing one or a new one — and adds the work to it. */
export function chooseClassicPlaylist(work: ClassicWork, recording?: ClassicRecording | null): void {
  const playlists = classicLibrary.snapshot().playlists;
  openActionMenu({
    title: ct('library.addToPlaylist'),
    subtitle: workTitle(work),
    actions: [
      {
        icon: menuIcons.playlist(),
        label: ct('library.newPlaylist'),
        onSelect: () => {
          void promptDialog({ title: ct('library.newPlaylist'), placeholder: ct('library.playlistName'), confirmLabel: ct('library.create') })
            .then(async (name) => {
              if (!name) return;
              const created = await createPlaylist(name);
              if (created) await addToPlaylist(created, work, recording);
            });
        },
      },
      ...playlists.map((playlist) => ({
        icon: menuIcons.playlist(),
        label: playlist.name,
        onSelect: () => void addToPlaylist(playlist, work, recording),
      })),
    ],
  });
}

function saveAction(saved: boolean, onSelect: () => void): MenuAction {
  return {
    icon: saved ? menuIcons.remove() : menuIcons.save(),
    label: saved ? ct('library.remove') : ct('library.save'),
    onSelect,
  };
}

function queueActions(run: (action: UnitAction) => void): MenuAction[] {
  return [
    { icon: menuIcons.play(), label: ct('actions.play'), onSelect: () => run('play') },
    { icon: menuIcons.playNext(), label: ct('actions.playNext'), onSelect: () => run('next') },
    { icon: menuIcons.queue(), label: ct('actions.addToQueue'), onSelect: () => run('queue') },
  ];
}

export function openWorkMenu(work: ClassicWork, go: Go, opts: { event?: MenuEvent; onComposerPage?: boolean } = {}): void {
  const actions: MenuAction[] = [
    ...queueActions((action) => void playWork(work, { action })),
    saveAction(isSaved('work', work.id), () => void toggleSaved('work', work)),
    { icon: menuIcons.playlist(), label: ct('library.addToPlaylist'), onSelect: () => chooseClassicPlaylist(work) },
  ];
  if (work.composer && !opts.onComposerPage) {
    actions.push({ icon: menuIcons.artist(), label: ct('actions.goToComposer'), onSelect: () => go(classicPaths.composer(work.composer_id)) });
  }
  openContextMenu({ title: workTitle(work), subtitle: workFacts(work), actions }, opts.event);
}

/** The commands on a recording: on its rows, its page, and in the player. */
export function recordingMenuActions(
  work: ClassicWork,
  recording: ClassicRecording,
  go: Go,
  opts: { onWorkPage?: boolean; onRecordingPage?: boolean; inPlayer?: boolean } = {},
): MenuAction[] {
  const actions: MenuAction[] = [
    // In the player the recording is already playing; queueing it again is the queue's business.
    ...(opts.inPlayer ? [] : queueActions((action) => void performRecording(work, recording, action))),
    saveAction(isSaved('recording', recording.id), () => void toggleSaved('recording', { ...recording, work } as ClassicRecording)),
    { icon: menuIcons.playlist(), label: ct('library.addToPlaylist'), onSelect: () => chooseClassicPlaylist(work, recording) },
  ];
  if (!opts.onRecordingPage) {
    actions.push({ icon: menuIcons.info(), label: ct('actions.recordingDetails'), onSelect: () => go(classicPaths.recording(recording.id, work.id)) });
  }
  if (!opts.onWorkPage) {
    actions.push({ icon: menuIcons.album(), label: ct('actions.goToWork'), onSelect: () => go(classicPaths.work(work.id)) });
  }
  if (work.composer) {
    actions.push({ icon: menuIcons.artist(), label: ct('actions.goToComposer'), onSelect: () => go(classicPaths.composer(work.composer_id)) });
  }
  for (const performer of (recording.performers || []).slice(0, 3)) {
    actions.push({
      icon: menuIcons.artist(),
      label: `${roleLabel(performer.role)}: ${performer.name}`,
      onSelect: () => go(classicPaths.performer(performer.id)),
    });
  }
  return actions;
}

export function openRecordingMenu(
  work: ClassicWork,
  recording: ClassicRecording,
  go: Go,
  opts: { event?: MenuEvent; onWorkPage?: boolean; onRecordingPage?: boolean } = {},
): void {
  openContextMenu({
    title: performersLine(recording),
    subtitle: [workTitle(work), recordingFacts(recording)].filter(Boolean).join(' · '),
    actions: recordingMenuActions(work, recording, go, opts),
  }, opts.event);
}

export function openComposerMenu(composer: ClassicComposer, go: Go, opts: { event?: MenuEvent; onComposerPage?: boolean } = {}): void {
  const actions: MenuAction[] = [
    { icon: menuIcons.shuffle(), label: ct('actions.radio'), onSelect: () => void startClassicRadio({ composerId: composer.id, label: composer.name }) },
    saveAction(isSaved('composer', composer.id), () => void toggleSaved('composer', composer)),
  ];
  if (!opts.onComposerPage) {
    actions.push({ icon: menuIcons.artist(), label: ct('actions.goToComposer'), onSelect: () => go(classicPaths.composer(composer.id)) });
  }
  openContextMenu({
    title: composer.name,
    subtitle: [epochLabel(composer.epoch), lifespan(composer)].filter(Boolean).join(' · '),
    actions,
  }, opts.event);
}

export function openPerformerMenu(performer: ClassicPerformerCredit, go: Go, opts: { event?: MenuEvent; onPerformerPage?: boolean } = {}): void {
  const actions: MenuAction[] = [
    saveAction(isSaved('performer', performer.id), () => void toggleSaved('performer', performer)),
  ];
  if (!opts.onPerformerPage) {
    actions.push({ icon: menuIcons.artist(), label: ct('actions.goToPerformer'), onSelect: () => go(classicPaths.performer(performer.id)) });
  }
  openContextMenu({ title: performer.name, subtitle: performer.instrument || roleLabel(performer.role), actions }, opts.event);
}
