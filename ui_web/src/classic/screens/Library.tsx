import { A, useNavigate, useSearchParams } from '@solidjs/router';
import { createMemo, For, Match, Show, Switch } from 'solid-js';
import Button from '../../design/Button';
import { ChipGroup } from '../../design/ChipGroup';
import { menuIcons } from '../../design/icons';
import { MediaRow } from '../../design/MediaRow';
import { Rail } from '../../design/Rail';
import { sectionLayout } from '../../design/Section';
import { SkeletonRows } from '../../design/Skeleton';
import { openContextMenu } from '../../lib/contextMenu';
import type { MenuEvent } from '../../lib/menuEvent';
import { promptDialog } from '../../lib/prompt';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { Page } from '../../shell/Page';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicPaths } from '../actions';
import { ComposerCard, PerformerRow, RecordingRow, WorkRow } from '../components';
import { t } from '../../lib/i18n';
import { ct } from '../i18n';
import { performersLine, recordingFacts } from '../labels';
import { classicLibrary, createPlaylist, deletePlaylist } from '../library';
import { playPlaylist } from '../playback';
import type { ClassicPlaylist, ClassicRecording } from '../types';
import styles from './ClassicScreens.module.css';

type Shelf = 'works' | 'recordings' | 'composers' | 'performers' | 'playlists';
const SHELVES: readonly Shelf[] = ['works', 'recordings', 'composers', 'performers', 'playlists'];

function PlaylistRow(props: { playlist: ClassicPlaylist }) {
  const navigate = useNavigate();
  const openMenu = (event?: MenuEvent) => openContextMenu({
    title: props.playlist.name,
    actions: [
      { icon: menuIcons.play(), label: ct('actions.play'), disabled: !props.playlist.items.length, onSelect: () => void playPlaylist(props.playlist) },
      { icon: menuIcons.trash(), label: ct('library.deletePlaylist'), danger: true, onSelect: () => void deletePlaylist(props.playlist.id) },
    ],
  }, event);
  return (
    <MediaRow
      seed={props.playlist.id}
      title={props.playlist.name}
      subtitle={ct('library.workCount', { count: props.playlist.items.length })}
      onActivate={() => navigate(classicPaths.playlist(props.playlist.id))}
      onMenu={openMenu}
    />
  );
}

/** A recording saved before recordings kept their work: it can only open its page. */
function SavedRecordingRow(props: { recording: ClassicRecording }) {
  const navigate = useNavigate();
  return (
    <Show when={props.recording.work} fallback={
      <MediaRow
        seed={props.recording.id}
        cover={props.recording.cover}
        title={performersLine(props.recording)}
        subtitle={recordingFacts(props.recording)}
        onActivate={() => navigate(classicPaths.recording(props.recording.id, props.recording.work_id))}
      />
    }>{(work) => <RecordingRow work={work()} recording={props.recording} hideOwned />}</Show>
  );
}

/** What the listener keeps: works, recordings, composers, performers and playlists. */
export default function Library() {
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const shelf = createMemo<Shelf>(() => {
    const raw = Array.isArray(params.tab) ? params.tab[0] : params.tab;
    return SHELVES.includes(raw as Shelf) ? raw as Shelf : 'works';
  });
  const library = () => classicLibrary.snapshot();

  const shelves = () => [
    { value: 'works' as const, label: ct('library.works'), count: library().works.length },
    { value: 'recordings' as const, label: ct('library.recordings'), count: library().recordings.length },
    { value: 'composers' as const, label: ct('library.composers'), count: library().composers.length },
    { value: 'performers' as const, label: ct('library.performers'), count: library().performers.length },
    { value: 'playlists' as const, label: ct('library.playlists'), count: library().playlists.length },
  ];

  const newPlaylist = async () => {
    const name = await promptDialog({ title: ct('library.newPlaylist'), placeholder: ct('library.playlistName'), confirmLabel: ct('library.create') });
    if (!name) return;
    const created = await createPlaylist(name);
    if (created) navigate(classicPaths.playlist(created.id));
  };

  const emptyWithImport = (text: string) => (
    <EmptyState>
      {text}
      <A href="/settings/import" class={sectionLayout.action}>{ct('library.importFromSoundsible')}</A>
    </EmptyState>
  );

  return (
    <Page body ready={() => classicLibrary.loaded()} header={
      <ViewHeader
        title={t('nav.library')}
        onTitleTap={() => reselectPrimaryTab('/library')}
        filters={<ChipGroup<Shelf> label={t('nav.library')} options={shelves()} value={shelf()}
          onChange={(next) => setParams({ tab: next === 'works' ? undefined : next }, { replace: true })} />}
      />
    }>
      <Show when={!classicLibrary.failed()} fallback={<LoadFailed onRetry={() => void classicLibrary.reload()} />}>
        <Show when={classicLibrary.loaded()} fallback={<SkeletonRows variant="media" count={8} />}>
          <Switch>
            <Match when={shelf() === 'works'}>
              <Show when={library().works.length} fallback={emptyWithImport(ct('library.emptyWorks'))}>
                <div class={sectionLayout.rows}><For each={library().works}>{(work) => <WorkRow work={work} />}</For></div>
              </Show>
            </Match>
            <Match when={shelf() === 'recordings'}>
              <Show when={library().recordings.length} fallback={emptyWithImport(ct('library.emptyRecordings'))}>
                <div class={sectionLayout.rows}><For each={library().recordings}>{(recording) => <SavedRecordingRow recording={recording} />}</For></div>
              </Show>
            </Match>
            <Match when={shelf() === 'composers'}>
              <Show when={library().composers.length} fallback={<EmptyState>{ct('library.emptyComposers')}</EmptyState>}>
                <Rail expanded><For each={library().composers}>{(composer) => <ComposerCard composer={composer} />}</For></Rail>
              </Show>
            </Match>
            <Match when={shelf() === 'performers'}>
              <Show when={library().performers.length} fallback={<EmptyState>{ct('library.emptyPerformers')}</EmptyState>}>
                <div class={sectionLayout.rows}><For each={library().performers}>{(performer) => <PerformerRow performer={performer} />}</For></div>
              </Show>
            </Match>
            <Match when={shelf() === 'playlists'}>
              <Button class={styles.newPlaylist} variant="secondary" onClick={() => void newPlaylist()}>
                {menuIcons.playlist()}<span>{ct('library.newPlaylist')}</span>
              </Button>
              <Show when={library().playlists.length} fallback={<EmptyState>{ct('library.emptyPlaylists')}</EmptyState>}>
                <div class={sectionLayout.rows}><For each={library().playlists}>{(playlist) => <PlaylistRow playlist={playlist} />}</For></div>
              </Show>
            </Match>
          </Switch>
        </Show>
      </Show>
    </Page>
  );
}

