import { Show } from 'solid-js';
import { useHref, type Navigator } from '@solidjs/router';
import { createResponsiveTap } from '../lib/responsiveTap';
import { openPrimaryDestination } from '../lib/tabMemory';
import { NavigationItemContent } from './NavigationItemContent';
import { primaryDestination, type PrimaryNavItem } from '../lib/navigation';
import { useProductConfig } from './productConfig';
import styles from './NavigationMenu.module.css';

export function createNavigationSelection(props: {
  path: string;
  search?: string;
  navigate: Navigator;
  onSelect?: (go: () => void) => void;
}, restoreSubroute: boolean) {
  const current = () => primaryDestination(props.path);
  return {
    current,
    select(href: string) {
      const selected = current() === href;
      const go = () => openPrimaryDestination(
        props.navigate, href, selected, `${props.path}${props.search ?? ''}`, { restoreSubroute },
      );
      if (props.onSelect) props.onSelect(go);
      else go();
    },
  };
}

export function NavigationLink(props: {
  item: PrimaryNavItem;
  current: () => string;
  select: (href: string) => void;
  collapsed?: boolean;
  class?: string;
  tab?: boolean;
}) {
  const href = props.tab ? useHref(() => props.item.href) : () => `#${props.item.href}`;
  const onTap = (event: MouseEvent) => {
    if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0) return;
    event.preventDefault();
    props.select(props.item.href);
  };
  const handlers = props.tab ? createResponsiveTap({ onTap }) : { onClick: onTap };
  const config = useProductConfig();
  const badge = () => config.navigation.badgeFor?.(props.item.href);
  return (
    <a
      href={href()}
      class={props.class ? `${styles.item} ${props.class}` : styles.item}
      aria-current={props.current() === props.item.href ? 'page' : undefined}
      aria-label={props.collapsed ? props.item.label() : undefined}
      title={props.collapsed ? props.item.label() : undefined}
      data-nav-href={props.item.href}
      data-tab-link={props.tab ? '' : undefined}
      {...handlers}
    >
      <NavigationItemContent icon={props.item.icon} label={props.item.label()} collapsed={props.collapsed} />
      <Show when={badge()}>
        <span class={props.collapsed ? styles.badgeDot : styles.badge} aria-hidden={props.collapsed || undefined}>
          {props.collapsed ? undefined : badge()}
        </span>
      </Show>
    </a>
  );
}
