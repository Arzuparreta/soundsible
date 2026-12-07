import { createEffect, For, lazy, Show } from 'solid-js';
import { useNavigate, useSearchParams } from '@solidjs/router';
import { ViewHeader } from '../../shell/ViewHeader';
import SavedEntities from '../components/SavedEntities';
import { MusicLink } from '../components/MusicLinks';
import { navigationItems, libraryViews } from '../components/primaryNavigation';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { hasPlayerFeature, playerPlatform, supportsDestination } from '../../lib/playerPlatform';
import { PlusIcon } from '../../design/icons';
import { t } from '../../lib/i18n';
import { Section, sectionLayout } from '../../design/Section';
import styles from './Home.module.css';

const HomeNewReleases = lazy(() => import('../components/HomeNewReleases'));

function legacySavedTarget(saved: unknown): string | undefined {
  if (saved === 'bookmarks') return '/bookmarks';
  if (saved === 'albums') return '/bookmarks/albums';
  if (saved === 'artists') return '/bookmarks/artists';
  return undefined;
}

/** Main-shell landing page. */
export default function Home() {
  const [params] = useSearchParams();
  const navigate = useNavigate();
  const redirectTo = () => !hasPlayerFeature('stationCatalog') ? undefined : legacySavedTarget(params.saved);
  createEffect(() => {
    const target = redirectTo();
    if (target) navigate(target, { replace: true });
  });
  const shortcuts = [
    ...libraryViews.slice(0, 3),
    ...['/favourites', '/playlists', '/podcasts'].map(href => navigationItems.find(item => item.href === href)!),
  ];
  return (
    <Show when={!redirectTo()}>
      <div class="view">
        <ViewHeader title={t('nav.home')} onTitleTap={() => reselectPrimaryTab('/')}
          barActions={playerPlatform()?.importAudio ? [{ label: t('standalone.import'), icon: () => <PlusIcon />,
            prominent: true, onSelect: () => playerPlatform()?.importAudio?.() }] : undefined} />
        <div class={`${styles.body} ${sectionLayout.stack}`} ref={element => registerPrimaryScroll(element)} data-primary-scroll>
          <Section title={t('savedEntities.library')}>
            <div class={styles.shortcuts}><For each={shortcuts.filter(item => supportsDestination(item.href))}>{item =>
              <MusicLink path={item.href} class={styles.shortcut}><span aria-hidden="true">{item.icon()}</span>{item.label()}</MusicLink>
            }</For></div>
          </Section>
          <Show when={hasPlayerFeature('stationCatalog')}><SavedEntities /><HomeNewReleases /></Show>
        </div>
      </div>
    </Show>
  );
}
