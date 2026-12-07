import { useLocation, useNavigate, type RouteSectionProps } from '@solidjs/router';
import { createEffect, createSignal, For, lazy, onCleanup, onMount, Show, Suspense, type Component } from 'solid-js';
import { rememberTabLocation } from '../lib/tabMemory';
import { registerMusicNavigator } from '../lib/musicNavigation';
import { nowPlayingOpen } from '../stores';
import { player } from '../stores/player';
import { ToastOutlet } from '../lib/toast';
import { TabBar } from './TabBar';
import { desktopShell } from '../lib/shellLayout';
import { Sidebar } from './Sidebar';
import { OmniBar } from './OmniBar';
import { AppBar, PageIndicator } from './AppBar';
import { ResumeBanner } from './ResumeBanner';
import { ContextMenuOutlet } from '../lib/contextMenu';
import { ScrollHistoryManager } from '../lib/scrollHistory';
import { useProductConfig } from './productConfig';
import styles from './Shell.module.css';

const StageAppearance = lazy(() => import('./StageAppearance'));

/**
 * Shared application shell. Mobile: top bar + scrollable outlet + bottom dock
 * (player + tab bar). Desktop: left sidebar + outlet + bottom player bar.
 * Product-specific banners, background bridges and overlays arrive through
 * `ShellProvider` configuration.
 */
export default function Shell(props: RouteSectionProps) {
  const config = useProductConfig();
  onCleanup(registerMusicNavigator(useNavigate()));
  const location = useLocation();
  createEffect(() => rememberTabLocation(location.pathname, location.search));
  const [playerSurface, setPlayerSurface] = createSignal<Component>();
  let loadingPlayerSurface = false;
  const loadPlayerSurface = () => {
    if (playerSurface() || loadingPlayerSurface) return;
    loadingPlayerSurface = true;
    void import('./PlayerSurface').then(
      (module) => { setPlayerSurface(() => module.PlayerSurface); },
      () => { loadingPlayerSurface = false; },
    );
  };
  onMount(loadPlayerSurface);
  createEffect(() => {
    if (nowPlayingOpen() || player().playback.currentTrack || player().remote) loadPlayerSurface();
  });

  return (
    <div class={styles.app} data-mini-player={!desktopShell() && (player().playback.currentTrack || player().remote) ? '' : undefined}>
      <ScrollHistoryManager />
      <Suspense><StageAppearance /></Suspense>
      <For each={config.backgroundServices ?? []}>{(Service) => <Service />}</For>
      <Sidebar />
      <main class={styles.content}>
        <AppBar />
        <For each={config.banners ?? []}>{(Banner) => <Banner />}</For>
        <PageIndicator />
        <div class={styles.outlet} data-app-outlet>{props.children}</div>
      </main>
      <div class={styles.dock}>
        <OmniBar />
        <TabBar class={styles.tabbar} />
      </div>
      <Show when={playerSurface()} keyed>{(Surface) => <Surface />}</Show>
      <For each={config.overlays ?? []}>{(Overlay) => <Overlay />}</For>
      <ResumeBanner />
      <ContextMenuOutlet />
      <ToastOutlet />
    </div>
  );
}
