import { createSignal, type JSX } from 'solid-js';
import type { MenuAction } from '../design/ActionMenu';
import type { CatalogAlbum, Track } from '../types/music';
import type { ShareableTrack } from './share';
import type { MigrationJob } from './migrationApi';

type PlayerFeature = 'stationCatalog' | 'podcasts' | 'downloads' | 'live' | 'dj' | 'radio' | 'autoplay'
  | 'lyrics' | 'remote' | 'share' | 'metadata' | 'playlistCover' | 'playlistOrder';

export interface OfflineDownloadRequest {
  queueIds?: readonly string[];
  keys?: readonly string[];
}

export interface PlayerPlatform {
  openDevices?(): void;
  changeServer?(): void;
  openOffline?(): void;
  autoOffline?(): boolean;
  setAutoOffline?(enabled: boolean): Promise<void>;
  trackOfflineDownload?(request: OfflineDownloadRequest): void;
  editMetadata?(track: Track): void;
  offlineActions(tracks: Track[]): MenuAction[];
  offlineStatus?(track: Track): 'ready' | 'queued' | 'downloading' | 'error' | 'none';
  prepareOffline?(tracks: Track[]): Promise<void>;
  chooseImport?(signal: AbortSignal): Promise<{ job: MigrationJob; created: boolean } | undefined>;
  origin(): string;
  /** A client-side catalog, either the phone's collection or the station's offline view. */
  clientAlbums(): CatalogAlbum[] | undefined;
  /** Missing means the full station experience. Capabilities are independent of connectivity. */
  features?: ReadonlySet<PlayerFeature>;
  bottomDestinations?: readonly string[];
  importAudio?(): void;
  coverUrl?(id: string): string;
  librarySwitch?: { label: () => string; hint: () => string; select: () => Promise<void> };
  share(track: ShareableTrack): Promise<boolean>;
  copy(value: string, sensitive?: boolean): Promise<boolean>;
  remote(): boolean;
  remoteName(): string;
  remoteTarget?(): string | null;
  remoteUnreachable(): boolean;
  can(command: string): boolean;
  pending(): boolean;
  /** Settings → About: this app's build and the station it is connected to. */
  about(): JSX.Element;
}

export const [playerPlatform, setPlayerPlatform] = createSignal<PlayerPlatform>();

export const hasPlayerFeature: (feature: PlayerFeature) => boolean = import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY
  ? feature => playerPlatform()?.features?.has(feature) ?? true
  : () => true;

const destinationFeatures: Record<string, PlayerFeature> = {
  '/bookmarks': 'stationCatalog', '/search': 'stationCatalog',
  '/podcasts': 'podcasts', '/live': 'live', '/downloads': 'downloads',
};
export function supportsDestination(href: string): boolean {
  if (!import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY) return true;
  const feature = destinationFeatures[href];
  return !feature || hasPlayerFeature(feature);
}
