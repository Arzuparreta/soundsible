import { Control } from '../design/Control';
import { For, Show, type JSX } from 'solid-js';
import { openOverlay } from '../lib/overlay';
import { createResponsiveTap } from '../lib/responsiveTap';
import styles from './ActionMenu.module.css';

export interface MenuAction {
  icon?: JSX.Element;
  label: string;
  danger?: boolean;
  disabled?: boolean;
  selected?: boolean;
  /** When set, this item is one choice in a mutually exclusive group. */
  checked?: boolean;
  onSelect: () => void;
}

/** A labelled group of actions, rendered under its own heading. Lets one menu
 * hold several independent choices (e.g. sort order and a display filter)
 * without them reading as a single list. */
export interface ActionMenuSection {
  label: string;
  actions: MenuAction[];
}

export interface ActionMenuOptions {
  title?: string;
  ariaLabel?: string;
  subtitle?: string;
  /** Flat action list. Ignored when `sections` is set. */
  actions?: MenuAction[];
  sections?: ActionMenuSection[];
}

function ActionButton(props: { action: MenuAction; close: (afterClose?: () => void) => void; deferSelection?: boolean; menu?: boolean }) {
  const tap = createResponsiveTap({
    disabled: () => Boolean(props.action.disabled),
    onTap: () => {
      if (props.deferSelection) props.close(props.action.onSelect);
      else { props.close(); props.action.onSelect(); }
    },
  });
  return (
    <Control
      type="button"
      role={props.menu ? (props.action.checked === undefined ? 'menuitem' : 'menuitemradio') : undefined}
      tabindex={props.menu ? -1 : undefined}
      class={styles.item}
      classList={{ [styles.danger]: props.action.danger }}
      disabled={props.action.disabled}
      aria-current={props.action.selected ? 'true' : undefined}
      aria-checked={props.menu ? props.action.checked : undefined}
      aria-pressed={props.menu ? undefined : props.action.checked}
      data-pressable
      {...tap}
    >
      <Show when={props.action.icon}>
        <span class={styles.icon}>{props.action.icon}</span>
      </Show>
      <span class={styles.label}>{props.action.label}</span>
      <Show when={props.action.checked || props.action.selected}><span aria-hidden="true">✓</span></Show>
    </Control>
  );
}

/** The menu body (header + action buttons). Shared by the bottom-sheet
 * (`openActionMenu`) and the cursor-anchored popover (`openContextMenu`). */
/** `menu` gives the actions menu-item semantics: the popover is a `role="menu"`
 * that moves focus with the arrow keys, while the sheet is a dialog of buttons. */
export function ActionMenuList(props: { opts: ActionMenuOptions; close: (afterClose?: () => void) => void; deferSelection?: boolean; menu?: boolean }) {
  return (
    <div class={styles.menu}>
      <Show when={props.opts.title}>
        <header class={styles.head} aria-hidden={props.menu || undefined}>
          <span class={styles.title}>{props.opts.title}</span>
          <Show when={props.opts.subtitle}>
            <span class={styles.sub}>{props.opts.subtitle}</span>
          </Show>
        </header>
      </Show>
      <Show
        when={props.opts.sections}
        fallback={
          <For each={props.opts.actions}>{(a) => <ActionButton action={a} close={props.close} deferSelection={props.deferSelection} menu={props.menu} />}</For>
        }
      >
        <For each={props.opts.sections}>
          {(section) => (
            <div class={styles.section} role={props.menu ? 'group' : undefined} aria-label={props.menu ? section.label : undefined}>
              <span class={styles.sectionLabel}>{section.label}</span>
              <For each={section.actions}>{(a) => <ActionButton action={a} close={props.close} deferSelection={props.deferSelection} menu={props.menu} />}</For>
            </div>
          )}
        </For>
      </Show>
    </div>
  );
}

/**
 * Action sheet. Renders through `openOverlay`, so it is a bottom sheet on mobile
 * and a centered popover on desktop (overlay.module.css handles placement).
 * For a cursor-anchored context menu use `openContextMenu` (lib/contextMenu).
 */
export function openActionMenu(opts: ActionMenuOptions, history = false): void {
  openOverlay((close) => <ActionMenuList opts={opts} close={close} deferSelection={history} />, { ariaLabel: opts.ariaLabel ?? opts.title, history, closeOnNavigation: true });
}
