import type { JSX } from 'solid-js';
import styles from './DownloadRing.module.css';

export interface DownloadRingProps {
  /** How much has arrived, from 0 to 1 (`downloadFraction` for a queue
   * row). Null or absent: the ring only says "working on it". */
  progress?: number | null;
  /** Diameter in px. Defaults to 20. */
  size?: number;
  /** Screen-reader label. Omit where the text beside the ring already says it. */
  label?: string;
  class?: string;
}

/**
 * A download in progress, wherever a song shows one. The arc fills with the
 * percent the engine reports; while it reports none (queued, a source of
 * unknown size, a match still being arranged) a quarter arc turns instead.
 *
 * Callers pass `downloadFraction(row)` straight into the prop, so a progress
 * frame redraws this ring and nothing else in the row around it.
 */
export function DownloadRing(props: DownloadRingProps) {
  const fraction = () => props.progress ?? null;
  const style = (): JSX.CSSProperties | undefined =>
    props.size ? ({ '--size': `${props.size}px` } as JSX.CSSProperties) : undefined;
  return (
    <span
      class={props.class ? `${styles.ring} ${props.class}` : styles.ring}
      data-indeterminate={fraction() == null ? '' : undefined}
      style={style()}
      role={props.label ? 'progressbar' : undefined}
      aria-label={props.label}
      aria-valuemin={props.label && fraction() != null ? 0 : undefined}
      aria-valuemax={props.label && fraction() != null ? 100 : undefined}
      aria-valuenow={props.label && fraction() != null ? Math.round(fraction()! * 100) : undefined}
      aria-hidden={props.label ? undefined : true}
    >
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <circle class={styles.track} cx="12" cy="12" r="9.5" />
        <circle class={styles.arc} cx="12" cy="12" r="9.5" pathLength="100"
          stroke-dashoffset={100 - (fraction() ?? 0.25) * 100} />
      </svg>
    </span>
  );
}
