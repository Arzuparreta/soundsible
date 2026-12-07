import { createMemo, createSignal, For, Show } from 'solid-js';
import Button from '../design/Button';
import { Notice } from '../design/Notice';
import { Cluster, Stack, SurfaceCard } from '../design/Stack';
import { Tag } from '../design/Tag';
import { toast } from '../lib/toast';
import { classicApi, developerTracesEnabled } from './api';
import { ct } from './i18n';
import styles from './ResolutionChoicesPanel.module.css';
import { openTraceInspector } from './TraceInspector';
import type { ClassicQ2Choice, ClassicResolution, ClassicWholeWorkCandidate } from './types';
import { formatDuration } from '../lib/format';

function choiceHeadingKey(id: ClassicQ2Choice['id']): string {
  switch (id) {
    case 'alternate_release': return 'q2.choice1Title';
    case 'missing_movements_only': return 'q2.choice2Title';
    case 'other_interpretations': return 'q2.choice3Title';
    case 'whole_work_video': return 'q2.choice4Title';
    case 'movement_by_movement': return 'q2.choice5Title';
    case 'unavailable': return 'q2.choice6Title';
    default: return id;
  }
}

export function ResolutionChoicesPanel(props: {
  resolution: ClassicResolution;
  recordingId: string;
  onUpdated: (next: ClassicResolution) => void;
  onSelectInterpretation?: (recordingId: string) => void;
}) {
  const [busyChoice, setBusyChoice] = createSignal<string | null>(null);

  const statusNotice = createMemo<{ tone: 'success' | 'warning' | 'danger' | 'info' | 'neutral'; text: string }>(() => {
    const res = props.resolution;
    if (res.status === 'unavailable') {
      return { tone: 'neutral', text: res.source_warning || ct('q2.unavailableNotice') };
    }
    if (res.source_kind === 'whole_work_video') {
      return { tone: 'warning', text: res.source_warning || ct('q2.wholeWorkNotice') };
    }
    if (res.mixed_performance_warning || res.source_kind === 'movement_by_movement') {
      return { tone: 'warning', text: res.source_warning || ct('q2.mixedNotice') };
    }
    if (res.status === 'partial') {
      return { tone: 'warning', text: res.reason || ct('q2.partialNotice') };
    }
    if (res.status === 'unresolved' || res.status === 'needs_selection') {
      return { tone: 'warning', text: res.reason || ct('q2.unresolvedNotice') };
    }
    return { tone: 'success', text: res.source_warning || ct('q2.resolvedNotice') };
  });

  const applyChoice = async (choice: string, payload: Record<string, unknown> = {}) => {
    setBusyChoice(choice);
    try {
      const next = await classicApi.resolveChoice(props.recordingId, choice, payload);
      props.onUpdated(next);
    } catch {
      toast.error(ct('app.actionFailed'));
    } finally {
      setBusyChoice(null);
    }
  };

  return (
    <SurfaceCard tone="raised" gap="md" data-testid="q2-resolution-panel">
      <Cluster gap="sm" justify="between">
        <h3 class={styles.title}>{ct('q2.panelTitle')}</h3>
        <Show when={developerTracesEnabled()}>
          <Button
            variant="ghost"
            size="sm"
            onClick={() => openTraceInspector({ workId: props.resolution.work_id, recordingId: props.recordingId })}
          >
            {ct('app.tracesButton')}
          </Button>
        </Show>
      </Cluster>

      <Notice tone={statusNotice().tone} data-testid="q2-status-notice">
        {statusNotice().text}
      </Notice>

      <Show when={(props.resolution.candidates || []).length > 0}>
        <Stack gap="xs">
          <strong class={styles.candidateTitle}>{ct('q2.choice4PickTitle')}</strong>
          <For each={props.resolution.candidates || []}>
            {(cand: ClassicWholeWorkCandidate) => (
              <SurfaceCard tone="base" compact>
                <Cluster gap="sm" justify="between">
                  <Stack gap="2xs">
                    <span class={styles.candidateTitle}>{cand.title || cand.video_id}</span>
                    <span class={styles.caption}>
                      {[cand.channel, cand.duration != null ? formatDuration(cand.duration) : undefined].filter(Boolean).join(' · ')}
                    </span>
                  </Stack>
                  <Button
                    size="sm"
                    variant="primary"
                    disabled={busyChoice() !== null}
                    onClick={() => void applyChoice('whole_work_video', { video_id: cand.video_id })}
                  >
                    {ct('q2.applyChoice')}
                  </Button>
                </Cluster>
              </SurfaceCard>
            )}
          </For>
        </Stack>
      </Show>

      <Show when={(props.resolution.choices || []).length > 0}>
        <Stack gap="sm">
          <For each={props.resolution.choices || []}>
            {(choice) => (
              <SurfaceCard
                tone="base"
                compact
                gap="xs"
                muted={!choice.available}
                data-testid={`q2-choice-${choice.id}`}
              >
                <Cluster gap="sm" justify="between">
                  <span class={styles.choiceTitle}>{ct(choiceHeadingKey(choice.id))}</span>

                  <Show when={choice.id === 'missing_movements_only' && choice.available}>
                    <Button
                      size="sm"
                      variant="secondary"
                      disabled={busyChoice() !== null}
                      onClick={() => void applyChoice('missing_movements_only')}
                    >
                      {ct('q2.applyChoice')}
                    </Button>
                  </Show>

                  <Show when={choice.id === 'whole_work_video' && choice.available}>
                    <Button
                      size="sm"
                      variant="secondary"
                      disabled={busyChoice() !== null}
                      onClick={() => void applyChoice('whole_work_video')}
                    >
                      {ct('q2.applyChoice')}
                    </Button>
                  </Show>

                  <Show when={choice.id === 'movement_by_movement' && choice.available}>
                    <Button
                      size="sm"
                      variant="secondary"
                      disabled={busyChoice() !== null}
                      onClick={() => void applyChoice('movement_by_movement')}
                    >
                      {ct('q2.applyChoice')}
                    </Button>
                  </Show>

                  <Show when={choice.id === 'unavailable' && choice.available}>
                    <Button
                      size="sm"
                      variant="ghost"
                      disabled={busyChoice() !== null}
                      onClick={() => void applyChoice('unavailable')}
                    >
                      {ct('q2.applyChoice')}
                    </Button>
                  </Show>
                </Cluster>

                <Show when={choice.id === 'missing_movements_only' && choice.matched_count != null}>
                  <span class={styles.caption}>
                    {ct('q2.choice2Hint', { count: choice.matched_count ?? 0 })}
                  </span>
                </Show>

                <Show when={choice.id === 'whole_work_video'}>
                  <span class={styles.warning}>
                    {choice.warning || ct('q2.choice4Warning')}
                  </span>
                </Show>

                <Show when={choice.id === 'movement_by_movement'}>
                  <span class={styles.warning}>
                    {choice.warning || ct('q2.choice5Warning')}
                  </span>
                </Show>

                <Show when={choice.id === 'alternate_release'}>
                  <Show
                    when={(choice.releases || []).length > 0}
                    fallback={<span class={styles.empty}>{ct('q2.choice1Empty')}</span>}
                  >
                    <Cluster gap="xs">
                      <For each={choice.releases || []}>
                        {(rel) => (
                          <Button
                            size="sm"
                            variant="secondary"
                            disabled={busyChoice() !== null || Boolean(rel.already_tried)}
                            onClick={() => void applyChoice('alternate_release', { release_id: rel.id })}
                          >
                            {rel.title || rel.id}
                            <Show when={rel.already_tried}>
                              {' · '}
                              <Tag tone="neutral">{ct('q2.alreadyTried')}</Tag>
                            </Show>
                          </Button>
                        )}
                      </For>
                    </Cluster>
                  </Show>
                </Show>

                <Show when={choice.id === 'other_interpretations' && (choice.interpretations || []).length > 0}>
                  <Cluster gap="xs">
                    <For each={choice.interpretations || []}>
                      {(interp) => (
                        <Button
                          size="sm"
                          variant="secondary"
                          disabled={busyChoice() !== null}
                          onClick={() => props.onSelectInterpretation?.(interp.recording_id)}
                        >
                          {interp.performers_summary || interp.recording_id}
                          <Show when={interp.year}> ({interp.year})</Show>
                        </Button>
                      )}
                    </For>
                  </Cluster>
                </Show>
              </SurfaceCard>
            )}
          </For>
        </Stack>
      </Show>
    </SurfaceCard>
  );
}
