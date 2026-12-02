import { createSignal, type JSX } from 'solid-js';
import type { MenuAction } from '../components/ActionMenu';
import type { CatalogAlbum, Track } from '../types/music';
import type { ShareableTrack } from './share';
import type { MigrationJob } from './migrationApi';

export interface PlayerPlatform {
  openDevices?(): void;
  changeServer?(): void;
  openOffline?(): void;
  editMetadata?(track: Track): void;
  offlineActions(tracks: Track[]): MenuAction[];
  chooseImport?(signal: AbortSignal): Promise<{ job: MigrationJob; created: boolean } | undefined>;
  origin(): string;
  offlineOnly(): boolean;
  offlineAlbums(): CatalogAlbum[];
  /** A device-owned collection, independent of the connected client's offline cache. */
  localCollection?: { albums(): CatalogAlbum[]; importAudio(): void };
  librarySwitch?: { label: () => string; hint: () => string; select: () => Promise<void> };
  share(track: ShareableTrack): Promise<boolean>;
  copy(value: string, sensitive?: boolean): Promise<boolean>;
  remote(): boolean;
  remoteName(): string;
  remoteUnreachable(): boolean;
  can(command: string): boolean;
  pending(): boolean;
  /** Settings → About: this app's build and the station it is connected to. */
  about(): JSX.Element;
}

export const [playerPlatform, setPlayerPlatform] = createSignal<PlayerPlatform>();

// Only hosts that bundle a private catalog can supply this adapter.
export const localCollection = () => import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY ? playerPlatform()?.localCollection : undefined;
export function supportsDestination(href: string): boolean {
  return !localCollection() || ['/', '/songs', '/albums', '/artists', '/favourites', '/playlists', '/settings'].includes(href);
}
