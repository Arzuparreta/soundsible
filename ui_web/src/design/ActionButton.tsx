import { Show, splitProps, type JSX } from 'solid-js';
import { ProgressRing } from './ProgressRing';
import { Control } from './Control';
import styles from './ActionButton.module.css';

type ButtonAttributes = Omit<JSX.ButtonHTMLAttributes<HTMLButtonElement>, 'children'>;

/**
 * The commands of a page's own subject: Play, Start radio, Follow. They sit
 * together in one `ActionBar`. The worded label folds into the accessible name
 * when the bar is too narrow for it: the secondary commands first, the
 * primary one last.
 */
export function ActionButton(props: ButtonAttributes & {
  label: string;
  icon: JSX.Element;
  tone?: 'primary' | 'secondary';
  busy?: boolean;
}) {
  const [local, rest] = splitProps(props, ['label', 'icon', 'tone', 'busy', 'class']);
  return (
    <Control {...rest} class={[styles.action, styles[local.tone ?? 'secondary'], local.class].filter(Boolean).join(' ')}
      aria-label={local.label} title={local.label} aria-busy={local.busy || undefined}>
      <span class={styles.glyph} aria-hidden="true">
        <Show when={!local.busy} fallback={<ProgressRing size={18} />}>{local.icon}</Show>
      </span>
      <span class={styles.label}>{local.label}</span>
    </Control>
  );
}

/** A round, icon-only command of the same bar: bookmark, options. */
export function IconAction(props: ButtonAttributes & { label: string; children: JSX.Element }) {
  const [local, rest] = splitProps(props, ['label', 'class', 'children']);
  return (
    <Control {...rest} class={[styles.icon, local.class].filter(Boolean).join(' ')} aria-label={local.label} title={local.label}>
      {local.children}
    </Control>
  );
}

/** One row of a subject's commands. Its own width decides which labels fit,
 * so it takes the width of its column rather than of its contents. */
export function ActionBar(props: JSX.HTMLAttributes<HTMLDivElement>) {
  const [local, rest] = splitProps(props, ['class']);
  return <div {...rest} class={[styles.bar, local.class].filter(Boolean).join(' ')} />;
}
