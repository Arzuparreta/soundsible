import { Show, type JSX } from 'solid-js';
import styles from './PageToolbar.module.css';

/** Search takes the available space. Metadata and commands keep their reading order
 * and can wrap on narrow panes, including a window with the player docked.
 * Filters of the search stand right after the field and wrap under it as a
 * whole when the pane has no room beside it. */
export function PageToolbar(props: {
  field?: JSX.Element;
  /** Choices that narrow what the field found, e.g. a ChipGroup. */
  filters?: JSX.Element;
  /** `measure` keeps the field to a readable width so its filters sit beside it. */
  fieldWidth?: 'fill' | 'measure';
  meta?: JSX.Element;
  actions?: JSX.Element;
  /** The parent section already supplies the page gutter. */
  contained?: boolean;
}) {
  return <header class={styles.toolbar} data-page-toolbar data-contained={props.contained ? '' : undefined}>
    <Show when={props.field}>{field => <div class={styles.field} data-measure={props.fieldWidth === 'measure' ? '' : undefined}>{field()}</div>}</Show>
    <Show when={props.filters}>{filters => <div class={styles.filters}>{filters()}</div>}</Show>
    <Show when={props.meta}>{meta => <span class={styles.meta}>{meta()}</span>}</Show>
    <Show when={props.actions}>{actions => <div class={styles.actions}>{actions()}</div>}</Show>
  </header>;
}
