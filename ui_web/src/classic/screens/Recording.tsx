import { A, useNavigate, useParams, useSearchParams } from '@solidjs/router';
import { createEffect, createResource, For, Show } from 'solid-js';
import { ActionButton } from '../../design/ActionButton';
import { menuIcons, PlayIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { t } from '../../lib/i18n';
import { navigateBackOr } from '../../lib/scrollHistory';
import { state } from '../../stores';
import { EntityHero, EntityMenuCover } from '../../shell/EntityHero';
import { EntityBody, EntityPage } from '../../shell/EntityPage';
import { classicPaths, openRecordingMenu } from '../actions';
import { classicApi, developerTracesEnabled } from '../api';
import { OptionsAction, PerformerRow, RecordingHolding } from '../components';
import { ct } from '../i18n';
import { completenessLabel, durationLabel, workTitle } from '../labels';
import { isPending, knownResolution, performRecording, performResolved, rememberResolution } from '../playback';
import { ResolutionChoicesPanel } from '../ResolutionChoicesPanel';
import { openTraceInspector } from '../TraceInspector';
import type { ClassicMovement } from '../types';
import { isPlayableResolution, splitMovementLabel } from '../units';
import styles from './ClassicScreens.module.css';

function movementTag(movement: ClassicMovement) {
  if (movement.source === 'local' || movement.source_kind === 'local') return <Tag tone="info">{ct('recording.fromLibrary')}</Tag>;
  if (!movement.video_id && !movement.track_id) return <Tag tone="danger">{ct('recording.missing')}</Tag>;
  if (!movement.verified) return <Tag tone="warning">{ct('recording.unverified')}</Tag>;
  return undefined;
}

/** One recording of a work: who plays it, where its audio comes from, and the
 * choices the listener has when part of it could not be found. */
export default function Recording() {
  const params = useParams<{ id: string }>();
  const [search] = useSearchParams();
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  const recordingId = () => decodeURIComponent(params.id || '');
  const workId = () => (Array.isArray(search.workId) ? search.workId[0] : search.workId) || undefined;
  const [detail, { refetch }] = createResource(
    () => ({ id: recordingId(), workId: workId() }),
    ({ id, workId }) => classicApi.recording(id, workId),
  );
  createEffect(() => {
    const resolution = detail()?.resolution;
    if (resolution && !knownResolution(resolution.recording_id)) rememberResolution(resolution);
  });

  return (
    <EntityPage value={detail.latest} loading={detail.loading && !detail.latest} failed={Boolean(detail.error)} onRetry={() => void refetch()}>
      {(d) => {
        const work = () => d().work;
        const recording = () => d().recording;
        const resolution = () => knownResolution(recording().id) ?? d().resolution;
        const needsListener = () => {
          const current = resolution();
          return Boolean(current && (!isPlayableResolution(current) || current.source_warning || current.mixed_performance_warning));
        };
        const movements = () => {
          const resolved = resolution()?.movements;
          return resolved?.length ? resolved : recording().movements?.length ? recording().movements! : work().movements;
        };
        const playingThis = () => state.playback.currentTrack?.recordingId === recording().id;
        const openMenu = () => openRecordingMenu(work(), recording(), go, { onRecordingPage: true });
        return (
          <>
            <EntityHero
              name={workTitle(work())}
              kind={ct('recording.kind')}
              back={() => navigateBackOr(navigate, classicPaths.work(work().id))}
              backLabel={t('common.back')}
              art={<EntityMenuCover name={workTitle(work())} cover={recording().cover ?? work().composer?.portrait_url ?? undefined} onOpen={openMenu} />}
              openMenu={openMenu}
              credit={<span class={styles.credits}>
                <For each={recording().performers}>{(performer, index) => <>
                  <Show when={index() > 0}>{', '}</Show>
                  <A href={classicPaths.performer(performer.id)} class={styles.creditLink}>{performer.name}</A>
                </>}</For>
                <Show when={!recording().performers?.length}>{recording().performers_summary}</Show>
              </span>}
              meta={[
                work().composer?.name ?? '',
                recording().year ? String(recording().year) : '',
                recording().label ?? '',
                recording().completeness !== 'complete' ? completenessLabel(recording().completeness) : '',
                (recording().reissue_count ?? 1) > 1 ? ct('recording.reissues', { count: recording().reissue_count! }) : '',
              ]}
              actions={<>
                <ActionButton tone="primary" icon={<PlayIcon size={16} />} label={t('common.play')}
                  busy={isPending(recording().id)} onClick={() => void performRecording(work(), recording(), 'play')} />
                <RecordingHolding work={work()} recording={recording()} tooltip framed />
                <Show when={developerTracesEnabled()}>
                  <ActionButton icon={menuIcons.info()} label={ct('work.traces')}
                    onClick={() => openTraceInspector({ workId: work().id, recordingId: recording().id })} />
                </Show>
                <OptionsAction onOpen={openMenu} />
              </>}
            />
            <EntityBody>
              <Show when={needsListener() ? resolution() : null}>{(current) => (
                <ResolutionChoicesPanel
                  resolution={current()}
                  recordingId={recording().id}
                  onUpdated={(next) => {
                    rememberResolution(next);
                    if (isPlayableResolution(next)) performResolved(work(), recording(), next, 'play');
                  }}
                  onSelectInterpretation={(otherId) => go(classicPaths.recording(otherId, work().id))}
                />
              )}</Show>

              <Section title={ct('recording.tracks')}>
                <div class={sectionLayout.rows}>
                  <For each={movements()}>{(movement, index) => {
                    const label = splitMovementLabel(movement.title, movement.position);
                    const audible = Boolean(movement.video_id || movement.track_id) || !resolution();
                    return (
                      <ListRow
                        artwork={false}
                        index={label.index}
                        title={label.title}
                        titleBadge={movement.attacca_next ? <Tag tone="info">{ct('work.attacca')}</Tag> : undefined}
                        badge={resolution() ? movementTag(movement) : undefined}
                        trailing={<Show when={movement.duration}><span class={styles.duration}>{durationLabel(movement.duration)}</span></Show>}
                        active={playingThis() && state.playback.currentTrack?.unitIndex === index()}
                        disabled={!audible}
                        onActivate={audible ? () => void performRecording(work(), recording(), 'play', index()) : undefined}
                      />
                    );
                  }}</For>
                </div>
              </Section>

              <Show when={recording().performers?.length}>
                <Section title={ct('recording.performers')}>
                  <div class={sectionLayout.rows}>
                    <For each={recording().performers}>{(performer) => <PerformerRow performer={performer} />}</For>
                  </div>
                </Section>
              </Show>

              <Show when={recording().releases?.length}>
                <Section title={ct('recording.releases')} note={ct('recording.releasesNote')}>
                  <div class={sectionLayout.rows}>
                    <For each={recording().releases}>{(release) => (
                      <ListRow
                        seed={release.id}
                        cover={release.cover}
                        title={release.title}
                        subtitle={[release.label, release.year ? String(release.year) : '', completenessLabel(release.completeness)].filter(Boolean).join(' · ') || undefined}
                      />
                    )}</For>
                  </div>
                </Section>
              </Show>
            </EntityBody>
          </>
        );
      }}
    </EntityPage>
  );
}
