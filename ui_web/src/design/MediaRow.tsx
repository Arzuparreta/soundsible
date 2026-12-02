import { OverflowIcon } from './OverflowIcon';
import type { MenuEvent } from '../lib/menuEvent';
import { Control, IconButton } from './Control';
import type { MusicLinkIntent } from '../lib/musicNavigation';
import { createEffect, createSignal, on, onCleanup, Show, type JSX } from 'solid-js';
import { ArtworkSurface } from './Artwork';
import { createResponsiveTap } from '../lib/responsiveTap';
import { t } from '../lib/i18n';
import type { SavedEntry } from '../types/music';
import { Spinner } from '../components/Spinner';
import { DownloadRing } from '../components/DownloadRing';
import { downloadFraction, type DownloadState } from '../lib/downloadProgress';
import styles from './MediaRow.module.css';

// Selection acknowledges a request; it does not claim that audio is audible.
/** A fresh node per use: one element can only sit in one row. */
const heart = () => <svg viewBox="0 0 24 24" width="12" height="12" fill="currentColor"><path d="M12 21s-7-4.35-9.5-8.5C.9 9.6 2.2 6 5.5 6 7.6 6 9 7.5 12 10c3-2.5 4.4-4 6.5-4 3.3 0 4.6 3.6 3 6.5C19 16.65 12 21 12 21z" /></svg>;

const [requestedRow, setRequestedRow] = createSignal<symbol | null>(null);

export interface MediaRowProps {
  playback?: boolean;
  playbackTrack?: unknown;
  /** The download this row's item is waiting on; its ring takes the busy
   * mark's place and fills with the download's progress. */
  download?: DownloadState | null;
  title: string;
  titlePath?: string;
  titleLink?: (label: string) => JSX.Element;
  subtitleContent?: JSX.Element;
  subtitle?: string;
  music?: MusicLinkIntent;
  seed: string;
  cover?: string | null;
  /** False where every row would show the same picture: an album's songs. */
  artwork?: boolean;
  round?: boolean;
  index?: string | number;
  /** Functional metadata (e.g. cued), never another independent control. */
  annotation?: string;
  /** Reserve room for a status that identifies the result, even with a long credit. */
  keepAnnotationVisible?: boolean;
  active?: boolean;
  busy?: boolean;
  busyLabel?: string;
  entry?: SavedEntry;
  /** The list already communicates that every item is a favourite. */
  favouritesKnown?: boolean;
  favourite?: boolean;
  actionLabel?: string;
  /** A named action the row carries in the open, beside the overflow menu.
   * Reserved for placement — asking for a song, putting one in the route —
   * where the whole list exists to be acted on and burying the verb in a menu
   * would cost a tap per item. */
  primaryAction?: { label: string; onSelect: () => void };
  disabled?: boolean;
  onActivate?: () => void;
  onMenu?: (event?: MenuEvent) => void;

  /** Visible controls are reserved for explicit edit/placement mode. */
  editing?: boolean;
  editControls?: JSX.Element;
}

/** Shared content-first row. Primary action and overflow are sibling buttons,
 * so tapping or keyboard-activating a menu can never also play its song. */
