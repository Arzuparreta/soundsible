import { createSignal, For, onMount, Show } from 'solid-js';
import Button from '../design/Button';
import { Notice } from '../design/Notice';
import { Cluster, Stack, SurfaceCard } from '../design/Stack';
import { Tag } from '../design/Tag';
import { copyText } from '../lib/clipboard';
import { openOverlay } from '../lib/overlay';
import { toast } from '../lib/toast';
import { EmptyState } from '../shell/EmptyState';
import { classicApi } from './api';
import { t } from '../lib/i18n';
import { ct } from './i18n';
import styles from './TraceInspector.module.css';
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
    <SurfaceCard
      tone="elevated"
      gap="md"
      class={styles.dialog}
      data-testid="classic-trace-inspector"
    >
      <Cluster gap="sm" justify="between">
        <div>
          <h2 class={styles.heading}>{ct('traces.title')}</h2>
          <p class={styles.subtitle}>{ct('traces.subtitle')}</p>
        </div>
        <Cluster gap="xs">
          <Button variant="secondary" size="sm" onClick={() => void load()}>
            {ct('traces.refresh')}
          </Button>
          <Button variant="secondary" size="sm" onClick={() => void handleCopy()} disabled={traces().length === 0}>
            {ct('traces.copyJson')}
          </Button>
          <Button variant="ghost" size="sm" onClick={props.onClose}>
            {ct('traces.close')}
          </Button>
        </Cluster>
      </Cluster>

      <Show when={error()}>
        <Notice tone="danger">{t('common.loadFailed')}</Notice>
      </Show>

      <Show
        when={!loading() && traces().length > 0}
        fallback={
          <EmptyState compact>
            {loading() ? t('common.loading') : ct('traces.empty')}
          </EmptyState>
        }
      >
        <Stack gap="sm">
          <For each={traces()}>
            {(trace) => (
              <SurfaceCard tone="raised" gap="xs">
                <Cluster gap="xs">
                  <Tag tone={trace.outcome === 'playable' ? 'success' : 'warning'}>{trace.outcome}</Tag>
                  <Tag tone="accent">{trace.kind}</Tag>
                  <span class={styles.mono}>{trace.trace_id}</span>
                </Cluster>
                <Show when={trace.reason}>
                  <div class={styles.reason}>{trace.reason}</div>
                </Show>
                <Show when={(trace.sources_tried || []).length > 0}>
                  <div class={styles.detail}>
                    <strong>{ct('traces.sources')}:</strong> {(trace.sources_tried || []).join(', ')}
                  </div>
                </Show>
                <Show when={(trace.candidates || []).length > 0}>
                  <div class={styles.detail}>
                    <strong>{ct('traces.candidates')}:</strong>{' '}
                    <span class={styles.mono}>{JSON.stringify(trace.candidates)}</span>
                  </div>
                </Show>
                <Show when={trace.choice_taken}>
                  <div class={styles.detail}>
                    <strong>{ct('traces.choiceTaken')}:</strong>{' '}
                    <span class={styles.mono}>{JSON.stringify(trace.choice_taken)}</span>
                  </div>
                </Show>
              </SurfaceCard>
            )}
          </For>
        </Stack>
      </Show>
    </SurfaceCard>
  );
}

export function openTraceInspector(opts: { workId?: string; recordingId?: string } = {}): () => void {
  return openOverlay(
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
}
