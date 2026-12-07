import { createMemo, createResource, createSignal, For, Show } from 'solid-js';
import { A, useNavigate, useParams } from '@solidjs/router';
import { ActionButton } from '../../design/ActionButton';
import { openActionMenu } from '../../design/ActionMenu';
import Button from '../../design/Button';
import { Chip } from '../../design/ChipGroup';
import { menuIcons, PlayIcon, PlayNextIcon, QueueAddIcon, RefreshIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Notice } from '../../design/Notice';
import { Section, sectionLayout } from '../../design/Section';
import { Tag, type TagTone } from '../../design/Tag';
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
} from '../playback';
import { ResolutionChoicesPanel } from '../ResolutionChoicesPanel';
import { openTraceInspector } from '../TraceInspector';
import type { ClassicRecording, ClassicResolution } from '../types';

function completenessTone(c: string): TagTone {
  if (c === 'complete' || c === 'local') return 'success';
  if (c === 'partial') return 'warning';
  return 'neutral';
}

function completenessLabel(c: string): string {
  switch (c) {
    case 'complete': return ct('work.badgeComplete');
    case 'partial': return ct('work.badgePartial');
    case 'excerpt': return ct('work.badgeExcerpt');
    case 'local': return ct('work.badgeLocal');
    default: return c;
  }
}

function statusLabel(status?: string): string {
  switch (status) {
    case 'playable':
    case 'resolved': return ct('work.statusReady');
    case 'partial': return ct('work.statusPartial');
    case 'unresolved':
    case 'needs_selection': return ct('work.statusUnresolved');
    case 'unavailable': return ct('work.statusUnavailable');
    default: return ct('work.statusUnknown');
  }
}