export function MediaRow(props: MediaRowProps) {
  const token = Symbol();
  const [pressed, setPressed] = createSignal(false);
  const clearRequest = () => { if (requestedRow() === token) setRequestedRow(null); };
  createEffect(on(() => [props.playbackTrack, props.seed], clearRequest, { defer: true }));
  onCleanup(clearRequest);
  const activate = () => {
    if (props.disabled || !props.onActivate) return;
    if (props.playback) setRequestedRow(token);
    props.onActivate();
  };
  const pressChanged = (value: boolean) => setPressed(Boolean(value && props.playback && !props.disabled && props.onActivate));
  const downloading = () => Boolean(props.download);
  const busy = () => props.busy || downloading();
  const favourite = () => !props.favouritesKnown
    && Boolean(props.favourite);
  const busyLabel = () => props.busyLabel ?? (downloading() ? t('collection.downloading') : t('common.loading'));
  const progress = () => (props.download ? downloadFraction(props.download) : null);
  const label = () => [props.actionLabel ?? [props.title, props.subtitle].filter(Boolean).join(' — '),
    props.annotation, busy() ? busyLabel() : favourite() ? t('nav.favourites') : undefined].filter(Boolean).join(' · ');
  const tap = createResponsiveTap({
    onTap: (event) => { event.stopPropagation(); activate(); },
    onPressChange: pressChanged,
    get onLongPress() { return props.onMenu ? () => props.onMenu?.() : undefined; },
  });
  const menuTap = createResponsiveTap({ onTap: (event) => { event.stopPropagation(); props.onMenu?.(); } });
  // The cover sits outside the main button so the menu can come between them,
  // but it is still the song: pressing the artwork plays it and holding it
  // opens the same menu, exactly as it did when it lived inside the button.
  // It stays hidden from assistive technology — the button beside it already
  // carries the name and the action, and announcing the picture again would
  // only add a second way to say the same thing.
  const coverTap = createResponsiveTap({
    onTap: (event) => { event.stopPropagation(); activate(); },
    onPressChange: pressChanged,
    get onLongPress() { return props.onMenu ? () => props.onMenu?.() : undefined; },
  });
  const primaryTap = createResponsiveTap({
    onTap: (event) => { event.stopPropagation(); if (!props.disabled && !busy()) props.primaryAction?.onSelect(); },
  });
  return (
    <div class={styles.row} data-music-list-row data-now-playing={props.active ? '' : undefined}
      data-playback-selected={props.playback && (pressed() || requestedRow() === token) ? '' : undefined}
      data-editing={props.editing ? '' : undefined} aria-busy={busy() || undefined}>
      <div class={styles.main}><Show when={props.titlePath} fallback={<Control class={styles.titleButton} type="button" data-row-main data-pressable
        aria-label={label()} aria-current={props.active ? 'true' : undefined}
        aria-disabled={props.disabled || !props.onActivate || undefined} {...tap}
        onContextMenu={(event) => { if (props.onMenu) { event.preventDefault(); props.onMenu(event); } }}
        onKeyDown={(event) => {
          if (props.onMenu && (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10'))) {
            event.preventDefault(); props.onMenu(event);
          }
        }}>
        <span class={styles.title}>{props.title}</span>
      </Control>}>{props.titleLink?.(label())}</Show>
        <span class={styles.meta} data-row-meta>
          <span class={styles.subtitle}>
            <span class={styles.detail} data-row-detail><Show when={props.index != null}><span class={styles.index}>{props.index} · </span></Show>
              <span class={styles.detailText}>{props.subtitleContent ?? props.subtitle}</span></span>
            <Show when={props.annotation}>
              <span class={styles.annotation} data-visible-annotation={props.keepAnnotationVisible ? '' : undefined}>
                {props.subtitle ? ' · ' : ''}{props.annotation}
              </span>
            </Show>
          </span>
        </span>
      </div>
      {/* Named by its own text, the way the desktop row names it. The row
        * itself already announces the same verb against the title, and a second
        * control repeating that name verbatim would leave a screen reader with
        * two identical buttons and no way to tell them apart. */}
      <Show when={props.primaryAction}>{(action) => (
        <Control class={styles.primary} type="button" data-row-primary data-pressable
          aria-disabled={props.disabled || busy() || undefined}
          {...primaryTap}>{action().label}</Control>
      )}</Show>
      {/* Without artwork the marks it would carry stand before the menu, so
        * the menus still line up down the list. */}
      <Show when={props.artwork === false && (busy() || favourite())}>
        <span class={styles.status} aria-hidden="true">{busy() ? <span data-row-busy>{props.download
          ? <DownloadRing progress={progress()} size={18} /> : <Spinner size={18} />}</span> : <span data-row-favourite>{heart()}</span>}</span>
      </Show>
      <Show when={props.editing && props.editControls} fallback={<Show when={props.onMenu}>
        <IconButton class={styles.menu} data-row-menu data-pressable
          label={`${t('songRow.ariaMore')}: ${props.title}`} aria-haspopup="dialog" {...menuTap}>
          <OverflowIcon />
        </IconButton>
      </Show>}>
        <span class={styles.edit}>{props.editControls}</span>
      </Show>
      {/* Last in the row and hard against the screen edge, so the covers line
        * up as one column down the list. */}
      <Show when={props.artwork !== false}>
        <ArtworkSurface class={styles.cover} data-row-cover data-round={props.round ? '' : undefined}
          seed={props.seed} src={props.cover} aria-hidden="true" {...coverTap}>
          <Show when={busy()} fallback={<Show when={favourite()}>
            <span class={styles.mark} data-row-favourite>{heart()}</span>
          </Show>}>
            <Show when={props.download} fallback={<span class={styles.busy} data-row-busy><Spinner size={18} /></span>}>
              <span data-row-busy><DownloadRing overlay progress={progress()} size={18} /></span>
            </Show>
          </Show>
        </ArtworkSurface>
      </Show>
    </div>
  );
}
