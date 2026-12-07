import { createEffect, createSignal, lazy, Show, Suspense, type Component } from 'solid-js';
import { downloadCounts } from '../../stores';
import { isCurrentTrackPodcast, player } from '../../stores/player';
import { communityInUse } from '../lib/communityGate';
import { djErrand } from '../../lib/djErrand';
import { t } from '../../lib/i18n';
import { trackMusic } from '../../lib/musicNavigation';
import { hasPlayerFeature, supportsDestination } from '../../lib/playerPlatform';
import type { ShellProductConfig } from '../../shell/productConfig';
import omniStyles from '../../shell/OmniBar.module.css';
import { ArtistLinks } from './MusicLinks';
import { PodcastSkipIcon } from './PodcastSkipIcon';
import { soundsibleNavigationConfig } from './primaryNavigation';

const DjErrandBanner = lazy(() =>
  import('./DjErrandBanner').then((module) => ({ default: module.DjErrandBanner })),
);

function SoundsibleDjBanner() {
  return (
    <Show when={djErrand()}>
      <Suspense>
        <DjErrandBanner />
      </Suspense>
    </Show>
  );
}

function SoundsibleCommunityBridge() {
  const [bridge, setBridge] = createSignal<Component>();
  createEffect(() => {
    if ((import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY && !hasPlayerFeature('live')) || !communityInUse() || bridge()) return;
    void import('./CommunityBridge').then((module) => setBridge(() => module.CommunityBridge), () => {});
  });
  return <Show when={bridge()} keyed>{(Bridge) => <Bridge />}</Show>;
}

export const soundsibleProductConfig: ShellProductConfig = {
  brand: {
    name: () => t('brand.soundsible'),
    wordmark: () => 'soundsible',
    iconSrc: `${import.meta.env.BASE_URL}icons/icon-192.png`,
  },
  navigation: {
    ...soundsibleNavigationConfig,
    supportsDestination,
    badgeFor: (href) => (href === '/downloads' ? (downloadCounts().active || undefined) : undefined),
  },
  componentsNotice: {
    crossLinkKey: 'classic',
    crossLinkLabel: () => t('components.openClassic'),
  },
  banners: [SoundsibleDjBanner],
  backgroundServices: [SoundsibleCommunityBridge],
  player: {
    modeLabel: () => (player().autoMode.active ? t('autoMode.label') : t('nowPlaying.modeLabel')),
    emptyBar: {
      title: () => t('autoMode.startDj'),
      hint: () => t('autoMode.startDjHint'),
      actionLabel: () => t('autoMode.enter'),
      hidden: () => Boolean(import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY && !hasPlayerFeature('dj')),
      onOpen: () => {
        if (hasPlayerFeature('dj')) player().actions.enterAutoMode();
      },
    },
    renderCoverBadge: () => (
      <Show when={player().autoMode.active}>
        <span class={omniStyles.coverModeBadge} data-omni-mode-badge="" aria-hidden="true">DJ</span>
      </Show>
    ),
    renderMiniSubtitle: (track, { mobile }) => {
      const music = trackMusic(track, 'discover');
      return <ArtistLinks music={mobile ? { ...music, linkable: false } : music} />;
    },
    renderSkipIcon: (opts) => {
      if (!isCurrentTrackPodcast()) return undefined;
      return <PodcastSkipIcon backward={opts.backward} size={opts.size} />;
    },
    loadSurfaceExtensions: () => import('./soundsiblePlayerExtensions').then((m) => m.soundsiblePlayerExtensions),
  },
};
