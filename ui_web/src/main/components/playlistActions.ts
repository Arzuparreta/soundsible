import { hasPlayerFeature, playerPlatform } from '../../lib/playerPlatform';
import type { MenuEvent } from '../../lib/menuEvent';
import { collectionIndex, resolveCollectionTracks } from '../../lib/collectionIdentity';
import { type ActionMenuOptions } from '../../design/ActionMenu';
import { menuIcons } from '../../design/icons';
import { collectionActions, type MusicCollection } from './collectionCommands';
import { openContextMenu } from '../../lib/contextMenu';
import { openPlaylistCoverPicker } from './CoverPicker';
import { actions, state, musicLibrary } from '../../stores';
import { promptDialog } from '../../lib/prompt';
import { confirmDialog } from '../../lib/confirm';
import { savedFromTrack } from '../../lib/saved';
import { isPodcastTrack } from '../../lib/track';
import { toast } from '../../lib/toast';
import { songStatus } from '../lib/songStatus';
import type { Track } from '../../types/music';
import { t } from '../../lib/i18n';
import { playlistContext } from '../../lib/playbackContext';

export interface PlaylistMenuHooks {
  /** Called with the new name after a successful rename (e.g. to update the route). */
  onRenamed?: (newName: string) => void;
  /** Called after the playlist is deleted (e.g. to navigate away). */
  onDeleted?: () => void;
  /** Offered where the playlist's songs can be put in a new order. */
  onEdit?: () => void;
}

/** Resolve a playlist's track ids to library tracks (in order). */
export function playlistTracks(name: string): Track[] {
  const ids = state.playlists[name] ?? [];
  const byId = collectionIndex(state.collectionItems ?? musicLibrary());
  return resolveCollectionTracks(ids, byId);
}

/** Partition non-downloaded songs in a list into device offline preparation and remote downloads. */
export function pendingPlaylistDownloads(tracks: readonly Track[]): { offline: Track[]; remote: Track[] } {
  const platform = playerPlatform();
  const offline: Track[] = [];
  const remote: Track[] = [];
  for (const track of tracks) {
    if (isPodcastTrack(track) || track.unavailable) continue;
    if (platform?.offlineStatus) {
      if (track.source !== 'preview') {
        const status = platform.offlineStatus(track);
        if (status === 'none' || status === 'error') offline.push(track);
        continue;
      }
      const holding = songStatus(() => savedFromTrack(track).keys).holding;
      if (holding === 'unsaved' || holding === 'streaming') remote.push(track);
      continue;
    }
    const holding = songStatus(() => savedFromTrack(track).keys).holding;
    if (holding === 'unsaved' || holding === 'streaming') remote.push(track);
  }
  return { offline, remote };
}

/** Queue every non-downloaded song in a playlist for offline/local download. */
export async function downloadAllPlaylistTracks(name: string): Promise<void> {
  const { offline, remote } = pendingPlaylistDownloads(playlistTracks(name));
  const total = offline.length + remote.length;
  if (!total) {
    toast.info(t('playlistActions.alreadyDownloaded'));
    return;
  }
  const platform = playerPlatform();
  if (offline.length && platform?.prepareOffline) {
    await platform.prepareOffline(offline);
  } else if (offline.length && platform?.offlineActions) {
    const prepare = platform.offlineActions(offline).find(action => !action.disabled && !action.selected);
    prepare?.onSelect();
  }
  for (const track of remote) {
    const entry = savedFromTrack(track);
    if (songStatus(() => entry.keys).holding === 'unsaved') actions.toggleSaved(entry);
    void actions.downloadSaved(entry);
  }
  toast.success(t('playlistActions.downloadQueued', { count: total }));
}

/** A playlist as a collection the shared commands can play. */
export function playlistCollection(name: string): MusicCollection {
  return {
    title: name,
    get context() { return playlistContext(name, playlistTracks(name), state.librarySettings); },
    songs: () => ({ tracks: playlistTracks(name) }),
  };
}

/** Play / rename / duplicate / change-cover / delete menu definition for a playlist. */
export function playlistMenuOptions(name: string, hooks: PlaylistMenuHooks = {}): ActionMenuOptions {
  const tracks = playlistTracks(name);
  const { offline, remote } = pendingPlaylistDownloads(tracks);
  const pendingCount = offline.length + remote.length;
  return {
    title: name,
    actions: [
      ...collectionActions(playlistCollection(name)),
      ...(tracks.length > 0 ? [{
        icon: menuIcons.download(),
        label: t('playlistActions.downloadAll'),
        disabled: pendingCount === 0,
        onSelect: () => void downloadAllPlaylistTracks(name),
      }] : []),
      ...(hooks.onEdit ? [{ icon: menuIcons.edit(), label: t('musicExplorer.edit'), onSelect: hooks.onEdit }] : []),
      {
        icon: menuIcons.rename(),
        label: t('playlistActions.rename'),
        onSelect: async () => {
          const next = await promptDialog({ title: t('playlistActions.renameTitle'), initial: name, confirmLabel: t('playlistActions.renameConfirm') });
          if (next && (await actions.renamePlaylist(name, next))) hooks.onRenamed?.(next.trim());
        },
      },
      { icon: menuIcons.duplicate(), label: t('playlistActions.duplicate'), onSelect: () => void actions.duplicatePlaylist(name) },
      ...(hasPlayerFeature('playlistCover') ? [{ icon: menuIcons.cover(), label: t('playlistActions.changeCover'), onSelect: () => openPlaylistCoverPicker(name) }] : []),
      {
        icon: menuIcons.trash(),
        label: t('playlistActions.deleteList'),
        danger: true,
        onSelect: async () => {
          const ok = await confirmDialog({
            title: t('playlistActions.deleteTitle'),
            message: t('playlistActions.deleteMsg', { name }),
            confirmLabel: t('playlistActions.deleteConfirm'),
            danger: true,
          });
          if (ok && await actions.deletePlaylist(name)) {
            hooks.onDeleted?.();
          }
        },
      },
    ],
  };
}

/** Open the playlist menu. Pass the triggering event to anchor a cursor popover. */
export function openPlaylistMenu(name: string, hooks: PlaylistMenuHooks = {}, ev?: MenuEvent): void {
  openContextMenu(playlistMenuOptions(name, hooks), ev);
}

export async function createPlaylistDialog(): Promise<string | null> {
  const name = await promptDialog({ title: t('playlists.new'), placeholder: t('playlists.newPlaceholder'), confirmLabel: t('playlists.newConfirm') });
  return name && await actions.createPlaylist(name) ? name.trim() : null;
}
