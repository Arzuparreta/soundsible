import { Show, splitProps, type JSX } from 'solid-js';
import type { MenuEvent } from '../lib/menuEvent';
import { createResponsiveTap } from '../lib/responsiveTap';
import { ArtworkSurface } from './Artwork';
import styles from './ListRow.module.css';

export interface ListRowProps extends Omit<JSX.HTMLAttributes<HTMLDivElement>, 'title' | 'onSelect'> {
  title: string;
  /** Inline status badge positioned immediately next to the title text. */
  titleBadge?: JSX.Element;
  /** Accessible name for the primary activation control; defaults to `title`. */
  actionLabel?: string;
  subtitle?: JSX.Element;
  leading?: JSX.Element;
  index?: number | string;
  badge?: JSX.Element;
  trailing?: JSX.Element;
  /** False omits the cover slot (e.g. an album's track list). Defaults to `true`. */
  artwork?: boolean;
  seed?: string;
  cover?: string | null;
  round?: boolean;
  coverClass?: string;
  coverOverlay?: JSX.Element;
  active?: boolean;
  disabled?: boolean;
  compact?: boolean;
  /** `'title'` (default) makes the title span the `role="button"` target so
   * title text remains selectable on WebKit and nested artist links stay valid;
   * `'row'` turns the outer row itself into the `role="button"` target. */
  trigger?: 'title' | 'row';
  onActivate?: () => void;
  onLongPress?: () => void;
  onMenu?: (event?: MenuEvent) => void;
  draggable?: boolean;
  onDragStart?: (event: DragEvent) => void;
  metaClass?: string;
  titleButtonClass?: string;
  titleClass?: string;
}

/**
 * Shared desktop row primitive complementing `MediaRow`.
 * Owns tap/hold gestures, keyboard activation, Shift+F10 / context-menu
 * anchoring, now-playing marking and `ArtworkSurface` rendering so every
 * desktop list follows one interaction and artwork contract.
 */
export function ListRow(props: ListRowProps) {
  const [local, rest] = splitProps(props, [
    'title',
    'titleBadge',
    'actionLabel',
    'subtitle',
    'leading',
    'index',
    'badge',
    'trailing',
    'artwork',
    'seed',
    'cover',
    'round',
    'coverClass',
    'coverOverlay',
    'active',
    'disabled',
    'compact',
    'trigger',
    'onActivate',
    'onLongPress',
    'onMenu',
    'draggable',
    'onDragStart',
    'metaClass',
    'titleButtonClass',
    'titleClass',
    'class',
  ]);

  const triggerMode = () => local.trigger ?? 'title';
  const activate = () => {
    if (!local.disabled) local.onActivate?.();
  };

  const titleTap = createResponsiveTap({
    disabled: () => Boolean(local.disabled),
    onTap: (event) => {
      event.stopPropagation();
      activate();
    },
    get onLongPress() {
      return local.onLongPress ?? (local.onMenu ? () => local.onMenu?.() : undefined);
    },
  });

  const rowTap = createResponsiveTap({
    disabled: () => Boolean(local.disabled),
    onTap: (event) => {
      const nested = (event.target as Element).closest('a, button, input, [role="button"]');
      if (nested && nested !== event.currentTarget) return;
      activate();
    },
    get onLongPress() {
      return local.onLongPress ?? (local.onMenu ? () => local.onMenu?.() : undefined);
    },
  });

  const onContextMenu = (event: MouseEvent) => {
    if (!local.onMenu) return;
    event.preventDefault();
    local.onMenu(event);
  };

  const handleKeyDown = (event: KeyboardEvent) => {
    if (event.target !== event.currentTarget) return;
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      activate();
      return;
    }
    if (local.onMenu && (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10'))) {
      event.preventDefault();
      local.onMenu(event);
    }
  };

  return (
    <div
      {...rest}
      class={local.class ?? styles.row}
      data-compact={local.compact ? '' : undefined}
      draggable={local.draggable}
      onDragStart={local.onDragStart}
      data-pressable
      data-now-playing={local.active ? '' : undefined}
      role={triggerMode() === 'row' ? 'button' : undefined}
      tabindex={triggerMode() === 'row' ? 0 : undefined}
      aria-label={triggerMode() === 'row' ? (local.actionLabel ?? local.title) : undefined}
      aria-current={triggerMode() === 'row' && local.active ? 'true' : undefined}
      onContextMenu={onContextMenu}
      onKeyDown={triggerMode() === 'row' ? handleKeyDown : undefined}
      {...rowTap}
    >
      {local.leading}
      <Show when={local.index != null}>
        <span class={styles.index}>{local.index}</span>
      </Show>
      <Show when={local.artwork !== false}>
        <ArtworkSurface
          thumbnail
          class={local.coverClass ?? styles.cover}
          classList={{ [styles.round]: Boolean(local.round) }}
          seed={local.seed ?? local.title}
          src={local.cover}
          aria-hidden="true"
        >
          {local.coverOverlay}
        </ArtworkSurface>
      </Show>
      <div class={local.metaClass ?? styles.meta}>
        <Show
          when={local.titleBadge}
          fallback={
            <Show
              when={triggerMode() === 'title'}
              fallback={<span class={local.titleClass ?? styles.title}>{local.title}</span>}
            >
              <span
                class={local.titleButtonClass ?? styles.titleButton}
                role="button"
                tabindex="0"
                aria-label={local.actionLabel ?? local.title}
                aria-current={local.active ? 'true' : undefined}
                {...titleTap}
                onKeyDown={handleKeyDown}
              >
                <span class={local.titleClass ?? styles.title}>{local.title}</span>
              </span>
            </Show>
          }
        >
          {(titleBadge) => (
            <div class={styles.titleLine}>
              <Show
                when={triggerMode() === 'title'}
                fallback={<span class={local.titleClass ?? styles.title}>{local.title}</span>}
              >
                <span
                  class={local.titleButtonClass ?? styles.titleButtonInline}
                  role="button"
                  tabindex="0"
                  aria-label={local.actionLabel ?? local.title}
                  aria-current={local.active ? 'true' : undefined}
                  {...titleTap}
                  onKeyDown={handleKeyDown}
                >
                  <span class={local.titleClass ?? styles.title}>{local.title}</span>
                </span>
              </Show>
              <span class={styles.titleBadge}>{titleBadge()}</span>
            </div>
          )}
        </Show>
        {local.subtitle}
      </div>
      {local.badge}
      {local.trailing}
    </div>
  );
}
