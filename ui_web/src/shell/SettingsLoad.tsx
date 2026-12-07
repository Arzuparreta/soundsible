import styles from './SettingsRows.module.css';
import { createSignal, onCleanup, onMount, Show, type ParentProps } from 'solid-js';
import { LoadFailed } from './EmptyState';
import { SkeletonSurfaceRows } from '../design/SkeletonSurfaceRows';

/** Settings remain reachable while their values load. Never offer made-up
 * defaults as editable server settings before the first successful read. */
export function SettingsLoad(props: ParentProps<{ load: () => Promise<void> }>) {
  const [loading, setLoading] = createSignal(true);
  const [failed, setFailed] = createSignal(false);
  let disposed = false;
  onCleanup(() => { disposed = true; });
  const load = async () => {
    setLoading(true);
    setFailed(false);
    try { await props.load(); }
    catch { if (!disposed) setFailed(true); }
    finally { if (!disposed) setLoading(false); }
  };
  onMount(() => void load());
  return <Show when={!loading()} fallback={<div aria-busy="true"><SkeletonSurfaceRows class={styles.panel} rowClass={styles.row} count={4} variant="setting" /></div>}>
    <Show when={!failed()} fallback={<LoadFailed onRetry={() => void load()} />}>{props.children}</Show>
  </Show>;
}
