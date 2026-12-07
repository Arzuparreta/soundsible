import { Show, type JSX } from 'solid-js';
import Button from '../design/Button';
import { t } from '../lib/i18n';
import styles from './EmptyState.module.css';

/** Quiet, reusable empty/error well. It gives standalone copy a deliberate
 * visual home without turning sparse app states into explanatory dashboards. */
export function EmptyState(props: {
  children: JSX.Element;
  compact?: boolean;
  tone?: 'neutral' | 'danger';
}) {
  return (
    <div
      classList={{
        [styles.state]: true,
        [styles.compact]: props.compact,
        [styles.danger]: props.tone === 'danger',
      }}
      role="status"
    >
      <span class={styles.glyph} aria-hidden="true">
        <i />
        <i />
        <i />
      </span>
      <div class={styles.copy}>{props.children}</div>
    </div>
  );
}

/** What a page or a section says when its content could not be loaded, with
 * the one command that helps: try again. Every product uses this one, so a
 * failure reads and behaves the same everywhere. */
export function LoadFailed(props: { onRetry?: () => void; compact?: boolean }) {
  return (
    <EmptyState tone="danger" compact={props.compact}>
      {t('common.loadFailed')}
      <Show when={props.onRetry}>
        <Button class={styles.retry} variant="secondary" size="sm" onClick={() => props.onRetry?.()}>{t('common.retry')}</Button>
      </Show>
    </EmptyState>
  );
}
