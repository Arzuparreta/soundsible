import { describe, it, expect } from 'vitest';
import { acquiredMusic, availableLibrary, availableProgram, preferOfflineTracks, type OfflineState } from './offline';
import type { Track } from '../../types/music';
const song = (id: string): Track => ({ id, title: id, artist: 'Artist', album: 'Album' });
const state: OfflineState = { user: null, usedBytes: 100, limitBytes: 1000, playlists: { flight: ['a', 'missing', 'a', 'b'] }, items: [
  { track: song('a'), state: 'ready', bytes: 100, total: 100, error: '' },
  { track: song('b'), state: 'downloading', bytes: 10, total: 100, error: '' },
] };
describe('explicit offline selection', () => {
  it('never silently acquires previews or podcasts', () => {
    expect(acquiredMusic([song('a'), { ...song('A1111111111'), source: 'preview' }, { ...song('pod'), podcast_episode_guid: 'ep' }]).map(t => t.id)).toEqual(['a']);
  });
  it('keeps only complete copies and preserves playlist occurrences', () => {
    expect(availableLibrary(state)).toEqual({ tracks: [song('a')], playlists: { flight: ['a', 'a'] } });
  });
  it('maps selected occurrence through unavailable songs and keeps duplicates', () => {
    expect(availableProgram([song('missing'), song('a'), song('b'), song('a')], 3, state)).toEqual({ tracks: [song('a'), song('a')], index: 1 });
    expect(availableProgram([song('b'), song('a')], 0, state).index).toBe(-1);
  });
  it('prefers local offline copies over remote stream variants even when online', () => {
    const offlineState: OfflineState = {
      ...state,
      items: [
        { track: { ...song('local-1'), item_id: 'item-1', youtube_id: 'Y1111111111' }, state: 'ready', bytes: 100, total: 100, error: '' },
        { track: { ...song('pending-dl'), youtube_id: 'Z2222222222' }, state: 'downloading', bytes: 10, total: 100, error: '' },
      ],
    };
    const previewTrack: Track = { id: 'Y1111111111', title: 'Track 1', artist: 'Artist', source: 'preview', youtube_id: 'Y1111111111' };
    const uncachedPreview: Track = { id: 'Z2222222222', title: 'Track 2', artist: 'Artist', source: 'preview', youtube_id: 'Z2222222222' };
    const pendingTrack: Track = {
      id: 'cat-1', item_id: 'item-1', title: 'Track 1', artist: 'Artist',
      pendingResolve: { catalogItemId: 'cat-1', title: 'Track 1', artist: 'Artist' },
    } as Track;

    const online = preferOfflineTracks([previewTrack, uncachedPreview, pendingTrack], 0, offlineState);
    expect(online.tracks.map(t => [t.id, t.source])).toEqual([
      ['local-1', undefined],
      ['Z2222222222', 'preview'],
      ['local-1', undefined],
    ]);
    expect(online.index).toBe(0);

    const offline = availableProgram([previewTrack, uncachedPreview], 0, offlineState);
    expect(offline.tracks.map(t => t.id)).toEqual(['local-1']);
    expect(offline.index).toBe(0);
  });
});
