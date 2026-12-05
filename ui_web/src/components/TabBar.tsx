import { For, Show } from 'solid-js';
import { useLocation, useNavigate } from '@solidjs/router';
import { bottomNavigation } from '../lib/bottomNavigation';
import { t } from '../lib/i18n';
import { playerPlatform } from '../lib/playerPlatform';
import { desktopShell } from '../lib/shellLayout';
import { createNavigationSelection, NavigationLink } from './NavigationLink';
import { navigationItems } from './primaryNavigation';
import { AmbientStageBackdrop } from './StageSurface';
import stage from './StageSurface.module.css';
import styles from './TabBar.module.css';

export function TabBar(props: { class?: string }) {
  const location = useLocation();
  const { current, select } = createNavigationSelection({
    get path() { return location.pathname; },
    get search() { return location.search; },
    navigate: useNavigate(),
  }, true);
  const destinations = () => (import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY && playerPlatform()?.bottomDestinations) || bottomNavigation();
  return (
    <div class={`${stage.surface} ${styles.surface} ${props.class ?? ''}`} data-stage-surface="">
      <Show when={!desktopShell()}>
        <AmbientStageBackdrop />
      </Show>
      <nav class={styles.bar} aria-label={t('nav.mobile')}>
        <For each={destinations()}>
          {(href) => (
            <NavigationLink
              item={navigationItems.find((item) => item.href === href)!}
              current={current}
              select={select}
              class={styles.tab}
              tab
            />
          )}
        </For>
        </nav>
    </div>
  );
}
