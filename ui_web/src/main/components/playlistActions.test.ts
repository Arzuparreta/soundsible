import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '../../types/music';

const prepareOffline = vi.fn<(tracks: Track[]) => Promise<void>>().mockResolvedValue(undefined);
const downloadSaved = vi.fn().mockResolvedValue(undefined);
const toggleSaved = vi.fn();

const readyTrack: Track = { id: 'ready-1', title: 'Ready Song', artist: 'Artist A', album: 'Album 1' };
const missingLocal: Track = { id: 'local-2', title: 'Missing Offline', artist: 'Artist B', album: 'Album 2' };
const missingPreview: Track = { id: 'YT111111111', title: 'Missing Remote', artist: 'Artist C', source: 'preview', youtube_id: 'YT111111111' };

let mockTracks: Track[] = [];
let mockOfflineStatuses = new Map<string, 'ready' | 'queued' | 'downloading' | 'error' | 'none'>();
let withAndroidPlatform = true;

vi.mock('../../stores', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../stores')>();
  return {
    ...actual,
    state: {
      ...actual.state,
      playlists: { Commute: ['ready-1', 'local-2', 'YT111111111'] },
      collectionItems: null,
      librarySettings: {},
      downloads: { queue: [], isProcessing: false, logs: [] },
    },
    actions: {
      ...actual.actions,
      downloadSaved: (...args: unknown[]) => downloadSaved(...args),
      toggleSaved: (...args: unknown[]) => toggleSaved(...args),
    },
    musicLibrary: () => mockTracks,
    ownedTrackForKeys: (keys: string[]) => (keys.includes('lib:ready-1') || keys.includes('lib:local-2') ? readyTrack : undefined),
    downloadForKeys: () => undefined,
    isSavedKeys: (keys: string[]) => keys.includes('lib:ready-1') || keys.includes('lib:local-2'),
  };
});

vi.mock('../../stores/player', () => ({
  player: () => ({
    playback: { isLoading: false, currentTrack: null },
    autoMode: { active: false },
    actions: {},
  }),
}));

vi.mock('../../lib/playerPlatform', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../lib/playerPlatform')>();
  return {
    ...actual,
    hasPlayerFeature: () => true,
    playerPlatform: () => (withAndroidPlatform ? {
      origin: () => 'https://example.invalid',
      clientAlbums: () => undefined,
      offlineActions: () => [],
      offlineStatus: (track: Track) => mockOfflineStatuses.get(track.id) ?? 'none',
      prepareOffline,
      share: vi.fn().mockResolvedValue(true),
      copy: vi.fn().mockResolvedValue(true),
      remote: () => false,
      remoteName: () => '',
      remoteUnreachable: () => false,
      can: () => true,
      pending: () => false,
      about: () => null,
    } : undefined),
  };
});

import { playlistMenuOptions } from './playlistActions';

describe('playlistActions Download all', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    withAndroidPlatform = true;
    mockTracks = [readyTrack, missingLocal, missingPreview];
    mockOfflineStatuses = new Map([
      ['ready-1', 'ready'],
      ['local-2', 'none'],
    ]);
  });

  it('queues only non-downloaded songs from the playlist overflow menu', async () => {
    const menu = playlistMenuOptions('Commute');
    const downloadAll = menu.actions?.find((action) => action.label === 'Download all');
    expect(downloadAll).toBeDefined();
    expect(downloadAll?.disabled).toBe(false);

    downloadAll?.onSelect();
    await Promise.resolve();

    expect(prepareOffline).toHaveBeenCalledTimes(1);
    expect(prepareOffline).toHaveBeenCalledWith([missingLocal]);
    expect(toggleSaved).toHaveBeenCalledTimes(1);
    expect(downloadSaved).toHaveBeenCalledWith(expect.objectContaining({ title: 'Missing Remote' }));
  });

  it('disables Download all when every song in the playlist is already downloaded', () => {
    mockOfflineStatuses = new Map([
      ['ready-1', 'ready'],
      ['local-2', 'ready'],
    ]);
    mockTracks = [readyTrack, missingLocal];

    const menu = playlistMenuOptions('Commute');
    const downloadAll = menu.actions?.find((action) => action.label === 'Download all');
    expect(downloadAll?.disabled).toBe(true);
  });
});
