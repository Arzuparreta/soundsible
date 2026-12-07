import { t } from '../lib/i18n';
import type { ShellProductConfig } from '../shell/productConfig';
import type { Track } from '../types/music';
import { classicBrand } from './brand';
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
  brand: classicBrand,
  navigation: classicNavigationConfig,
  settings: classicSettingsConfig,
  componentsNotice: {
    crossLinkKey: 'main',
    crossLinkLabel: () => t('components.openMain'),
  },
  player: {
    modeLabel: () => ct('player.modeLabel'),
    emptyBar: {
      title: () => t('nowPlaying.nothingPlaying'),
      hint: () => ct('app.subtitle'),
      actionLabel: () => ct('nav.search'),
      onOpen: () => {
        window.location.hash = '/search';
      },
    },
    renderMiniTitle: renderClassicMiniTitle,
    renderMiniSubtitle: (track) => renderClassicMiniSubtitle(track),
    loadSurfaceExtensions: () => import('./classicPlayer').then((m) => m.classicPlayerExtensions),
  },
};
