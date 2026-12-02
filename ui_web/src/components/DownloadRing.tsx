import type { JSX } from 'solid-js';
import styles from './DownloadRing.module.css';

export interface DownloadRingProps {
  /** How much has arrived, from 0 to 1 (`downloadFraction` for a queue
   * row). Null or absent: the ring only says "working on it". */
  progress?: number | null;
  /** Diameter in px, or a CSS length to match a control (`var(--control-h)`). Defaults to 20px. */
  size?: number | string;
  /** Screen-reader label. Omit where the text beside the ring already says it. */
  label?: string;
  /** Cover the positioned artwork it sits in with a scrim and centre the
   * ring on it, the way a row shows its song downloading. */
  overlay?: boolean;
  class?: string;
}

/**
 * A download in progress, wherever one is shown: a song, an episode, an
 * album or artist, the downloads page, an import, an offline copy. The
 * arc fills with the percent the engine reports; while it reports none (queued, a source of
 * unknown size, a match still being arranged) a quarter arc turns instead.
 *
 * One element: a conic fill masked to a ring of fixed width, so the line is
 * the same 2px at a row's 17px and around a 44px control. Callers pass
 * `downloadFraction(row)` straight into the prop, so a progress frame changes
 * one custom property on this element and nothing else in the row.
 */
export function DownloadRing(props: DownloadRingProps) {
  const fraction = () => props.progress ?? null;
  const style = (): JSX.CSSProperties => ({
    '--progress': String(fraction() ?? 0.25),
    ...(props.size ? { '--size': typeof props.size === 'number' ? `${props.size}px` : props.size } : {}),
  } as JSX.CSSProperties);
  const ring = () => (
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
    />
  );
  return props.overlay ? <span class={styles.overlay}>{ring()}</span> : ring();
}
