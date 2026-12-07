import { createEffect, createResource, createSignal, For, Show } from 'solid-js';
import { A, useNavigate, useParams, useSearchParams } from '@solidjs/router';
import { ActionButton } from '../../design/ActionButton';
import { menuIcons, PlayIcon, PlayNextIcon, QueueAddIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { toast } from '../../lib/toast';
import { EmptyState } from '../../shell/EmptyState';
import { EntityHero, entityLayout, EntityMenuCover } from '../../shell/EntityHero';
import { classicApi, developerTracesEnabled } from '../api';
import { ct } from '../i18n';
import {
  enqueueClassicRecording,
  formatTime,
  isPlayableResolution,
  playClassicRecording,
  playClassicRecordingNext,
  splitMovementLabel,
} from '../playback';
import { ResolutionChoicesPanel } from '../ResolutionChoicesPanel';
import { openTraceInspector } from '../TraceInspector';
import type { ClassicResolution } from '../types';
import styles from './ClassicScreens.module.css';

function roleLabel(role: string): string {
  switch (role) {
    case 'conductor': return ct('recording.roleConductor');
    case 'soloist': return ct('recording.roleSoloist');
    case 'orchestra': return ct('recording.roleOrchestra');
    case 'ensemble': return ct('recording.roleEnsemble');
    case 'choir': return ct('recording.roleChoir');
    default: return ct('recording.rolePerformer');
  }
}

export default function Recording() {
  const params = useParams<{ id: string }>();
  const [search] = useSearchParams();
  const navigate = useNavigate();
  const [saving, setSaving] = createSignal(false);
  const [resolving, setResolving] = createSignal(false);
  const [resolutionOverride, setResolutionOverride] = createSignal<ClassicResolution | null>(null);

  const recId = () => decodeURIComponent(params.id || '');
  const workIdParam = () => (Array.isArray(search.workId) ? search.workId[0] : search.workId) || undefined;

  const [detail, { refetch }] = createResource(
    () => ({ id: recId(), workId: workIdParam() }),
    ({ id, workId }) => classicApi.recording(id, workId),
  );
  const [library, { refetch: refetchLibrary }] = createResource(() => classicApi.library());

  createEffect(() => {
    recId();
    setResolutionOverride(null);
  });

  const activeResolution = () => resolutionOverride() ?? detail()?.resolution ?? null;
  const isSaved = () => Boolean(library()?.recordings?.some((r) => r.id === recId()));

  const toggleSave = async () => {
    const rec = detail()?.recording;
    if (!rec) return;
    setSaving(true);
    try {
      if (isSaved()) await classicApi.removeLibraryItem('recording', rec.id);
      else await classicApi.saveLibraryItem('recording', rec);
      await refetchLibrary();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setSaving(false);
    }
  };

  const resolveAndPlay = async (mode: 'play' | 'enqueue' | 'playNext', startIdx = 0) => {
    const d = detail();
    if (!d) return;
    setResolving(true);
    try {
      const current = activeResolution();
      const res = isPlayableResolution(current)
        ? current!
        : await classicApi.resolveRecording(d.recording.id, { workId: d.work.id });
      setResolutionOverride(res);
      if (isPlayableResolution(res)) {
        if (mode === 'play') {
          playClassicRecording(d.work, d.recording, res, startIdx);
          toast.success(ct('work.unitPlaying', { label: d.work.display_title || d.work.title }));
        } else if (mode === 'enqueue') {
          enqueueClassicRecording(d.work, d.recording, res);
          toast.success(ct('work.unitEnqueued'));
        } else {
          playClassicRecordingNext(d.work, d.recording, res);
          toast.success(ct('work.unitPlayNext'));
        }
      }
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setResolving(false);
    }
  };

  const movementRows = () => {
    const res = activeResolution();
    if (res?.movements && res.movements.length > 0) return res.movements;
    return detail()?.recording?.movements || detail()?.work?.movements || [];
  };

  return (
    <div
      class={entityLayout.page}
      ref={(el) => registerPrimaryScroll(el)}
      data-primary-scroll
    >
      <Show
        when={detail()}
        fallback={
          <div class={entityLayout.body}>
            <EmptyState compact tone={detail.error ? 'danger' : 'neutral'}>
              {detail.error ? ct('app.errorLoad') : ct('app.loading')}
            </EmptyState>
          </div>
        }
      >
        {(d) => (
          <>
            <EntityHero
              name={d().recording.performers_summary}
              kind={ct('recording.title')}
              back={() => window.history.back()}
              backLabel={ct('work.back')}
              art={<EntityMenuCover name={d().recording.performers_summary} cover={d().recording.cover ?? undefined} />}
              credit={
                <A
                  href={`/work/${encodeURIComponent(d().work.id)}`}
                  class={styles.creditLink}
                >
                  {d().work.display_title || d().work.title}
                </A>
              }
              meta={[
                d().recording.label ?? '',
                d().recording.year ? String(d().recording.year) : '',
                d().recording.completeness,
              ]}
              actions={
                <>
                  <ActionButton
                    tone="primary"
                    icon={<PlayIcon size={18} />}
                    label={resolving() ? ct('work.resolving') : ct('work.play')}
                    busy={resolving()}
                    onClick={() => void resolveAndPlay('play')}
                  />
                  <ActionButton
                    icon={<PlayNextIcon size={18} />}
                    label={ct('work.playNext')}
                    disabled={resolving()}
                    onClick={() => void resolveAndPlay('playNext')}
                  />
                  <ActionButton
                    icon={<QueueAddIcon size={18} />}
                    label={ct('work.enqueue')}
                    disabled={resolving()}
                    onClick={() => void resolveAndPlay('enqueue')}
                  />
                  <ActionButton
                    icon={isSaved() ? menuIcons.check() : menuIcons.save()}
                    label={isSaved() ? ct('recording.savedRecording') : ct('recording.saveRecording')}
                    busy={saving()}
                    onClick={() => void toggleSave()}
                  />
                  <Show when={developerTracesEnabled()}>
                    <ActionButton
                      icon={menuIcons.info()}
                      label={ct('work.inspectTraces')}
                      onClick={() => openTraceInspector({ workId: d().work.id, recordingId: d().recording.id })}
                    />
                  </Show>
                </>
              }
            />

            <div class={`${entityLayout.body} ${sectionLayout.stack}`}>
              <Show when={activeResolution()}>
                {(res) => (
                  <ResolutionChoicesPanel
                    resolution={res()}
                    recordingId={d().recording.id}
                    onUpdated={(next) => {
                      setResolutionOverride(next);
                      if (isPlayableResolution(next)) {
                        playClassicRecording(d().work, d().recording, next, 0);
                      }
                      void refetch();
                    }}
                    onSelectInterpretation={(altId) =>
                      navigate(`/recording/${encodeURIComponent(altId)}?workId=${encodeURIComponent(d().work.id)}`)
                    }
                  />
                )}
              </Show>

              <Show when={(d().recording.performers || []).length > 0}>
                <Section title={ct('recording.creditsHeading')}>
                  <div class={sectionLayout.rows}>
                    <For each={d().recording.performers}>
                      {(perf) => (
                        <ListRow
                          round
                          seed={perf.id}
                          title={perf.name}
                          subtitle={perf.instrument || undefined}
                          badge={<Tag tone="accent">{roleLabel(perf.role)}</Tag>}
                          onActivate={() => navigate(`/performer/${encodeURIComponent(perf.id)}`)}
                        />
                      )}
                    </For>
                  </div>
                </Section>
              </Show>

              <Section title={ct('recording.tracksHeading')}>
                <div class={sectionLayout.rows}>
                  <For each={movementRows()}>
                    {(mvt, idx) => {
                      const hasAudio = Boolean(mvt.video_id || mvt.track_id);
                      const isLocal = mvt.source === 'local' || mvt.source_kind === 'local';
                      const split = splitMovementLabel(mvt.title, mvt.position);
                      return (
                        <ListRow
                          artwork={false}
                          index={split.index}
                          title={split.title}
                          titleBadge={
                            mvt.attacca_next ? (
                              <Tag tone="info">{ct('work.attacca')}</Tag>
                            ) : undefined
                          }
                          subtitle={mvt.confidence_reason || undefined}
                          badge={
                            isLocal ? (
                              <Tag tone="info">{ct('recording.localSource')}</Tag>
                            ) : mvt.verified ? (
                              <Tag tone="success">{ct('recording.verified')}</Tag>
                            ) : hasAudio ? (
                              <Tag tone="warning">{ct('recording.unverified')}</Tag>
                            ) : (
                              <Tag tone="danger">{ct('recording.missing')}</Tag>
                            )
                          }
                          trailing={
                            mvt.duration ? (
                              <span class={styles.duration}>{formatTime(mvt.duration)}</span>
                            ) : undefined
                          }
                          onActivate={hasAudio ? () => void resolveAndPlay('play', idx()) : undefined}
                        />
                      );
                    }}
                  </For>
                </div>
              </Section>

              <Show when={(d().recording.releases || []).length > 0}>
                <Section title={ct('recording.releasesHeading')}>
                  <div class={sectionLayout.rows}>
                    <For each={d().recording.releases || []}>
                      {(rel) => (
                        <ListRow
                          seed={rel.id}
                          cover={rel.cover}
                          title={rel.title}
                          subtitle={[rel.label, rel.year ? String(rel.year) : ''].filter(Boolean).join(' · ') || undefined}
                          badge={<Tag tone="neutral">{rel.completeness}</Tag>}
                        />
                      )}
                    </For>
                  </div>
                </Section>
              </Show>
            </div>
          </>
        )}
      </Show>
    </div>
  );
}
