import type { JSX } from 'solid-js';
import styles from './NavigationMenu.module.css';

/** The item and selected-item look of the navigation menu, for a surface that draws its own items (the TV rail). */
export const navigationItemStyles = { item: styles.item, active: styles.active };

/** Characters in a label's longest word: the bottom bar sizes its labels so
 * that the longest word of any of them fits its column without breaking. */
export const longestWord = (label: string) => Math.max(1, ...label.split(/\s+/).map((word) => word.length));

export function NavigationItemContent(props: {
  icon: () => JSX.Element;
  label: string;
  collapsed?: boolean;
}) {
  return (
    <>
      <span class={styles.icon}>{props.icon()}</span>
      <span class={styles.label} hidden={props.collapsed}>{props.label}</span>
    </>
  );
}
