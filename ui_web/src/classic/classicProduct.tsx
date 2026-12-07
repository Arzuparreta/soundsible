import { t } from '../lib/i18n';
import type { ShellProductConfig } from '../shell/productConfig';
import type { Track } from '../types/music';
import { ct } from './i18n';
import { classicNavigationConfig } from './navigation';
import { classicSettingsConfig } from './classicSettings';

function renderClassicMiniTitle(track: Track) {
  const heading = track.workTitle && track.movementLabel && track.workTitle !== track.movementLabel
    ? `${track.workTitle} — ${track.movementLabel}`
    : track.title;
  return <span>{heading}</span>;
}

function renderClassicMiniSubtitle(track: Track) {
  return <span>{track.performersSummary || track.composer || track.artist}</span>;
}

export const classicProductConfig: ShellProductConfig = {
  brand: {
    name: () => ct('app.title'),
    wordmark: () => ct('app.title'),
    iconSrc: `${import.meta.env.BASE_URL}icons/classic-icon.svg`,
  },
  navigation: classicNavigationConfig,
  settings: classicSettingsConfig,
  componentsNotice: {
    crossLinkKey: 'main',
    crossLinkLabel: () => t('components.openMain'),
  },
  player: {
    modeLabel: () => ct('player.modeLabel'),
    emptyBar: {
      title: () => ct('player.nothingPlaying'),
      hint: () => ct('home.subheading'),
      actionLabel: () => ct('home.openSearch'),
      onOpen: () => {
        window.location.hash = '/search';
      },
    },
    renderMiniTitle: renderClassicMiniTitle,
    renderMiniSubtitle: (track) => renderClassicMiniSubtitle(track),
    loadSurfaceExtensions: () => import('./classicPlayer').then((m) => m.classicPlayerExtensions),
  },
};
