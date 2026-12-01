import { For, Show, splitProps, type JSX } from 'solid-js';
import { CheckIcon } from '../components/icons';
import { Control } from './Control';
import styles from './ChipGroup.module.css';

export interface ChipOption<T extends string> {
  value: T;
  label: string;
  /** A count the chip carries after its label, e.g. songs in the library. */
  count?: number;
}

/**
 * One choice among a few views of the same content, e.g. the result kinds of
 * a search. The chips are pressed buttons, not tabs: they slice what the page
 * already holds. The chosen one is filled, a change of shape as well as of
 * colour.
 */
export function ChipGroup<T extends string>(props: {
  label: string;
  options: readonly ChipOption<T>[];
  value: T;
  onChange: (value: T) => void;
  class?: string;
}) {
  return (
    <div class={[styles.group, props.class].filter(Boolean).join(' ')} role="group" aria-label={props.label}>
      <For each={props.options}>{option => (
        <Chip pressed={props.value === option.value} count={option.count} onClick={() => props.onChange(option.value)}>
          {option.label}
        </Chip>
      )}</For>
    </div>
  );
}

/** A single chip: one of a group, or a filter of its own that toggles — a
 * show's downloaded episodes, the songs of an artist you own. */
export function Chip(props: JSX.ButtonHTMLAttributes<HTMLButtonElement> & { pressed: boolean; count?: number }) {
  const [local, rest] = splitProps(props, ['pressed', 'count', 'class', 'children']);
  return <Control {...rest} class={[styles.chip, local.class].filter(Boolean).join(' ')} aria-pressed={local.pressed} data-chip>
    <Show when={local.pressed}><span class={styles.check} aria-hidden="true"><CheckIcon size={14} /></span></Show>
    {local.children}
    {/* A space for the accessible name; flex layout draws none. */}
    <Show when={local.count != null}>{' '}<span class={styles.count}>{local.count}</span></Show>
  </Control>;
}
