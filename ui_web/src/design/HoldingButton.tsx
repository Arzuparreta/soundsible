import { Match, Show, Switch } from 'solid-js';
import { CheckIcon, DownloadIcon, SaveIcon } from './icons';
import { ProgressRing } from './ProgressRing';
import { Control } from './Control';
import styles from './HoldingButton.module.css';

/**
 * How something playable is held, as one ladder: ＋ claims it, ⬇ gives it a
 * file, the ring shows the file arriving, ✓ states that it is yours. Each step
 * implies the ones before it, so an item is on exactly one. A product whose
 * item has no file step goes from ＋ straight to ✓.
 */
export type Holding = 'unsaved' | 'streaming' | 'downloading' | 'owned';

export interface HoldingButtonProps {
  holding: Holding;
  downloadProgress?: number | null;
  /** What each state is called. The product names its own item. */
  labels: Record<Holding, string>;
  /** Smaller variant for dense rows (search results, album tracklists). */
  compact?: boolean;
  /** Extra class from the host surface, for layout only. */
  class?: string;
  /** Render nothing once the item is held, where nearly every item is. */
  hideOwned?: boolean;
  /** Show a pointer tooltip. Worth it on the player surfaces, noise on rows. */
  tooltip?: boolean;
  /** Drawn as an `IconAction` of an entity page's command bar, beside its
   * bookmark and options: framed, and filled like a pressed toggle once held. */
  framed?: boolean;
  /** Pressed while `unsaved` or `streaming`; the other two offer nothing. */
  onAct: () => void;
}

/**
 * The drawing of a holding, shared by every product and every item that can
 * be kept: a song and a podcast episode in Soundsible, a recording in
 * Classic. One slot, so the arrow, the ring and the tick replace each other
 * in place and the row never reflows as an item moves through them.
 */
export function HoldingButton(props: HoldingButtonProps) {
  const label = () => props.labels[props.holding];
  const slotClass = () =>
    [styles.slot, props.compact && styles.compact, props.framed && styles.framed, props.class].filter(Boolean).join(' ');

  return (
    <Show when={!(props.hideOwned && props.holding === 'owned')}>
      <Show
        when={props.holding !== 'downloading'}
        fallback={
          <span class={slotClass()} data-state="downloading">
            <ProgressRing tone="download" progress={props.downloadProgress ?? null} size={props.compact ? 17 : 20} label={label()} />
          </span>
        }
      >
        <Control
          class={slotClass()}
          data-state={props.holding}
          // The ✓ is a statement, not an offer: letting go of an item is its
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
        </Control>
      </Show>
    </Show>
  );
}
