import { A, useNavigate, useParams } from '@solidjs/router';
import { createEffect, createMemo, createResource, createSignal, For, onCleanup, Show } from 'solid-js';
import { ActionButton } from '../../design/ActionButton';
import { Chip } from '../../design/ChipGroup';
import { Control } from '../../design/Control';
import { menuIcons, PlayIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Notice } from '../../design/Notice';
import { Section, sectionLayout } from '../../design/Section';
import { SkeletonRows } from '../../design/Skeleton';
import { Cluster } from '../../design/Stack';
import { Tag } from '../../design/Tag';
import { t } from '../../lib/i18n';
import { navigateBackOr } from '../../lib/scrollHistory';
import { state } from '../../stores';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { EntityHero, EntityMenuCover } from '../../shell/EntityHero';
import { EntityBody, EntityPage } from '../../shell/EntityPage';
import { classicPaths, openWorkMenu } from '../actions';
import { classicApi, developerTracesEnabled } from '../api';
import { BookmarkToggle, OptionsAction, RecordingRow } from '../components';
import { ct } from '../i18n';
import { durationLabel, genreLabel, keyBesideTitle, movementCountLabel, workTitle } from '../labels';
import { audioBeingChecked, interpretationsFor, isPending, performResolved, playWork, rememberResolution } from '../playback';
import { ResolutionChoicesPanel } from '../ResolutionChoicesPanel';
import { openTraceInspector } from '../TraceInspector';
import type { ClassicRecording, ClassicResolution } from '../types';
import { isPlayableResolution, splitMovementLabel } from '../units';
import styles from './ClassicScreens.module.css';

