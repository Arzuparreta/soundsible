import type { MenuEvent } from '../../lib/menuEvent';
import { savedEntityAction } from './savedEntityActions';
import { collectionActions, type MusicCollection } from './collectionCommands';
import { type ActionMenuOptions, type MenuAction } from '../../design/ActionMenu';
import { menuIcons } from '../../design/icons';
import { openContextMenu } from '../../lib/contextMenu';
import { api } from '../../lib/api';
import { tracksByIds } from '../lib/catalogTracks';
import { albumDestination, albumMusic, navigateMusic } from '../../lib/musicNavigation';
import { t } from '../../lib/i18n';
import { toast } from '../../lib/toast';
import { coverUrl } from '../../lib/media';
import type { CatalogAlbum, Track } from '../../types/music';
import type { PlaybackContextDescriptor } from '../../lib/playbackQueue';

export interface AlbumMenuContext {
  navigate?: (path: string) => void;
}

/** This record's tracks, in the order the record has them.
 *
 * Asked of the engine rather than filtered out of the library by title: which
 * songs are on a record is the catalog's answer, and matching on a name here is
 * how two records that share one end up playing as a single mixed-up album. */
async function albumTracks(album: CatalogAlbum): Promise<Track[]> {
  try {
    const { track_ids } = await api.getLibraryAlbum(album.id);
    return tracksByIds(track_ids ?? []);
  } catch {
    toast.error(t('searchPanel.noResolve'));
    return [];
  }
}

function albumContext(album: CatalogAlbum): PlaybackContextDescriptor {
  return {
    id: `album:${album.id}`,
    kind: 'album',
    label: album.title,
    cover: album.cover_track_id ? coverUrl(album.cover_track_id, 'thumb') : undefined,
    destination: albumDestination(albumMusic(album)),
  };
}

/** A library album as a collection the shared commands can play. */
export function albumCollection(album: CatalogAlbum): MusicCollection {
  return { title: album.title, context: albumContext(album), songs: async () => ({ tracks: await albumTracks(album) }) };
}

/** The album's collection commands, then go-to-album and bookmark. */
export function albumMenuOptions(album: CatalogAlbum, _ctx: AlbumMenuContext = {}): ActionMenuOptions {
  const list: MenuAction[] = [
    ...collectionActions(albumCollection(album)),
    {
      icon: menuIcons.album(),
      label: t('albumActions.goToAlbum'),
      onSelect: () => navigateMusic(albumDestination(albumMusic(album))),
    },
    savedEntityAction({ kind: 'album', name: album.title, artist: album.album_artist, destination: albumDestination(albumMusic(album)), cover: album.cover_track_id ? coverUrl(album.cover_track_id) : undefined }),
  ];
  return { title: album.title, subtitle: album.album_artist, actions: list };
}

/** Open the album menu. Pass the triggering event to anchor a cursor popover. */
export function openAlbumMenu(album: CatalogAlbum, ctx: AlbumMenuContext = {}, ev?: MenuEvent): void {
  openContextMenu(albumMenuOptions(album, ctx), ev);
}
