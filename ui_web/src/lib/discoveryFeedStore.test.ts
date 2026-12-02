import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  getDiscoveryMusicFeed: vi.fn(),
  currentUserKey: 'u1',
}));

vi.mock('./api', () => ({
  api: {
    getDiscoveryMusicFeed: mocks.getDiscoveryMusicFeed,
  },
}));

vi.mock('./session', () => ({
  userKey: (suffix: string) => `${mocks.currentUserKey}:${suffix}`,
}));

import { dispatchDiscoveryFeedReady } from './discoveryEvents';
import {
  discoveryBrowseSections,
  discoveryError,
  discoveryFeed,
  discoveryLoading,
  discoveryRefreshing,
  discoveryTrackShelves,
  dismissDiscoveryArtist,
  dismissDiscoveryItem,
  refreshDiscoveryFeed,
  resetDiscoveryFeed,
  restoreDiscoveryArtist,
  restoreDiscoveryItem,
  retainDiscoveryFeed,
} from './discoveryFeedStore';

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
const shelfItemIds = () => discoveryTrackShelves().flatMap((shelf) => shelf.items.map((item) => item.id));
const VISIT_GAP_MS = 10 * 60_000;
/** Let pending promises run without waiting on (fake) timers. */
const settle = () => vi.advanceTimersByTimeAsync(0);

/** A one-song feed; the song id doubles as what the assertions look for. */
function feedOf(id: string, extra: Record<string, unknown> = {}) {
  return {
    cached: true,
    revalidating: false,
    generated_at: Number(id.replace(/\D/g, '')) || 1,
    sections: [{ id: 's1', title: 'S1', item_ids: [id] }],
    items: [{ id, type: 'track', source: 'deezer', title: id, artist: 'A' }],
    ...extra,
  };
}

