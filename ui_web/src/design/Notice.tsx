import { Show, type ParentProps } from 'solid-js';
import styles from './Notice.module.css';

export type NoticeTone = 'neutral' | 'info' | 'success' | 'warning' | 'danger';

/**
 * Status or provenance callout sharing the design system's raised surface
 * and semantic status tokens across themes.
 */
export function Notice(props: ParentProps<{
  tone?: NoticeTone;
  title?: string;
  role?: 'status' | 'alert' | 'note';
  class?: string;
  'data-testid'?: string;
}>) {
  const tone = () => props.tone ?? 'neutral';
  const role = () => props.role ?? (tone() === 'warning' || tone() === 'danger' ? 'alert' : 'note');
  return (
    <div
      class={[styles.notice, props.class].filter(Boolean).join(' ')}
      data-tone={tone()}
      role={role()}
      data-testid={props['data-testid']}
    >
      <Show when={props.title}>
        <strong class={styles.title}>{props.title}</strong>
      </Show>
      <div class={styles.body}>{props.children}</div>
    </div>
  );
}
