import { lazy, Show, Suspense } from 'solid-js';
import { isSavedTrack } from '../../stores';
import { isCurrentTrackPodcast, player } from '../../stores/player';
import { hasPlayerFeature } from '../../lib/playerPlatform';
import { trackMusic } from '../../lib/musicNavigation';
import { savedFromTrack } from '../../lib/saved';
import { futureEntries } from '../../lib/playbackQueue';
import { communityHostActive } from '../lib/communityGate';
import { deferredComponent } from '../../lib/deferredComponent';
import { t } from '../../lib/i18n';
import type { AutoModePanelId } from '../lib/autoModeLayout';
import { Control } from '../../design/Control';
import { KaraokeMicIcon } from '../../design/icons';
import { ProgressRing } from '../../design/ProgressRing';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import type { ShellPlayerSurfaceExtensions, ShellSecondaryModeConfig } from '../../shell/productConfig';
import playerSurfaceStyles from '../../shell/PlayerSurface.module.css';
import nowPlayingStyles from '../../shell/NowPlaying.module.css';
import trackListStyles from '../../shell/PlayerTrackList.module.css';
import { AlbumLink, ArtistLinks } from './MusicLinks';
import { CollectionButton } from './CollectionButton';
import { FavouriteButton } from './FavouriteButton';
import { openMetadataEditor } from './MetadataEditor';
import { MusicListRow } from './MusicListRow';
import { openPlaylistPicker } from './PlaylistPicker';
import { buildTrackMenu, openTrackMenu } from './trackActions';
import { recoverAutoMode, recoverLyricsPanel } from './nowPlayingRecovery';

const AutoMode = deferredComponent<Parameters<typeof import('./AutoMode').AutoMode>[0]>(
  async () => ({ default: (await import('./playerViews')).AutoMode }),
  async () => ({ default: await recoverAutoMode() }),
  playerSurfaceStyles.autoLoading,
);

const CompactLyrics = deferredComponent<NonNullable<Parameters<typeof import('./LyricsPanel').LyricsPanel>[0]>>(
  async () => ({ default: (await import('./playerViews')).LyricsPanel }),
  async () => ({ default: await recoverLyricsPanel() }),
  playerSurfaceStyles.autoLoading,
);

const StageLyricsLoader = lazy(() => import('./playerViews').then((m) => ({ default: m.LyricsPanel })));
const LiveRoomPanel = lazy(() => import('./LiveRoomPanel').then((m) => ({ default: m.LiveRoomPanel })));

function StageLyrics() {
  return (
    <Suspense
      fallback={(
        <div class={nowPlayingStyles.lyricsPending}>
          <ProgressRing size={22} label={t('lyricsPanel.loading')} />
        </div>
      )}
    >
      <StageLyricsLoader variant="stage" />
    </Suspense>
  );
}

const djSecondaryMode: ShellSecondaryModeConfig = {
  id: 'dj',
  tabLabel: () => t('autoMode.label'),
  badge: 'BETA',
  stageLabel: () => t('autoMode.panel.stage'),
  available: () => !isCurrentTrackPodcast(),
  active: () => player().autoMode.active,
  onEnter: () => player().actions.enterAutoMode(),
  onExit: () => player().actions.exitAutoMode(),
  panel: (p) => (
    <AutoMode
      panel={p.panel as AutoModePanelId}
      onPanelChange={(panel) => p.onPanelChange(panel)}
      surfaceOpen={p.surfaceOpen}
      panelsReady={p.panelsReady}
    />
  ),
  listPanelId: 'route',
  listLabel: () => t('autoMode.panel.route'),
  listCount: () => futureEntries(player().playback.queue, player().playback.index).length,
  compactLabel: () => t('autoMode.mobile.controls'),
};

