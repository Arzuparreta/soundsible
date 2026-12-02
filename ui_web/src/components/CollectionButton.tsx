import { createMemo, Match, Show, Switch } from 'solid-js';
import { actions } from '../stores';
import { t } from '../lib/i18n';
import { songStatus, type SongHolding } from '../lib/songStatus';
import type { DownloadQueueItem } from '../types/download';
import type { SavedEntry } from '../types/music';
import { downloadFraction } from '../lib/downloadProgress';
import { DownloadRing } from './DownloadRing';
import { CheckIcon, DownloadIcon, SaveIcon } from './icons';
import styles from './CollectionButton.module.css';

export interface CollectionButtonProps {
  /** The song this control acts on — identity plus snapshot, from `lib/saved`. */
  entry?: SavedEntry;
  /** Lightweight key array to observe state without allocating an eager snapshot per recycled row. */
  keys?: string[];
  /** Lazy snapshot factory invoked only when the user activates the control. */
  resolveEntry?: () => SavedEntry;
  /** Smaller variant for dense rows (search results, album tracklists). */
  compact?: boolean;
  /** Extra class from the host surface, for layout only. */
  class?: string;
  /** Render nothing at all once the song has a file. The library uses this:
   * nearly every row there is downloaded, so a tick on each is noise and its
   * *absence* stops meaning anything. The control takes no space either — an
   * empty box on every downloaded row is a worse trade than letting the few
   * rows that still offer something sit a little wider. */
  hideOwned?: boolean;
  /** How this surface downloads, when it knows better than the store. Catalog
   * rows pass their own: a Deezer row has to be matched to a video first, and
   * the server may come back asking which version the user meant. */
  onDownload?: () => void;
  /** A surface-owned download is being arranged: the ring turns before the
   * queue has an item to fill it from. */
  busy?: boolean;
  /** Show a pointer tooltip. Worth it on the player surfaces, noise on rows. */
  tooltip?: boolean;
}

/**
 * How a song is held, as one control that always offers the next step.
 *
 * ＋ → ⬇ → ring → ✓, and nothing else. The state *is* the affordance: a
 * download arrow on a row says "this one has no file" without a second icon
 * saying the same thing more quietly, which is why there is no cloud badge
 * anywhere in the app.
 *
 * Saving and downloading are different acts and this is where that becomes
 * visible: ＋ claims the song (instant, costs nothing, streams), ⬇ makes it
 * yours on disk. The heart is not here at all — it lives on `FavouriteButton`
 * and only appears once a song has passed the first step.
 *
 * The state comes from `songStatus`; this component only adds the surface's
 * own pending work (`busy`) and decides what a press does.
 */
export function CollectionButton(props: CollectionButtonProps) {
  const song = songStatus(() => props.keys ?? props.entry?.keys ?? []);
  const holding = createMemo<SongHolding>(() => {
    const held = song.holding;
    return props.busy && held !== 'owned' ? 'downloading' : held;
  });

  const act = () => {
    const resolved = props.entry ?? props.resolveEntry?.();
    if (!resolved) return;
    if (holding() === 'unsaved') actions.toggleSaved(resolved);
    else if (holding() === 'streaming') {
      if (props.onDownload) props.onDownload();
      else void actions.downloadSaved(resolved);
    }
  };

  return (
    <HoldingButton
      holding={holding()}
      download={holding() === 'downloading' ? song.download : null}
      compact={props.compact}
      class={props.class}
      hideOwned={props.hideOwned}
      tooltip={props.tooltip}
      onAct={act}
    />
  );
}

const HOLDING_LABELS: Record<SongHolding, string> = {
  unsaved: 'collection.save',
  streaming: 'collection.download',
  downloading: 'collection.downloading',
  owned: 'collection.owned',
};

export interface HoldingButtonProps {
  holding: SongHolding;
  /** The queue row behind `downloading`, for the ring's percent. */
  download?: DownloadQueueItem | null;
  /** Per-state names for a surface whose item is not a song (an episode). */
  labels?: Partial<Record<SongHolding, string>>;
  compact?: boolean;
  class?: string;
  hideOwned?: boolean;
  tooltip?: boolean;
  /** Pressed while `unsaved` or `streaming`; the other two offer nothing. */
  onAct: () => void;
}

/**
 * The drawing of a holding, shared by every item that can be downloaded: a
 * song through `CollectionButton`, a podcast episode directly. One slot, so
 * the arrow, the ring and the tick replace each other in place and the row
 * never reflows as a download moves through them.
 */
export function HoldingButton(props: HoldingButtonProps) {
  const label = () => props.labels?.[props.holding] ?? t(HOLDING_LABELS[props.holding]);
  const slotClass = () =>
    `${styles.slot}${props.compact ? ` ${styles.compact}` : ''}${props.class ? ` ${props.class}` : ''}`;

  return (
    <Show when={!(props.hideOwned && props.holding === 'owned')}>
      <Show
        when={props.holding !== 'downloading'}
        fallback={
          <span class={slotClass()} data-state="downloading">
            <DownloadRing progress={props.download ? downloadFraction(props.download) : null} size={props.compact ? 17 : 20} label={label()} />
          </span>
        }
      >
        <button
          class={slotClass()}
          type="button"
          data-state={props.holding}
          // The ✓ is a statement, not an offer — deleting a file is the track
          // menu's job, and a tappable tick would be a trap next to it.
          disabled={props.holding === 'owned'}
          aria-label={label()}
          title={props.tooltip ? label() : undefined}
          onClick={(event) => {
            // Rows are buttons themselves; acting on one must not also play it.
            event.stopPropagation();
            props.onAct();
          }}
        >
          <Switch>
            <Match when={props.holding === 'unsaved'}><SaveIcon /></Match>
            <Match when={props.holding === 'streaming'}><DownloadIcon /></Match>
            <Match when={props.holding === 'owned'}><CheckIcon /></Match>
          </Switch>
        </button>
      </Show>
    </Show>
  );
}
