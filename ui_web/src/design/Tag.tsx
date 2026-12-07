import { type ParentProps } from 'solid-js';
import styles from './Tag.module.css';

export type TagTone = 'neutral' | 'accent' | 'info' | 'success' | 'warning' | 'danger';

/** Compact read-only classification or provenance pill for metadata rows. */
export function Tag(props: ParentProps<{
  tone?: TagTone;
  title?: string;
  class?: string;
  'data-testid'?: string;
}>) {
  return (
    <span
      class={[styles.tag, props.class].filter(Boolean).join(' ')}
      data-tone={props.tone ?? 'neutral'}
      title={props.title}
      data-testid={props['data-testid']}
    >
      {props.children}
    </span>
  );
}