export default function Work() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const [hideExcerpts, setHideExcerpts] = createSignal(true);
  const [refreshNonce, setRefreshNonce] = createSignal(0);
  const [saving, setSaving] = createSignal(false);
  const [resolvingId, setResolvingId] = createSignal<string | null>(null);
  const [resolutions, setResolutions] = createSignal<Record<string, ClassicResolution>>({});

  const workId = () => decodeURIComponent(params.id || '');
  const [work] = createResource(workId, (id) => classicApi.work(id));
  const [interps, { refetch: refetchInterps }] = createResource(
    () => ({ id: workId(), refresh: refreshNonce() > 0 }),
    ({ id, refresh }) => classicApi.interpretations(id, refresh),
  );
  const [library, { refetch: refetchLibrary }] = createResource(() => classicApi.library());

  const isSaved = () => Boolean(library()?.works?.some((item) => item.id === workId()));

  const recordings = createMemo(() => {
    const list = interps()?.recordings || [];
    if (!hideExcerpts()) return list;
    const filtered = list.filter((rec) => !rec.is_excerpt && !rec.is_compilation);
    return filtered.length > 0 ? filtered : list;
  });

  const toggleSave = async () => {
    const w = work();
    if (!w) return;
    setSaving(true);
    try {
      if (isSaved()) await classicApi.removeLibraryItem('work', w.id);
      else await classicApi.saveLibraryItem('work', w);
      await refetchLibrary();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setSaving(false);
    }
  };

  const openPlaylistPicker = () => {
    const w = work();
    const playlists = library()?.playlists || [];
    if (!w) return;
    if (playlists.length === 0) {
      toast.info(ct('work.noPlaylists'));
      return;
    }
    openActionMenu({
      title: ct('work.choosePlaylist'),
      actions: playlists.map((pl) => ({
        icon: menuIcons.playlist(),
        label: pl.name,
        onSelect: () => {
          void classicApi
            .addPlaylistItem(pl.id, {
              work_id: w.id,
              title: w.display_title || w.title,
              work: w,
            })
            .then(() => {
              toast.success(ct('work.addedToPlaylist'));
              void refetchLibrary();
            })
            .catch(() => toast.error(ct('app.errorLoad')));
        },
      })),
    });
  };

  const resolveAndPerform = async (
    rec: ClassicRecording,
    action: 'play' | 'enqueue' | 'playNext',
    startIdx = 0,
  ) => {
    const w = work();
    if (!w) return;
    setResolvingId(rec.id);
    try {
      const cached = resolutions()[rec.id];
      const res = isPlayableResolution(cached)
        ? cached!
        : await classicApi.resolveRecording(rec.id, { workId: w.id });
      setResolutions((prev) => ({ ...prev, [rec.id]: res }));
      if (isPlayableResolution(res)) {
        if (action === 'play') {
          playClassicRecording(w, rec, res, startIdx);
          toast.success(ct('work.unitPlaying', { label: w.display_title || w.title }));
        } else if (action === 'enqueue') {
          enqueueClassicRecording(w, rec, res);
          toast.success(ct('work.unitEnqueued'));
        } else {
          playClassicRecordingNext(w, rec, res);
          toast.success(ct('work.unitPlayNext'));
        }
      }
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setResolvingId(null);
    }
  };

  const handleChoiceUpdated = (rec: ClassicRecording, next: ClassicResolution) => {
    const w = work();
    setResolutions((prev) => ({ ...prev, [rec.id]: next }));
    if (w && isPlayableResolution(next)) {
      playClassicRecording(w, rec, next, 0);
      toast.success(ct('work.unitPlaying', { label: w.display_title || w.title }));
    }
  };

  return (
    <div
      class={entityLayout.page}
      ref={(el) => registerPrimaryScroll(el)}
      data-primary-scroll
    >
      <Show
        when={work()}
        fallback={
          <div class={entityLayout.body}>
            <EmptyState compact tone={work.error ? 'danger' : 'neutral'}>
              {work.error ? ct('app.errorLoad') : ct('app.loading')}
            </EmptyState>
          </div>
        }
      >
        {(w) => (
          <>
            <EntityHero
              name={w().display_title || w().title}
              kind={w().catalogue_number || ct('composers.worksHeading')}
              back={() => window.history.back()}
              backLabel={ct('work.back')}
              art={
                <EntityMenuCover
                  name={w().display_title || w().title}
                  cover={w().composer?.portrait_url ?? undefined}
                />
              }
              credit={
                <Show when={w().composer}>
                  {(composer) => (
                    <A
                      href={`/composer/${encodeURIComponent(composer().id)}`}
                      style={{ color: 'var(--accent-ink)', 'text-decoration': 'none', 'font-weight': 'var(--fw-medium)' }}
                    >
                      {composer().name}
                    </A>
                  )}
                </Show>
              }
              meta={[
                w().key ?? '',
                w().genre ?? '',
                w().year ? String(w().year) : '',
                w().movements.length > 1
                  ? ct('home.movementsCount', { count: w().movements.length })
                  : ct('home.singleMovement'),
              ]}
              actions={
                <>
                  <ActionButton
                    icon={isSaved() ? menuIcons.check() : menuIcons.save()}
                    label={isSaved() ? ct('work.savedWork') : ct('work.saveWork')}
                    busy={saving()}
                    onClick={() => void toggleSave()}
                  />
                  <ActionButton
                    icon={menuIcons.playlist()}
                    label={ct('work.addToPlaylist')}
                    onClick={openPlaylistPicker}
                  />
                  <Show when={developerTracesEnabled()}>
                    <ActionButton
                      icon={menuIcons.info()}
                      label={ct('work.inspectTraces')}
                      onClick={() => openTraceInspector({ workId: w().id })}
                    />
                  </Show>
                </>
              }
            />

            <div class={`${entityLayout.body} ${sectionLayout.stack}`}>
              <Show when={w().movements.length > 0}>
                <Section title={ct('work.movementsHeading')}>
                  <div class={sectionLayout.rows}>
                    <For each={w().movements}>
                      {(mvt) => (
                        <ListRow
                          artwork={false}
                          leading={
                            <span style={{ width: 'var(--space-xl)', 'text-align': 'center', color: 'var(--ink-tertiary)', 'font-variant-numeric': 'tabular-nums' }}>
                              {mvt.position}
                            </span>
                          }
                          title={mvt.title}
                          subtitle={mvt.duration ? formatTime(mvt.duration) : undefined}
                          badge={
                            mvt.attacca_next ? (
                              <Tag tone="info">{ct('work.attacca')}</Tag>
                            ) : undefined
                          }
                        />
                      )}
                    </For>
                  </div>
                </Section>
              </Show>

              <Section
                title={ct('work.interpretationsHeading')}
                action={
                  <div style={{ display: 'flex', gap: 'var(--space-xs)', 'flex-wrap': 'wrap', 'align-items': 'center' }}>
                    <Chip pressed={hideExcerpts()} onClick={() => setHideExcerpts(!hideExcerpts())}>
                      {ct('work.hideExcerpts')}
                    </Chip>
                    <Button
                      variant="ghost"
                      size="sm"
                      disabled={interps.loading}
                      onClick={() => {
                        setRefreshNonce((n) => n + 1);
                        void refetchInterps();
                      }}
                    >
                      <RefreshIcon size={16} />
                      <span>{ct('work.refreshInterpretations')}</span>
                    </Button>
                  </div>
                }
              >
                <Show when={interps.loading}>
                  <Notice tone="info">{ct('work.loadingInterpretations')}</Notice>
                </Show>

                <Show
                  when={recordings().length > 0}
                  fallback={
                    <Show when={!interps.loading}>
                      <EmptyState compact>{ct('work.noInterpretations')}</EmptyState>
                    </Show>
                  }
                >
                  <div style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-md)' }}>
                    <For each={recordings()}>
                      {(rec) => {
                        const res = () => resolutions()[rec.id];
                        const choicePanelRes = () => {
                          const current = res();
                          if (!current) return undefined;
                          if (!isPlayableResolution(current) || current.source_warning || current.mixed_performance_warning) {
                            return current;
                          }
                          return undefined;
                        };
                        const isBusy = () => resolvingId() === rec.id;
                        const statusText = () => statusLabel(res()?.status || rec.audio_status?.status);
                        return (
                          <div
                            data-testid={`interpretation-card-${rec.id}`}
                            style={{
                              display: 'flex',
                              'flex-direction': 'column',
                              gap: 'var(--space-sm)',
                              padding: 'var(--space-md)',
                              background: 'var(--bg-raised)',
                              border: '1px solid var(--hairline)',
                              'border-radius': 'var(--radius-md)',
                            }}
                          >
                            <ListRow
                              seed={rec.id}
                              cover={rec.cover}
                              title={rec.performers_summary}
                              subtitle={[rec.label, rec.year ? String(rec.year) : ''].filter(Boolean).join(' · ')}
                              badge={
                                <div style={{ display: 'flex', gap: 'var(--space-2xs)', 'flex-wrap': 'wrap' }}>
                                  <Tag tone={completenessTone(rec.completeness)}>
                                    {completenessLabel(rec.completeness)}
                                  </Tag>
                                  <Show when={rec.is_compilation}>
                                    <Tag tone="warning">{ct('work.badgeCompilation')}</Tag>
                                  </Show>
                                  <Show when={(rec.reissue_count ?? 1) > 1}>
                                    <Tag tone="neutral">{ct('work.reissues', { count: rec.reissue_count ?? 1 })}</Tag>
                                  </Show>
                                  <Tag tone={res()?.status === 'playable' ? 'success' : 'neutral'}>
                                    {statusText()}
                                  </Tag>
                                </div>
                              }
                              onActivate={() => navigate(`/recording/${encodeURIComponent(rec.id)}?workId=${encodeURIComponent(w().id)}`)}
                            />

                            <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-xs)' }}>
                              <Button
                                size="sm"
                                variant="primary"
                                disabled={isBusy()}
                                onClick={() => void resolveAndPerform(rec, 'play')}
                              >
                                <PlayIcon size={16} />
                                <span>{isBusy() ? ct('work.resolving') : ct('work.play')}</span>
                              </Button>
                              <Button
                                size="sm"
                                variant="secondary"
                                disabled={isBusy()}
                                onClick={() => void resolveAndPerform(rec, 'playNext')}
                              >
                                <PlayNextIcon size={16} />
                                <span>{ct('work.playNext')}</span>
                              </Button>
                              <Button
                                size="sm"
                                variant="secondary"
                                disabled={isBusy()}
                                onClick={() => void resolveAndPerform(rec, 'enqueue')}
                              >
                                <QueueAddIcon size={16} />
                                <span>{ct('work.enqueue')}</span>
                              </Button>
                              <Button
                                size="sm"
                                variant="ghost"
                                onClick={() =>
                                  navigate(`/recording/${encodeURIComponent(rec.id)}?workId=${encodeURIComponent(w().id)}`)
                                }
                              >
                                {ct('work.inspect')}
                              </Button>
                            </div>

                            <Show when={choicePanelRes()}>
                              {(currentRes) => (
                                <ResolutionChoicesPanel
                                  resolution={currentRes()}
                                  recordingId={rec.id}
                                  onUpdated={(next) => handleChoiceUpdated(rec, next)}
                                  onSelectInterpretation={(altRecId) =>
                                    navigate(`/recording/${encodeURIComponent(altRecId)}?workId=${encodeURIComponent(w().id)}`)
                                  }
                                />
                              )}
                            </Show>
                          </div>
                        );
                      }}
                    </For>
                  </div>
                </Show>
              </Section>
            </div>
          </>
        )}
      </Show>
    </div>
  );
}
