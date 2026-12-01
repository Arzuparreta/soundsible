import { Show, type JSX } from 'solid-js';
import { coverGradient } from '../lib/cover';
import { ArtworkImage } from './ArtworkImage';
import styles from './MediaCard.module.css';

/**
 * Classes for the element that hosts a card: a link on the web, a button on
 * Android. `card` when the host is the card; `overlay` for a link laid over a
 * card whose text holds links of its own (an album's artist credits).
 */
export const mediaCard = { card: styles.card, frame: styles.frame, overlay: styles.overlay };

/**
 * The inside of an artwork-first browse card: the cover, two lines of title,
 * one line of credit and, when there is one, a line of why. Every shelf and
 * grid of albums, artists and releases draws its cards with this, and a Rail
 * or the browse grid sizes them.
 */
export function MediaCardContent(props: {
  title: string;
  cover?: string | null;
  /** The placeholder's colour comes from this, so it stays the same per item. */
  seed?: string;
  /** Artists are round; records and shows are square. */
  round?: boolean;
  subtitle?: JSX.Element;
  note?: JSX.Element;
  /** A short word on the artwork, e.g. "New". */
  badge?: string;
  /** Status the host adds under the text, e.g. a collection mark. */
  extra?: JSX.Element;
}) {
  return <>
    <span class={styles.cover} classList={{ [styles.round]: props.round }}
      style={{ background: coverGradient(props.seed ?? props.title) }}>
      <ArtworkImage src={props.cover} />
      <Show when={props.badge}><span class={styles.badge}>{props.badge}</span></Show>
    </span>
    <span class={styles.text}>
      <span class={styles.title}>{props.title}</span>
      <Show when={props.subtitle}>{subtitle => <span class={styles.subtitle}>{subtitle()}</span>}</Show>
      <Show when={props.note}>{note => <span class={styles.note}>{note()}</span>}</Show>
      {props.extra}
    </span>
  </>;
}
