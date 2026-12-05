import { For, Show, createEffect, onCleanup } from 'solid-js';
import { useLocation, useNavigate, type Navigator } from '@solidjs/router';
import { supportsDestination } from '../lib/playerPlatform';
import { t } from '../lib/i18n';
import { openOverlay } from '../lib/overlay';
import { desktopShell } from '../lib/shellLayout';
import { CloseIcon, MenuIcon } from './icons';
import { navigationGroups, navigationItems, type NavigationGroup } from './primaryNavigation';
import styles from './NavigationMenu.module.css';
import { createNavigationSelection, NavigationLink } from './NavigationLink';
import { AmbientStageBackdrop } from './StageSurface';
import stage from './StageSurface.module.css';

const mainGroups = navigationGroups.filter((group) => !group.footer);
const footerGroups = navigationGroups.filter((group) => group.footer);

function GroupSection(props: {
  group: NavigationGroup;
  collapsed?: boolean;
  current: () => string;
  select: (href: string) => void;
}) {
  return (
    <section
      class={styles.group}
      classList={{ [styles.footerGroup]: Boolean(props.group.footer) }}
    >
      <Show when={props.group.showHeading}>
        <h2 aria-hidden={props.collapsed || undefined}>
          <span hidden={props.collapsed}>{props.group.label()}</span>
        </h2>
      </Show>
      <nav aria-label={props.group.label()}>
        <For each={props.group.hrefs.filter(supportsDestination)}>
          {(href) => (
            <NavigationLink
              item={navigationItems.find((item) => item.href === href)!}
              current={props.current}
              select={props.select}
              collapsed={props.collapsed}
              class={props.group.secondary ? styles.subItem : undefined}
            />
          )}
        </For>
      </nav>
    </section>
  );
}

export function NavigationLinks(props: {
  path: string;
  search?: string;
  collapsed?: boolean;
  desktop?: boolean;
  navigate: Navigator;
  onSelect?: (go: () => void) => void;
}) {
  const { current, select } = createNavigationSelection(props, false);

  return (
    <div
      class={styles.links}
      classList={{ [styles.desktopLinks]: Boolean(props.desktop) }}
    >
      <div class={styles.scrollGroups}>
        <For each={mainGroups}>
          {(group) => (
            <GroupSection
              group={group}
              collapsed={props.collapsed}
              current={current}
              select={select}
            />
          )}
        </For>
      </div>
      <For each={footerGroups}>
        {(group) => (
          <GroupSection
            group={group}
            collapsed={props.collapsed}
            current={current}
            select={select}
          />
        )}
      </For>
    </div>
  );
}

function Drawer(props: {
  path: () => string;
  search: () => string;
  close: (after?: () => void) => void;
  navigate: Navigator;
}) {
  createEffect(() => { if (desktopShell()) props.close(); });
  // Overlay lives outside the app root, so background controls cannot receive focus.
  const root = document.getElementById('app');
  const wasInert = root?.inert;
  if (root) root.inert = true;
  onCleanup(() => { if (root) root.inert = wasInert ?? false; });
  return (
    <div class={`${stage.surface} ${styles.drawer}`} data-stage-surface="">
      <AmbientStageBackdrop />
      <header class={styles.head}>
        <strong>soundsible</strong>
        <button type="button" class={styles.close} aria-label={t('common.close')} onClick={() => props.close()}>
          <CloseIcon />
        </button>
      </header>
      <NavigationLinks
        path={props.path()}
        search={props.search()}
        navigate={props.navigate}
        onSelect={(go) => props.close(go)}
      />
    </div>
  );
}

export function NavigationMenuButton(props: { class?: string } = {}) {
  const location = useLocation();
  const navigate = useNavigate();
  return (
    <Show when={!desktopShell()}>
      <button
        type="button"
        class={props.class ?? styles.trigger}
        aria-label={t('nav.menu')}
        aria-haspopup="dialog"
        data-pressable
        onClick={(event) => {
          event.currentTarget.focus();
          openOverlay(
            (close) => (
              <Drawer
                path={() => location.pathname}
                search={() => location.search}
                close={close}
                navigate={navigate}
              />
            ),
            { variant: 'drawer', history: true, ariaLabel: () => t('nav.menu') },
          );
        }}
      >
        <MenuIcon />
      </button>
    </Show>
  );
}
