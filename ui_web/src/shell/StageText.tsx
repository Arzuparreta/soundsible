import { splitProps, type JSX, type ParentProps } from 'solid-js';
import { Control } from '../design/Control';
import styles from './NowPlaying.module.css';

/*
 * The text and the round icon actions of the Now Playing stage. The shell
 * draws them for a track no product describes; a product's `renderStageMeta`
 * and `renderStageInfoActions` (productConfig.tsx) draw theirs with the same
 * pieces, so every product's stage has one typography and one action shape.
 */

/** The stage heading: the song, or the movement of a work. */
export function StageTitle(props: { text: string }) {
  return <h1 class={styles.title} title={props.text}>{props.text}</h1>;
}

/** The line under the heading: artists, performers, album. */
export function StageByline(props: ParentProps) {
  return <p class={styles.byline}>{props.children}</p>;
}

/** A round icon action beside the stage text. */
export function StageAction(props: JSX.ButtonHTMLAttributes<HTMLButtonElement>) {
  const [local, rest] = splitProps(props, ['class']);
  return <Control {...rest} class={local.class ? `${styles.actBtn} ${local.class}` : styles.actBtn} />;
}

/** Parts of the byline and action slots a product composes itself. */
export const stageText = {
  action: styles.actBtn,
  artist: styles.artist,
  album: styles.album,
  separator: styles.bylineSeparator,
  /** The save action, which the desktop lyrics stage drops when narrow. */
  collectionAction: styles.collectionAction,
  /** Wraps the favourite action, which the desktop lyrics stage shows from 460px. */
  favouriteAction: styles.favouriteAction,
};