export const soundsiblePlayerExtensions: ShellPlayerSurfaceExtensions = {
  get secondaryMode() {
    return hasPlayerFeature('dj') ? djSecondaryMode : undefined;
  },
  auxiliaryPanel: {
    available: () => hasPlayerFeature('lyrics') && !isCurrentTrackPodcast(),
    label: () => t('nowPlaying.showLyrics'),
    activeLabel: () => t('nowPlaying.showCover'),
    compactLabel: () => t('nowPlaying.lyricsLabel'),
    loadingLabel: () => t('lyricsPanel.loading'),
    icon: () => <KaraokeMicIcon size={18} />,
    renderDesktop: () => <StageLyrics />,
    renderCompact: () => <CompactLyrics />,
  },
  renderStageMeta: (track) => {
    const music = trackMusic(track, 'discover');
    return (
      <>
        <h1 class={nowPlayingStyles.title} title={track.title}>{track.title}</h1>
        <p class={nowPlayingStyles.byline}>
          <ArtistLinks class={nowPlayingStyles.artist} music={music} />
          <Show when={music.linkable !== false && track.album?.trim()}>
            <span class={nowPlayingStyles.bylineSeparator} aria-hidden="true">·</span>
            <AlbumLink class={nowPlayingStyles.album} music={music} />
          </Show>
        </p>
      </>
    );
  },
  renderStageInfoActions: (track) => {
    const podcast = isCurrentTrackPodcast();
    return (
      <>
        <Show when={!podcast}>
          <CollectionButton
            entry={savedFromTrack(track)}
            class={`${nowPlayingStyles.actBtn} ${nowPlayingStyles.collectionAction}`}
            hideOwned
            tooltip
          />
        </Show>
        <Show when={!podcast && isSavedTrack(track)}>
          <span class={nowPlayingStyles.favouriteAction}>
            <FavouriteButton favourite={savedFromTrack(track)} class={nowPlayingStyles.actBtn} tooltip />
          </span>
        </Show>
      </>
    );
  },
  openStageTrackMenu: (track) => {
    openTrackMenu(track, {
      music: trackMusic(track, 'discover'),
      onAddToPlaylist: openPlaylistPicker,
      onEditMetadata: openMetadataEditor,
      onPlayOnDevice: openPlayOnDevice,
    });
  },
  buildTrackMenu: (track, opts) =>
    buildTrackMenu(track, {
      music: trackMusic(track, 'discover'),
      auto: opts.auto,
      onAddToPlaylist: openPlaylistPicker,
      onEditMetadata: openMetadataEditor,
      onPlayOnDevice: openPlayOnDevice,
    }),
  queueAlternateView: {
    available: () => communityHostActive(),
    label: () => t('live.chat'),
    render: () => <LiveRoomPanel compact />,
  },
  renderQueueEntryRow: (rowProps) => (
    <MusicListRow
      playback
      title={rowProps.entry.title}
      subtitle={rowProps.entry.artist}
      music={rowProps.entry.music}
      seed={rowProps.entry.id}
      cover={rowProps.entry.cover}
      index={rowProps.entry.position}
      disabled={rowProps.disabled || rowProps.editing}
      entry={rowProps.entry.entry}
      onActivate={rowProps.entry.onActivate}
      onMenu={rowProps.entry.menu || rowProps.entry.onMove || rowProps.entry.onCarry ? rowProps.onOpenMenu : undefined}
      editing={rowProps.editing}
      editControls={(
        <>
          <Control data-edit-command="up" aria-label={t('musicList.moveUp')} disabled={!rowProps.entry.canMoveUp} onClick={() => rowProps.onMove(-1)}>↑</Control>
          <Control data-edit-command="down" aria-label={t('musicList.moveDown')} disabled={!rowProps.entry.canMoveDown} onClick={() => rowProps.onMove(1)}>↓</Control>
          <Control data-edit-command="done" aria-label={t('musicList.done')} onClick={() => rowProps.onEditingChange(false)}>✓</Control>
        </>
      )}
    />
  ),
  renderQueueEntrySubtitle: (entry) => (
    <ArtistLinks class={trackListStyles.artist} music={entry.music ?? { artist: entry.artist, view: 'library' }} />
  ),
  onFirstOpen: () => {
    void import('./playerViews').catch(() => {});
  },
};
