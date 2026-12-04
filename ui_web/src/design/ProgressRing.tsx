import styles from './ProgressRing.module.css';

interface ProgressRingProps {
  /** A fraction from 0 to 1. Omit it while the amount of work is unknown. */
  progress?: number | null;
  /** Diameter in pixels or a CSS length. */
  size?: number | string;
  tone?: 'download' | 'on-accent';
  /** Omit where the surrounding control or text already names the activity. */
  label?: string;
  class?: string;
}

/** One ring for waiting and measured progress. CSS owns all motion. */
export function ProgressRing(props: ProgressRingProps) {
  const size = () => typeof props.size === 'number' ? `${props.size}px` : props.size;
  const percent = () => props.progress == null ? undefined : Math.round(props.progress * 100);
  return (
    <span
      class={props.class ? `${styles.ring} ${props.class}` : styles.ring}
      data-tone={props.tone}
      data-indeterminate={props.progress == null ? '' : undefined}
      style={{ '--ring-size': size(), '--ring-progress': props.progress ?? undefined }}
      role={props.label ? (props.progress === undefined ? 'status' : 'progressbar') : undefined}
      aria-label={props.label}
      aria-valuenow={props.label ? percent() : undefined}
      aria-hidden={props.label ? undefined : true}
    />
  );
}
