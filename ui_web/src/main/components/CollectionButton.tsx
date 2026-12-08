import { actions } from '../../stores';
import { t } from '../../lib/i18n';
import { songStatus, type SongHolding } from '../lib/songStatus';
import type { SavedEntry } from '../../types/music';
import { HoldingButton } from '../../design/HoldingButton';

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
 * The state comes from `songStatus`; this component decides what a press does.
 */
export function CollectionButton(props: CollectionButtonProps) {
  const song = songStatus(() => props.keys ?? props.entry?.keys ?? []);
  const act = () => {
    const resolved = props.entry ?? props.resolveEntry?.();
    if (!resolved) return;
    if (song.holding === 'unsaved') actions.toggleSaved(resolved);
    else if (song.holding === 'streaming') {
      if (props.onDownload) props.onDownload();
      else void actions.downloadSaved(resolved);
    }
  };

  return (
    <HoldingButton
      holding={song.holding}
      labels={songHoldingLabels()}
      downloadProgress={song.downloadProgress}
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

/** A song's holding names, with a surface's own names for some states (an episode). */
export function songHoldingLabels(overrides: Partial<Record<SongHolding, string>> = {}): Record<SongHolding, string> {
  return {
    unsaved: overrides.unsaved ?? t(HOLDING_LABELS.unsaved),
    streaming: overrides.streaming ?? t(HOLDING_LABELS.streaming),
    downloading: overrides.downloading ?? t(HOLDING_LABELS.downloading),
    owned: overrides.owned ?? t(HOLDING_LABELS.owned),
  };
}
