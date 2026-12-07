import { createSignal, For, onMount, Show } from 'solid-js';
import Button from '../design/Button';
import { Notice } from '../design/Notice';
import { Tag } from '../design/Tag';
import { copyText } from '../lib/clipboard';
import { openOverlay } from '../lib/overlay';
import { toast } from '../lib/toast';
import { EmptyState } from '../shell/EmptyState';
import { classicApi } from './api';
import { ct } from './i18n';
import type { ClassicTrace } from './types';

function TraceInspectorModal(props: {
  workId?: string;
  recordingId?: string;
  onClose: () => void;
}) {
  const [traces, setTraces] = createSignal<ClassicTrace[]>([]);
  const [loading, setLoading] = createSignal(true);
  const [error, setError] = createSignal(false);

  const load = async () => {
    setLoading(true);
    setError(false);
    try {
      const res = await classicApi.traces({
        workId: props.workId,
        recordingId: props.recordingId,
        limit: 50,
      });
      setTraces(res.traces || []);
    } catch {
      setError(true);
    } finally {
      setLoading(false);
    }
  };

  onMount(() => void load());

  const handleCopy = async () => {
    const ok = await copyText(JSON.stringify(traces(), null, 2));
    if (ok) toast.success(ct('traces.copied'));
  };

  return (
    <div
      data-testid="classic-trace-inspector"
      style={{
        display: 'flex',
        'flex-direction': 'column',
        gap: 'var(--space-md)',
        padding: 'var(--space-lg)',
        background: 'var(--bg-elevated)',
        'border-radius': 'var(--radius-lg)',
        border: '1px solid var(--hairline)',
        'max-height': '80vh',
        overflow: 'auto',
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
        <div>
          <h2 style={{ margin: 0, 'font-size': 'var(--text-h2)' }}>{ct('traces.title')}</h2>
          <p style={{ margin: 'var(--space-2xs) 0 0', color: 'var(--ink-secondary)', 'font-size': 'var(--text-label)' }}>
            {ct('traces.subtitle')}
          </p>
        </div>
        <div style={{ display: 'flex', gap: 'var(--space-xs)', 'flex-wrap': 'wrap' }}>
          <Button variant="secondary" size="sm" onClick={() => void load()}>
            {ct('traces.refresh')}
          </Button>
          <Button variant="secondary" size="sm" onClick={() => void handleCopy()} disabled={traces().length === 0}>
            {ct('traces.copyJson')}
          </Button>
          <Button variant="ghost" size="sm" onClick={props.onClose}>
            {ct('traces.close')}
          </Button>
        </div>
      </div>

      <Show when={error()}>
        <Notice tone="danger">{ct('app.errorLoad')}</Notice>
      </Show>

      <Show
        when={!loading() && traces().length > 0}
        fallback={
          <EmptyState compact>
            {loading() ? ct('app.loading') : ct('traces.empty')}
          </EmptyState>
        }
      >
        <div style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-sm)' }}>
          <For each={traces()}>
            {(trace) => (
              <div
                style={{
                  display: 'flex',
                  'flex-direction': 'column',
                  gap: 'var(--space-xs)',
                  padding: 'var(--space-md)',
                  background: 'var(--bg-raised)',
                  border: '1px solid var(--hairline)',
                  'border-radius': 'var(--radius-md)',
                }}
              >
                <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-xs)', 'align-items': 'center' }}>
                  <Tag tone={trace.outcome === 'playable' ? 'success' : 'warning'}>{trace.outcome}</Tag>
                  <Tag tone="accent">{trace.kind}</Tag>
                  <span style={{ 'font-family': 'var(--font-mono)', 'font-size': 'var(--text-caption)', color: 'var(--ink-tertiary)' }}>
                    {trace.trace_id}
                  </span>
                </div>
                <Show when={trace.reason}>
                  <div style={{ 'font-size': 'var(--text-label)', color: 'var(--ink-primary)' }}>
                    {trace.reason}
                  </div>
                </Show>
                <Show when={(trace.sources_tried || []).length > 0}>
                  <div style={{ 'font-size': 'var(--text-caption)', color: 'var(--ink-secondary)' }}>
                    <strong>{ct('traces.sources')}:</strong> {(trace.sources_tried || []).join(', ')}
                  </div>
                </Show>
                <Show when={(trace.candidates || []).length > 0}>
                  <div style={{ 'font-size': 'var(--text-caption)', color: 'var(--ink-secondary)' }}>
                    <strong>{ct('traces.candidates')}:</strong>{' '}
                    <span style={{ 'font-family': 'var(--font-mono)' }}>
                      {JSON.stringify(trace.candidates)}
                    </span>
                  </div>
                </Show>
                <Show when={trace.choice_taken}>
                  <div style={{ 'font-size': 'var(--text-caption)', color: 'var(--ink-secondary)' }}>
                    <strong>{ct('traces.choiceTaken')}:</strong>{' '}
                    <span style={{ 'font-family': 'var(--font-mono)' }}>
                      {JSON.stringify(trace.choice_taken)}
                    </span>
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

export function openTraceInspector(opts: { workId?: string; recordingId?: string } = {}): () => void {
  const close = openOverlay(
    (handleClose) => (
      <TraceInspectorModal
        workId={opts.workId}
        recordingId={opts.recordingId}
        onClose={handleClose}
      />
    ),
    {
      ariaLabel: ct('traces.title'),
      variant: 'window',
      dismissable: true,
    },
  );
  return close;
}
