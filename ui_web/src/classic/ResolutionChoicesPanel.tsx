import { createMemo, createSignal, For, Show } from 'solid-js';
import Button from '../design/Button';
import { Notice } from '../design/Notice';
import { Tag } from '../design/Tag';
import { toast } from '../lib/toast';
import { classicApi, developerTracesEnabled } from './api';
import { ct } from './i18n';
import { formatTime } from './playback';
import { openTraceInspector } from './TraceInspector';
import type { ClassicQ2Choice, ClassicResolution, ClassicWholeWorkCandidate } from './types';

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
      toast.error(ct('app.errorLoad'));
    } finally {
      setBusyChoice(null);
    }
  };

  return (
    <div
      data-testid="q2-resolution-panel"
      style={{
        display: 'flex',
        'flex-direction': 'column',
        gap: 'var(--space-md)',
        padding: 'var(--space-md)',
        background: 'var(--bg-raised)',
        border: '1px solid var(--hairline)',
        'border-radius': 'var(--radius-md)',
      }}
    >
      <div
        style={{
          display: 'flex',
          'flex-wrap': 'wrap',
          'align-items': 'center',
          'justify-content': 'space-between',
          gap: 'var(--space-sm)',
        }}
      >
        <h3 style={{ margin: 0, 'font-size': 'var(--text-title)', 'font-weight': 'var(--fw-semibold)' }}>
          {ct('q2.panelTitle')}
        </h3>
        <Show when={developerTracesEnabled()}>
          <Button
            variant="ghost"
            size="sm"
            onClick={() => openTraceInspector({ workId: props.resolution.work_id, recordingId: props.recordingId })}
          >
            {ct('app.tracesButton')}
          </Button>
        </Show>
      </div>

      <Notice tone={statusNotice().tone} data-testid="q2-status-notice">
        {statusNotice().text}
      </Notice>

      <Show when={(props.resolution.candidates || []).length > 0}>
        <div style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-xs)' }}>
          <strong style={{ 'font-size': 'var(--text-label)' }}>{ct('q2.choice4PickTitle')}</strong>
          <For each={props.resolution.candidates || []}>
            {(cand: ClassicWholeWorkCandidate) => (
              <div
                style={{
                  display: 'flex',
                  'flex-wrap': 'wrap',
                  'align-items': 'center',
                  'justify-content': 'space-between',
                  gap: 'var(--space-sm)',
                  padding: 'var(--space-sm) var(--space-md)',
                  background: 'var(--bg-base)',
                  border: '1px solid var(--hairline)',
                  'border-radius': 'var(--radius-sm)',
                }}
              >
                <div style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-2xs)', 'min-width': 0 }}>
                  <span style={{ 'font-size': 'var(--text-label)', 'font-weight': 'var(--fw-medium)' }}>
                    {cand.title || cand.video_id}
                  </span>
                  <span style={{ 'font-size': 'var(--text-caption)', color: 'var(--ink-secondary)' }}>
                    {[cand.channel, cand.duration != null ? formatTime(cand.duration) : undefined].filter(Boolean).join(' · ')}
                  </span>
                </div>
                <Button
                  size="sm"
                  variant="primary"
                  disabled={busyChoice() !== null}
                  onClick={() => void applyChoice('whole_work_video', { video_id: cand.video_id })}
                >
                  {ct('q2.applyChoice')}
                </Button>
              </div>
            )}
          </For>
        </div>
      </Show>

      <Show when={(props.resolution.choices || []).length > 0}>
        <div style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-sm)' }}>
          <For each={props.resolution.choices || []}>
            {(choice) => (
              <div
                data-testid={`q2-choice-${choice.id}`}
                style={{
                  display: 'flex',
                  'flex-direction': 'column',
                  gap: 'var(--space-xs)',
                  padding: 'var(--space-sm) var(--space-md)',
                  background: 'var(--bg-base)',
                  border: '1px solid var(--hairline)',
                  'border-radius': 'var(--radius-sm)',
                  opacity: choice.available ? 1 : 0.65,
                }}
              >
                <div style={{ display: 'flex', 'flex-wrap': 'wrap', 'align-items': 'center', 'justify-content': 'space-between', gap: 'var(--space-sm)' }}>
                  <span style={{ 'font-size': 'var(--text-label)', 'font-weight': 'var(--fw-semibold)' }}>
                    {ct(choiceHeadingKey(choice.id))}
                  </span>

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
                </div>

                <Show when={choice.id === 'missing_movements_only' && choice.matched_count != null}>
                  <span style={{ 'font-size': 'var(--text-caption)', color: 'var(--ink-secondary)' }}>
                    {ct('q2.choice2Hint', { count: choice.matched_count ?? 0 })}
                  </span>
                </Show>

                <Show when={choice.id === 'whole_work_video'}>
                  <span style={{ 'font-size': 'var(--text-caption)', color: 'var(--warning)' }}>
                    {choice.warning || ct('q2.choice4Warning')}
                  </span>
                </Show>

                <Show when={choice.id === 'movement_by_movement'}>
                  <span style={{ 'font-size': 'var(--text-caption)', color: 'var(--warning)' }}>
                    {choice.warning || ct('q2.choice5Warning')}
                  </span>
                </Show>

                <Show when={choice.id === 'alternate_release'}>
                  <Show
                    when={(choice.releases || []).length > 0}
                    fallback={
                      <span style={{ 'font-size': 'var(--text-caption)', color: 'var(--ink-tertiary)' }}>
                        {ct('q2.choice1Empty')}
                      </span>
                    }
                  >
                    <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-xs)' }}>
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
                    </div>
                  </Show>
                </Show>

                <Show when={choice.id === 'other_interpretations' && (choice.interpretations || []).length > 0}>
                  <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-xs)' }}>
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
                  </div>
                </Show>
              </div>
            )}
          </For>
        </div>
      </Show>
    </div>
  );
}
