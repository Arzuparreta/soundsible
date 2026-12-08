import { createEffect, For, Show } from 'solid-js';
import { useLocation, useNavigate } from '@solidjs/router';
import { bottomNavigation } from '../lib/bottomNavigation';
import { t } from '../lib/i18n';
import { playerPlatform } from '../lib/playerPlatform';
import { desktopShell } from '../lib/shellLayout';
import { createNavigationSelection, NavigationLink } from './NavigationLink';
import { longestWord } from './NavigationItemContent';
import { navigationItems } from '../lib/navigation';
import { hasShellProvider, useProductConfig } from './productConfig';
import { AmbientStageBackdrop } from './StageSurface';
import stage from './StageSurface.module.css';
import styles from './TabBar.module.css';

export function TabBar(props: { class?: string }) {
  const location = useLocation();
  const config = useProductConfig();
  const { current, select } = createNavigationSelection({
    get path() { return location.pathname; },
    get search() { return location.search; },
    navigate: useNavigate(),
  }, true);
  const items = () => (hasShellProvider() && config.navigation.items.length ? config.navigation.items : navigationItems());
  const destinations = () => (import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY && playerPlatform()?.bottomDestinations) || bottomNavigation();
  // One label size for the whole bar, set by the longest word any tab shows.
  const longestLabelWord = () => Math.max(1, ...items()
    .filter((item) => (destinations() as readonly string[]).includes(item.href))
    .map((item) => longestWord(item.label())));
  // A custom property, not a style rule: the CSS sizes each label from it.
  const measure = (bar: HTMLElement) => createEffect(() => bar.style.setProperty('--label-word-ch', String(longestLabelWord())));
  return (
    <div class={`${stage.surface} ${styles.surface} ${props.class ?? ''}`} data-stage-surface="">
      <Show when={!desktopShell()}>
        <AmbientStageBackdrop />
      </Show>
      <nav class={styles.bar} aria-label={t('nav.mobile')} ref={measure}>
        <For each={destinations()}>
          {(href) => (
            <Show when={items().find((item) => item.href === href)}>
              {(item) => (
                <NavigationLink
                  item={item()}
                  current={current}
                  select={select}
                  class={styles.tab}
                  tab
                />
              )}
            </Show>
          )}
        </For>
      </nav>
    </div>
  );
}
