import { createSignal, Show, type JSX, type ParentProps } from 'solid-js';
import { ChevronLeftIcon, ChevronRightIcon } from '../components/icons';
import { prefersReducedMotion } from '../lib/prefersReducedMotion';
import { Control } from './Control';
import styles from './Rail.module.css';

type Side = 'prev' | 'next';

/** How far in from each edge, as a share of the rail's width, the pointer
 * reveals that edge's arrow. The middle half stays clear. */
const EDGE_ZONE = 0.25;
/** Scroll offsets round and snap to within a pixel of a card's edge. */
const SLACK = 1;

/** A card's extent in scroll offsets: `start` is the offset that puts the card
 * where the first one rests. */
export interface CardSpan { start: number; end: number }

/** The offset one arrow press scrolls to, seen through a window `view` wide.
 * Forward, the first card the far edge cuts becomes the first card. Back, the
 * last card the near edge cuts becomes the last whole one, with the rail
 * resting on a card start. Either way no card is passed before it was seen
 * whole. Cards are narrower than the window: they are browse cards. */
export function railTarget(cards: readonly CardSpan[], scroll: number, view: number, side: Side): number {
  if (side === 'next') return cards.find(card => card.end > scroll + view + SLACK)?.start ?? scroll + view;
  const cut = cards.findLast(card => card.start < scroll - SLACK);
  if (!cut) return 0;
  return cards.find(card => card.start >= cut.end - view - SLACK)?.start ?? cut.start;
}

/** Layout classes for placeholders that stand where a rail will be. */
export const railLayout = { rail: styles.rail, grid: styles.grid };

/**
 * One row of artwork-first browse cards that scrolls sideways, or the same
 * cards in the browse grid once the shelf is opened (`expanded`). The rail
 * sizes its cards; each child is one card.
 *
 * A mouse wheel cannot turn a sideways rail, so a mouse gets arrows. Each one
 * appears while the pointer is near its edge and the rail has more that way,
 * and a press pages by whole cards. Touch scrolls the rail directly and never
 * reveals them. The arrows stay out of the tab order and the accessibility
 * tree, like a scrollbar: keyboard focus scrolls every card into view itself.
 */
export function Rail(props: ParentProps<{ expanded?: boolean; id?: string }>) {
  let frame!: HTMLDivElement;
  let track!: HTMLDivElement;
  let near: Side | undefined;
  const [shown, setShown] = createSignal<Side>();

  const room = (side: Side) => side === 'prev'
    ? track.scrollLeft > SLACK
    : track.scrollLeft + track.clientWidth < track.scrollWidth - SLACK;
  const sync = () => setShown(near && room(near) ? near : undefined);

  const point = (event: PointerEvent) => {
    if (event.pointerType === 'touch' || props.expanded) return;
    const box = frame.getBoundingClientRect();
    const x = event.clientX - box.left, zone = box.width * EDGE_ZONE;
    near = x < zone ? 'prev' : x > box.width - zone ? 'next' : undefined;
    sync();
  };
  const leave = () => { near = undefined; sync(); };

  const page = (side: Side) => {
    const boxes = [...track.children].map(card => card.getBoundingClientRect());
    if (!boxes.length) return;
    const origin = boxes[0].left;
    // The track pads both sides alike; the first card rests at that inset.
    const inset = origin - track.getBoundingClientRect().left + track.scrollLeft;
    const cards = boxes.map(box => ({ start: box.left - origin, end: box.right - origin }));
    track.scrollTo({
      left: railTarget(cards, track.scrollLeft, track.clientWidth - 2 * inset, side),
      behavior: prefersReducedMotion() ? 'auto' : 'smooth',
    });
  };

  const arrow = (side: Side, icon: JSX.Element) => (
    <Control class={styles.arrow} data-rail-arrow={side} data-shown={shown() === side ? '' : undefined}
      tabIndex={-1} aria-hidden="true" onMouseDown={event => event.preventDefault()} onClick={() => page(side)}>
      {icon}
    </Control>
  );

  return (
    <div ref={frame} class={styles.frame} onPointerMove={point} onPointerLeave={leave}>
      <div ref={track} id={props.id} class={props.expanded ? styles.grid : styles.rail}
        data-layout={props.expanded ? 'grid' : 'rail'} onScroll={sync}>
        {props.children}
      </div>
      <Show when={!props.expanded}>
        {arrow('prev', <ChevronLeftIcon />)}
        {arrow('next', <ChevronRightIcon />)}
      </Show>
    </div>
  );
}
