import type { Component } from 'solid-js';
import { deferredComponent } from '../lib/deferredComponent';
import styles from './PlayerSurface.module.css';

/** A player view loaded on first use: the player's centred loading state until it arrives. */
export function deferredPlayerView<P extends object>(
  load: () => Promise<{ default: Component<P> }>,
  recover?: () => Promise<{ default: Component<P> }>,
): Component<P> {
  return deferredComponent(load, recover, styles.autoLoading);
}
