import { Show } from 'solid-js';
import { useHref, useLocation, useNavigate } from '@solidjs/router';
import { IconButton } from '../design/Control';
import { t } from '../lib/i18n';
import { desktopShell } from '../lib/shellLayout';
import { sidebarCollapsed, toggleSidebarCollapsed } from '../lib/sidebarState';
import { SidebarToggleIcon } from '../design/icons';
import { NavigationLinks } from './NavigationMenu';
import { useProductConfig } from './productConfig';
import { AmbientStageBackdrop } from './StageSurface';
import stage from './StageSurface.module.css';
import styles from './Sidebar.module.css';

export function Sidebar() {
  const location = useLocation();
  const navigate = useNavigate();
  const home = useHref(() => '/');
  const collapsed = sidebarCollapsed;
  const config = useProductConfig();
  return (
    <aside class={`${stage.surface} ${styles.sidebar}`} data-stage-surface="" data-collapsed={collapsed() ? '' : undefined}>
      <Show when={desktopShell()}>
        <AmbientStageBackdrop />
      </Show>
      <div class={styles.header}>
        <IconButton
          class={styles.collapseBtn}
          label={collapsed() ? t('nav.expandSidebar') : t('nav.collapseSidebar')}
          title={collapsed() ? t('nav.expandSidebar') : t('nav.collapseSidebar')}
          aria-expanded={!collapsed()}
          onClick={toggleSidebarCollapsed}
        >
          <SidebarToggleIcon />
        </IconButton>
        {/* Only a navigation entry should announce itself as the current page. */}
        <a href={home()} class={styles.brand} hidden={collapsed()}>{config.brand.wordmark?.() ?? config.brand.name()}</a>
      </div>

      <NavigationLinks
        desktop
        collapsed={collapsed()}
        path={location.pathname}
        search={location.search}
        navigate={navigate}
      />
    </aside>
  );
}
