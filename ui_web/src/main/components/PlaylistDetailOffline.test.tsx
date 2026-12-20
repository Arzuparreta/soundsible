import { createSignal } from 'solid-js';
import { fireEvent, render, screen } from '@solidjs/testing-library';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Track } from '../../types/music';
import type { OfflineCommand, OfflineState } from '../mobile/offline';

Object.defineProperty(HTMLElement.prototype, 'offsetWidth', { configurable: true, get: () => 400 });
Object.defineProperty(HTMLElement.prototype, 'offsetHeight', { configurable: true, get: () => 560 });

const removeFromPlaylist = vi.fn().mockResolvedValue(undefined);
const executeOffline = vi.fn<(cmd: OfflineCommand) => Promise<void>>().mockResolvedValue(undefined);

const downloadedTrack: Track = {
  id: 't-ready',
  title: 'Ready Track',
  artist: 'Artist A',
  album: 'Album 1',
  duration: 200,
};
const missingTrack: Track = {
  id: 't-missing',
  title: 'Missing Track',
  artist: 'Artist B',
  album: 'Album 2',
  duration: 210,
};

const [offlineState, setOfflineState] = createSignal<OfflineState | null>(null);

vi.mock('@solidjs/router', () => ({
  useParams: () => ({ name: 'Road%20Trip' }),
  useNavigate: () => vi.fn(),
  A: (props: { children: unknown; href: string }) => <a href={props.href}>{props.children as never}</a>,
}));

vi.mock('../../stores', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../stores')>();
  return {
    ...actual,
    state: {
      ...actual.state,
      loading: false,
      playlists: { 'Road Trip': ['t-ready', 't-missing'] },
      collectionItems: null,
      librarySettings: {},
      downloads: { queue: [], isProcessing: false, logs: [] },
    },
    actions: {
      ...actual.actions,
      removeFromPlaylist: (...args: unknown[]) => removeFromPlaylist(...args),
    },
    musicLibrary: () => [downloadedTrack, missingTrack],
    isPlayingTrack: () => false,
    isSavedKeys: () => false,
    ownedTrackForKeys: (keys: string[]) => (keys.includes('lib:t-ready') ? downloadedTrack : missingTrack),
    downloadForKeys: () => undefined,
  };
});

vi.mock('../../stores/player', () => ({
  player: () => ({
    playback: { isLoading: false, currentTrack: null },
    autoMode: { active: false },
    actions: { playFrom: vi.fn() },
  }),
}));

vi.mock('../../lib/playerPlatform', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../../lib/playerPlatform')>();
  return {
    ...actual,
    hasPlayerFeature: () => true,
    playerPlatform: () => ({
      origin: () => 'https://example.invalid',
      clientAlbums: () => undefined,
      share: vi.fn().mockResolvedValue(true),
      copy: vi.fn().mockResolvedValue(true),
      remote: () => false,
      remoteName: () => '',
      remoteUnreachable: () => false,
      can: () => true,
      pending: () => false,
      about: () => <span />,
      offlineActions: (tracks: Track[]) => offlineActions(tracks, offlineState, executeOffline, () => 1),
      offlineStatus: (track: Track) => trackOfflineState(track, offlineState()),
      prepareOffline: async (tracks: Track[]) => {
        await executeOffline({ action: 'prepare', tracks, playlists: {} });
      },
    }),
  };
});

import PlaylistDetail from '../routes/PlaylistDetail';
import { offlineActions, trackOfflineState } from '../mobile/OfflineManager';
import { OverlayOutlet } from '../../lib/overlay';

describe('PlaylistDetail offline download indicator and removal', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    setOfflineState({
      user: { id: 'u1', username: 'u1', display_name: 'User', role: 'member', has_password: true },
      usedBytes: 100,
      limitBytes: 1000,
      playlists: { 'Road Trip': ['t-ready', 't-missing'] },
      items: [{ track: downloadedTrack, state: 'ready', bytes: 100, total: 100, error: '' }],
    });
  });

  it('shows a download icon only for songs not yet downloaded offline and removes offline downloads without deleting from the playlist', async () => {
    render(() => (
      <>
        <PlaylistDetail />
        <OverlayOutlet />
      </>
    ));

    expect(screen.queryByRole('button', { name: 'Download Ready Track' })).toBeNull();
    const missingBtn = await screen.findByRole('button', { name: 'Download Missing Track' });
    expect(missingBtn).toHaveAttribute('data-playlist-download-status', 'missing');

    fireEvent.click(missingBtn);
    expect(executeOffline).toHaveBeenCalledWith({
      action: 'prepare',
      tracks: [missingTrack],
      playlists: {},
    });

    const moreButtons = screen.getAllByRole('button', { name: 'More options' });
    fireEvent.click(moreButtons[0]);

    const removeOfflineBtn = await screen.findByRole('button', { name: 'Remove from this device' });
    fireEvent.click(removeOfflineBtn);

    expect(executeOffline).toHaveBeenCalledWith({ action: 'remove', ids: ['t-ready'] });
    expect(removeFromPlaylist).not.toHaveBeenCalled();
  });
});
