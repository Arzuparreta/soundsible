import { createSignal, onCleanup, type Accessor, type JSX } from 'solid-js';

export interface SearchFieldProps {
  value: string;
  placeholder: string;
  ariaLabel?: string;
  clearLabel?: string;
  global?: boolean;
  /** Extra class on the field's box, e.g. to set the --search-field-* colours. */
  class?: string;
  /** Replaces the magnifier, e.g. with a button that changes the search scope. */
  leading?: JSX.Element;
  inputRef?: (element: HTMLInputElement) => void;
  onInput: (value: string) => void;
  onFocus?: JSX.EventHandler<HTMLInputElement, FocusEvent>;
  onBlur?: JSX.EventHandler<HTMLInputElement, FocusEvent>;
  onKeyDown?: JSX.EventHandler<HTMLInputElement, KeyboardEvent>;
}

export interface SearchViewport {
  scope: (field: HTMLElement) => HTMLElement | null | undefined;
  scroller: (field: HTMLElement, target?: Element) => HTMLElement | null | undefined;
  /** Inline native sections lease the gesture only for touches in that section. */
  containsTouch?: (field: HTMLElement, target: Node) => boolean;
  contained?: boolean;
}

export interface SearchRevealState {
  field: Accessor<SearchFieldProps>;
  action: () => AppBarAction;
  attachInput: (element: HTMLInputElement) => void;
  reset: () => void;
  setOpened: (opened: boolean) => void;
  open: () => void;
  expanded: () => boolean;
  desktopField: () => JSX.Element;
  mobileField: (viewport: SearchViewport) => JSX.Element;
}

/**
 * One page command. The touch top bar draws it as an icon in its trailing
 * slot; the desktop toolbar draws the same definition with its label
 * (PageCommands in PageCommands.tsx).
 *
 * Commands are described, not drawn: the bar decides their size, spacing,
 * colour and feedback, so every page's buttons are the same buttons.
 */
export interface AppBarAction {
  label: string;
  icon: () => JSX.Element;
  onSelect: (event: MouseEvent) => void;
  disabled?: boolean;
  busy?: boolean;
  pressed?: boolean;
  expanded?: boolean;
  /** Current value shown as the desktop command label, e.g. the sort order. */
  desktopLabel?: string;
  /** A destructive command: red text, or a red fill when `prominent`. */
  tone?: 'danger';
  /** Set when the command opens a menu or a sheet rather than acting. */
  opensDialog?: boolean;
  /**
   * The page's one primary command, spelled out as an accent pill instead of
   * an icon. At most one per page — two pills in a bar is a toolbar.
   */
  prominent?: boolean;
}

/**
 * What a page puts in the top bar. Every field is read reactively, so a page
 * describes its bar once and the bar follows the page's own state.
 */
export interface AppBarConfig {
  title: () => string;
  /** Routine pages get a small label at the foot of the desktop view. */
  indicator?: boolean;
  /** A detail page returns with this instead of opening the menu. */
  back?: () => void;
  backLabel?: () => string;
  actions?: () => AppBarAction[];
  search?: () => SearchRevealState | undefined;
  /** Native dropdowns need their own control to preserve platform keyboard behavior. */
  trailing?: () => JSX.Element;
  /**
   * The page's own large title, when it draws one — an album cover's heading.
   * The bar then carries the title only once that heading scrolls out of
   * sight, which keeps one visible title on screen at a time.
   */
  heading?: () => HTMLElement | undefined;
  /** Tapping the title. Defaults to returning the page to its top. */
  onTitleTap?: () => void;
}

const [stack, setStack] = createSignal<readonly AppBarConfig[]>([]);

/**
 * The page on screen owns the bar. A stack rather than a slot, because the
 * router mounts the incoming route before it disposes the outgoing one: the
 * newest registration wins, and a departing page removes only its own.
 */
export const currentAppBar = (): AppBarConfig | undefined => stack().at(-1);

/** Declare the calling page's top bar for as long as the page is mounted. */
export function useAppBar(config: AppBarConfig): void {
  setStack((entries) => [...entries, config]);
  onCleanup(() => setStack((entries) => entries.filter((entry) => entry !== config)));
}