describe('discoveryFeedStore', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    mocks.currentUserKey = 'u1';
    mocks.getDiscoveryMusicFeed.mockReset();
    resetDiscoveryFeed();
  });

  afterEach(() => {
    resetDiscoveryFeed();
    vi.useRealTimers();
  });

  it('fetches once for screens mounted together and shares their sections', async () => {
    mocks.getDiscoveryMusicFeed.mockResolvedValueOnce({
      sections: [
        { id: 'more_like_a', title: 'More like A', item_ids: ['deezer:1', 'deezer:2', 'local:1'] },
        { id: 'more_like_b', title: 'More like B', item_ids: ['youtube:yt1', 'deezer:2'] },
      ],
      browse_sections: [
        { id: 'discover_artists', title: 'Artists', kind: 'artists', items: [{ id: 'ar:1', type: 'artist', title: 'Band A' }] },
      ],
      items: [
        { id: 'deezer:1', type: 'track', source: 'deezer', title: 'First', artist: 'Artist 1' },
        { id: 'deezer:2', type: 'track', source: 'deezer', title: 'Second', artist: 'Artist 2' },
        { id: 'youtube:yt1', type: 'track', source: 'youtube', title: 'Third', artist: 'Artist 3' },
        { id: 'local:1', type: 'library_track', source: 'library', title: 'Local Song', artist: 'Artist 4', track_id: 't1' },
      ],
    });

    retainDiscoveryFeed();
    retainDiscoveryFeed();
    await vi.waitFor(() => expect(discoveryLoading()).toBe(false));

    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(1);
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledWith(expect.any(AbortSignal), false);
    expect(discoveryBrowseSections().map((s) => s.id)).toEqual(['discover_artists']);
    expect(discoveryTrackShelves().map((s) => s.id)).toEqual(['more_like_a', 'more_like_b']);
    expect(discoveryFeed().sections).toHaveLength(2);
  });

  it('replaces the quick first build with the full build the engine pushes', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1', { cached: false, revalidating: true }))
      .mockResolvedValueOnce(feedOf('deezer:2'));

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    expect(discoveryRefreshing()).toBe(true);

    dispatchDiscoveryFeedReady({ limit: 10 });
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:2']));
    expect(discoveryRefreshing()).toBe(false);
  });

  it('never replaces a shown feed with a pushed one; the next visit shows it', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1', { revalidating: true }))
      .mockResolvedValueOnce(feedOf('deezer:2'))
      .mockResolvedValue(feedOf('deezer:2'));

    const release = retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    // A stale feed is a complete feed: its rebuild is for the next visit.
    expect(discoveryRefreshing()).toBe(false);

    dispatchDiscoveryFeedReady({ limit: 10 });
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2));
    await settle();
    expect(shelfItemIds()).toEqual(['deezer:1']);

    // Back from an artist page: the same visit, the same feed.
    release();
    const back = retainDiscoveryFeed();
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(3));
    expect(shelfItemIds()).toEqual(['deezer:1']);

    // Opened again after the gap: a new visit, shown at once from the buffer.
    back();
    vi.advanceTimersByTime(VISIT_GAP_MS);
    retainDiscoveryFeed();
    expect(shelfItemIds()).toEqual(['deezer:2']);
  });

  it('keeps the feed pushed while Discover was closed for the next visit', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1'))
      .mockResolvedValue(feedOf('deezer:2'));

    const release = retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    release();

    dispatchDiscoveryFeedReady({ limit: 10 });
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2));
    await settle();
    vi.advanceTimersByTime(VISIT_GAP_MS);
    retainDiscoveryFeed();
    expect(shelfItemIds()).toEqual(['deezer:2']);
  });

  it('shows a personalised feed on the next mount when the shown one was cold', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1', { needs_seed: true }))
      .mockResolvedValue(feedOf('deezer:2'));

    const release = retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    dispatchDiscoveryFeedReady({ limit: 10 });
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2));
    await settle();
    expect(shelfItemIds()).toEqual(['deezer:1']);

    release();
    retainDiscoveryFeed();
    expect(shelfItemIds()).toEqual(['deezer:2']);
  });

  it('keeps the shown feed during Refresh until the engine pushes the rebuilt one', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1'))
      .mockResolvedValueOnce(feedOf('deezer:1', { revalidating: true }))
      .mockResolvedValueOnce(feedOf('deezer:3'));

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));

    refreshDiscoveryFeed();
    expect(discoveryRefreshing()).toBe(true);
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2));
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenNthCalledWith(2, expect.any(AbortSignal), true);
    await settle();
    expect(shelfItemIds()).toEqual(['deezer:1']);
    expect(discoveryRefreshing()).toBe(true);

    dispatchDiscoveryFeedReady({ limit: 10 });
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:3']));
    expect(discoveryRefreshing()).toBe(false);
  });

  it('polls a few times when the push never comes, then shows the newest feed', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1'))
      .mockResolvedValue(feedOf('deezer:2', { revalidating: true }));

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    refreshDiscoveryFeed();
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2));

    for (let poll = 0; poll < 3; poll += 1) {
      await vi.advanceTimersByTimeAsync(15_000);
      expect(shelfItemIds()).toEqual(['deezer:1']);
    }
    await vi.advanceTimersByTimeAsync(15_000);
    await vi.waitFor(() => expect(discoveryRefreshing()).toBe(false));
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(6);
    expect(shelfItemIds()).toEqual(['deezer:2']);
    expect(discoveryError()).toBe(false);

    await vi.advanceTimersByTimeAsync(60_000);
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(6);
  });

  it('ignores the Home New releases push', async () => {
    mocks.getDiscoveryMusicFeed.mockResolvedValue(feedOf('deezer:1'));
    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));

    dispatchDiscoveryFeedReady({ reason: 'new_releases', generated_at: 999 });
    await settle();
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(1);
  });

  it('does not flag an error on the shown feed when a background fetch fails', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1'))
      .mockRejectedValueOnce(new Error('offline'));

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    dispatchDiscoveryFeedReady({ limit: 10 });
    await vi.waitFor(() => expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2));
    await settle();
    expect(discoveryError()).toBe(false);
    expect(shelfItemIds()).toEqual(['deezer:1']);
  });

  it('replaces a feed that failed to load with the next one', async () => {
    mocks.getDiscoveryMusicFeed
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce(feedOf('deezer:1'));

    const release = retainDiscoveryFeed();
    await vi.waitFor(() => expect(discoveryError()).toBe(true));
    release();
    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    expect(discoveryError()).toBe(false);
  });

  it('synchronizes dismiss and restore across track shelves', async () => {
    mocks.getDiscoveryMusicFeed.mockResolvedValueOnce({
      sections: [{ id: 's1', title: 'S1', item_ids: ['deezer:1', 'deezer:2'] }],
      items: [
        { id: 'deezer:1', type: 'track', source: 'deezer', title: 'One', artist: 'A' },
        { id: 'deezer:2', type: 'track', source: 'deezer', title: 'Two', artist: 'B' },
      ],
    });

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1', 'deezer:2']));

    dismissDiscoveryItem('deezer:1');
    expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:2']);
    expect(shelfItemIds()).toEqual(['deezer:2']);

    restoreDiscoveryItem('deezer:1');
    expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:1', 'deezer:2']);
    expect(shelfItemIds()).toEqual(['deezer:1', 'deezer:2']);

    vi.useRealTimers();
    await flush();
  });

  it('hides all rows and browse cards by a dismissed artist (folding accents) and restores them on undo', async () => {
    mocks.getDiscoveryMusicFeed.mockResolvedValueOnce({
      sections: [
        { id: 's1', title: 'S1', item_ids: ['deezer:1', 'deezer:2', 'deezer:3'] },
      ],
      browse_sections: [
        {
          id: 'artists',
          items: [
            { id: 'deezer:artist:1', type: 'artist', title: 'Blue Öyster Cult', artist: 'Blue Öyster Cult' },
            { id: 'deezer:artist:2', type: 'artist', title: 'Thin Lizzy', artist: 'Thin Lizzy' },
          ],
        },
        {
          id: 'albums',
          items: [
            { id: 'deezer:album:1', type: 'album', title: 'Fire of Unknown Origin', artist: 'Blue Oyster Cult' },
          ],
        },
      ],
      items: [
        { id: 'deezer:1', type: 'track', source: 'deezer', title: 'Reaper', artist: 'Blue Öyster Cult' },
        { id: 'deezer:2', type: 'track', source: 'deezer', title: 'Burnin', artist: 'Blue Oyster Cult' },
        { id: 'deezer:3', type: 'track', source: 'deezer', title: 'Jailbreak', artist: 'Thin Lizzy' },
      ],
    });

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1', 'deezer:2', 'deezer:3']));

    dismissDiscoveryArtist('Blue Oyster Cult');
    expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:3']);
    expect(shelfItemIds()).toEqual(['deezer:3']);
    expect(discoveryBrowseSections().map((s) => s.id)).toEqual(['artists']);
    expect(discoveryBrowseSections()[0].items.map((i) => i.title)).toEqual(['Thin Lizzy']);

    restoreDiscoveryArtist('Blue Öyster Cult');
    expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:1', 'deezer:2', 'deezer:3']);
    expect(discoveryBrowseSections().map((s) => s.id)).toEqual(['artists', 'albums']);

    vi.useRealTimers();
    await flush();
  });

  it('dismisses collaboration tracks by structured artists array and clears dismissedArtists on refresh and reset', async () => {
    mocks.getDiscoveryMusicFeed.mockResolvedValue({
      sections: [{ id: 's1', title: 'S1', item_ids: ['deezer:1', 'deezer:2'] }],
      items: [
        {
          id: 'deezer:1',
          type: 'track',
          source: 'deezer',
          title: 'Get Lucky',
          artist: 'Daft Punk, Pharrell Williams',
          artists: ['Daft Punk', 'Pharrell Williams'],
        },
        { id: 'deezer:2', type: 'track', source: 'deezer', title: 'Happy', artist: 'Pharrell Williams' },
      ],
    });

    retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1', 'deezer:2']));

    dismissDiscoveryArtist('Daft Punk');
    expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:2']);

    // A refreshed feed is rebuilt without what was dismissed, so the store stops hiding it.
    refreshDiscoveryFeed();
    await vi.waitFor(() => expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:1', 'deezer:2']));

    dismissDiscoveryArtist('Daft Punk');
    expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:2']);
    resetDiscoveryFeed();
    retainDiscoveryFeed();
    await vi.waitFor(() => expect(discoveryTrackShelves()[0].items.map((i) => i.id)).toEqual(['deezer:1', 'deezer:2']));

    vi.useRealTimers();
    await flush();
  });

  it('starts from nothing when the active user key changes', async () => {
    mocks.getDiscoveryMusicFeed
      .mockResolvedValueOnce(feedOf('deezer:1'))
      .mockResolvedValueOnce(feedOf('deezer:2'));

    const release = retainDiscoveryFeed();
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:1']));
    release();

    mocks.currentUserKey = 'u2';
    retainDiscoveryFeed();
    expect(shelfItemIds()).toEqual([]);
    await vi.waitFor(() => expect(shelfItemIds()).toEqual(['deezer:2']));
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2);
  });

  it('ignores a release from before resetDiscoveryFeed', async () => {
    mocks.getDiscoveryMusicFeed.mockResolvedValue(feedOf('deezer:1'));

    const staleRelease = retainDiscoveryFeed();
    await vi.waitFor(() => expect(discoveryLoading()).toBe(false));

    resetDiscoveryFeed();
    const freshRelease = retainDiscoveryFeed();
    await vi.waitFor(() => expect(discoveryLoading()).toBe(false));

    // The pre-reset closure must not end the post-reset visit.
    staleRelease();
    retainDiscoveryFeed();
    expect(mocks.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2);
    freshRelease();
  });
});