export default function Work() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  const workId = () => decodeURIComponent(params.id || '');
  const [work, { refetch }] = createResource(workId, (id) => classicApi.work(id));
  const [refresh, setRefresh] = createSignal(0);
  const [reread, setReread] = createSignal(0);
  const [interps, { refetch: refetchInterps }] = createResource(
    () => ({ id: workId(), refresh: refresh(), reread: reread() }),
    ({ id, refresh, reread }) => interpretationsFor(id, refresh > 0, reread > 0),
  );
  // While the engine looks for some recordings' audio, ask it again for their state and order.
  createEffect(() => {
    if (!audioBeingChecked(interps.latest?.recordings)) return;
    const timer = setTimeout(() => setReread((n) => n + 1), 2000);
    onCleanup(() => clearTimeout(timer));
  });
  const [withExcerpts, setWithExcerpts] = createSignal(false);
  const [choice, setChoice] = createSignal<{ recording: ClassicRecording; resolution: ClassicResolution } | null>(null);

  /** The catalogue's movements, or those read off the recordings when it had none. */
  const fullWork = createMemo(() => {
    const w = work.latest;
    if (!w) return undefined;
    const inferred = interps.latest?.work_id === w.id ? interps.latest?.movements : null;
    // A fresh reading of the releases replaces the one the page loaded with.
    return inferred?.length ? { ...w, movements: inferred, movements_source: 'recordings' as const } : w;
  });

  const hiddenCount = createMemo(() => (interps.latest?.recordings || []).filter((r) => r.is_excerpt || r.is_compilation).length);
  const recordings = createMemo(() => {
    const all = interps.latest?.recordings || [];
    const whole = all.filter((r) => !r.is_excerpt && !r.is_compilation);
    return withExcerpts() || whole.length === 0 ? all : whole;
  });

  const choiceUpdated = (recording: ClassicRecording, next: ClassicResolution) => {
    rememberResolution(next);
    const w = fullWork();
    const playable = isPlayableResolution(next);
    if (w && playable) performResolved(w, recording, next, 'play');
    // A source that is not the recording itself stays explained under its row.
    const warned = Boolean(next.source_warning || next.mixed_performance_warning);
    setChoice(playable && !warned ? null : { recording, resolution: next });
  };

  return (
    <EntityPage value={fullWork()} loading={work.loading && !work.latest} failed={Boolean(work.error)} onRetry={() => void refetch()}>
      {(w) => {
        const title = () => workTitle(w());
        const openMenu = () => openWorkMenu(w(), go);
        const playing = () => state.playback.currentTrack?.workId === w().id;
        return (
          <>
            <EntityHero
              name={title()}
              kind={genreLabel(w().genre) || ct('work.kind')}
              back={() => navigateBackOr(navigate, w().composer ? classicPaths.composer(w().composer_id) : '/')}
              backLabel={t('common.back')}
              art={<EntityMenuCover name={title()} cover={w().composer?.portrait_url ?? undefined} onOpen={openMenu} />}
              openMenu={openMenu}
              credit={<Show when={w().composer}>{(composer) => (
                <A href={classicPaths.composer(composer().id)} class={styles.creditLink}>{composer().name}</A>
              )}</Show>}
              meta={[
                w().catalogue_number && !title().includes(w().catalogue_number!) ? w().catalogue_number! : '',
                keyBesideTitle(w()),
                w().year ? String(w().year) : '',
                movementCountLabel(w().movements.length),
                w().instrumentation ?? '',
              ]}
              actions={<>
                <ActionButton tone="primary" icon={<PlayIcon size={16} />} label={t('common.play')}
                  busy={isPending(w().id)} onClick={() => void playWork(w())} />
                <BookmarkToggle kind="work" item={w()} />
                <Show when={developerTracesEnabled()}>
                  <ActionButton icon={menuIcons.info()} label={ct('work.traces')} onClick={() => openTraceInspector({ workId: w().id })} />
                </Show>
                <OptionsAction onOpen={openMenu} />
              </>}
            />
            <EntityBody>
              <Show when={w().movements.length > 1}>
                <Section title={ct('work.movements')}>
                  <Show when={w().movements_source === 'recordings'}>
                    <Notice tone="info">{ct('work.movementsFromRecordings')}</Notice>
                  </Show>
                  <div class={sectionLayout.rows}>
                    <For each={w().movements}>{(movement, index) => {
                      const label = splitMovementLabel(movement.title, movement.position);
                      return (
                        <ListRow
                          artwork={false}
                          index={label.index}
                          title={label.title}
                          titleBadge={movement.attacca_next ? <Tag tone="info">{ct('work.attacca')}</Tag> : undefined}
                          trailing={<Show when={movement.duration}><span class={styles.duration}>{durationLabel(movement.duration)}</span></Show>}
                          active={playing() && state.playback.currentTrack?.unitIndex === index()}
                          actionLabel={ct('work.playFromMovement', { movement: label.title })}
                          onActivate={() => void playWork(w(), { startIndex: index() })}
                        />
                      );
                    }}</For>
                  </div>
                </Section>
              </Show>

              <Section title={ct('work.recordings')}
                note={interps.latest?.recordings.length ? ct('work.recordingsNote') : undefined}
                action={<Control class={sectionLayout.action} disabled={interps.loading}
                  onClick={() => setRefresh((n) => n + 1)}>{ct('work.searchAgain')}</Control>}>
                <Show when={hiddenCount() > 0 && hiddenCount() < (interps.latest?.recordings.length ?? 0)}>
                  <Cluster gap="xs">
                    <Chip pressed={withExcerpts()} count={hiddenCount()} onClick={() => setWithExcerpts(!withExcerpts())}>
                      {ct('work.includeExcerpts')}
                    </Chip>
                  </Cluster>
                </Show>
                <Show when={!interps.error} fallback={<LoadFailed compact onRetry={() => void refetchInterps()} />}>
                  <Show when={!interps.loading || recordings().length > 0} fallback={<>
                    <Notice tone="info">{ct('work.findingRecordings')}</Notice>
                    <SkeletonRows variant="media" count={4} />
                  </>}>
                    <Show when={recordings().length > 0} fallback={<EmptyState compact>{ct('work.noRecordings')}</EmptyState>}>
                      <div class={sectionLayout.rows}>
                        <For each={recordings()}>{(recording) => (
                          <div data-testid={`interpretation-card-${recording.id}`}>
                            <RecordingRow work={w()} recording={recording} onWorkPage
                              onNeedsChoice={(resolution) => setChoice({ recording, resolution })} />
                            <Show when={choice()?.recording.id === recording.id ? choice() : null}>{(current) => (
                              <div class={styles.choicePanel}>
                                <ResolutionChoicesPanel
                                  resolution={current().resolution}
                                  recordingId={recording.id}
                                  onUpdated={(next) => choiceUpdated(recording, next)}
                                  onSelectInterpretation={(otherId) => go(classicPaths.recording(otherId, w().id))}
                                />
                              </div>
                            )}</Show>
                          </div>
                        )}</For>
                      </div>
                    </Show>
                  </Show>
                </Show>
              </Section>
            </EntityBody>
          </>
        );
      }}
    </EntityPage>
  );
}
