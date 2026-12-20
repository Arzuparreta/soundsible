import { describe, expect, it, vi } from 'vitest';
import { createAutoOfflineDownloads } from './autoOfflineDownloads';
import type { OfflineItem } from './offline';
import type { Track } from '../../types/music';

function localTrack(overrides: Partial<Track> = {}): Track & Record<string, unknown> {
  return {
    id: 'local-1',
    title: 'Song One',
    artist: 'Artist One',
    youtube_id: 'yt123456789',
    ...overrides,
  } as Track & Record<string, unknown>;
}

describe('createAutoOfflineDownloads', () => {
  it('prepares newly completed server downloads started on Android', () => {
    const prepare = vi.fn();
    const tracker = createAutoOfflineDownloads({
      enabled: () => true,
      existingItems: () => [],
      prepare,
    });

    tracker.track({ queueIds: ['dl-1'], keys: ['yt:yt123456789'] });
    tracker.onDownloadEvent({ id: 'dl-2', status: 'completed', track: localTrack({ id: 'other', youtube_id: 'yt999999999' }) });
    expect(prepare).not.toHaveBeenCalled();

    const completed = localTrack();
    tracker.onDownloadEvent({ id: 'dl-1', status: 'completed', track: completed, video_id: 'yt123456789' });
    expect(prepare).toHaveBeenCalledExactlyOnceWith([completed]);
  });

  it('ignores preview tracks and skips songs already prepared or queued', () => {
    const prepare = vi.fn();
    const items: OfflineItem[] = [{ track: localTrack({ id: 'already' }), state: 'ready', bytes: 100, total: 100, error: '' }];
    const tracker = createAutoOfflineDownloads({
      enabled: () => true,
      existingItems: () => items,
      prepare,
    });

    tracker.track({ queueIds: ['dl-prev', 'dl-ready'], keys: ['yt:prev', 'yt:already'] });
    tracker.onDownloadEvent({ id: 'dl-prev', status: 'completed', track: localTrack({ id: 'prev', source: 'preview' }) });
    tracker.onDownloadEvent({ id: 'dl-ready', status: 'completed', track: localTrack({ id: 'already' }) });
    expect(prepare).not.toHaveBeenCalled();
  });

  it('respects the autoOffline toggle when disabled', () => {
    let autoOffline = true;
    const prepare = vi.fn();
    const tracker = createAutoOfflineDownloads({
      enabled: () => autoOffline,
      existingItems: () => [],
      prepare,
    });

    tracker.track({ queueIds: ['dl-1'], keys: ['yt:yt123456789'] });
    autoOffline = false;
    tracker.onDownloadEvent({ id: 'dl-1', status: 'completed', track: localTrack() });
    expect(prepare).not.toHaveBeenCalled();
  });

  it('defers foreground service preparation while backgrounded and reconciles on resume/library sync', () => {
    let visible = false;
    const prepare = vi.fn();
    const tracker = createAutoOfflineDownloads({
      enabled: () => true,
      canStartNow: () => visible,
      existingItems: () => [],
      prepare,
    });

    tracker.track({ queueIds: ['dl-1'], keys: ['yt:yt123456789'] });
    tracker.onDownloadEvent({ id: 'dl-1', status: 'completed', track: localTrack() });
    expect(prepare).not.toHaveBeenCalled();

    const arrived = localTrack();
    tracker.reconcileLibrary([arrived]);
    expect(prepare).not.toHaveBeenCalled();

    visible = true;
    tracker.reconcileLibrary([arrived]);
    expect(prepare).toHaveBeenCalledExactlyOnceWith([arrived]);
  });

  it('drops failed downloads and clears pending items on account reset', () => {
    const prepare = vi.fn();
    const tracker = createAutoOfflineDownloads({
      enabled: () => true,
      existingItems: () => [],
      prepare,
    });

    tracker.track({ queueIds: ['dl-fail'], keys: ['yt:fail'] });
    tracker.onDownloadEvent({ id: 'dl-fail', status: 'failed' });
    tracker.reconcileLibrary([localTrack({ id: 'fail-id', youtube_id: 'fail' })]);
    expect(prepare).not.toHaveBeenCalled();

    tracker.track({ queueIds: ['dl-2'], keys: ['yt:reset'] });
    tracker.clear();
    tracker.onDownloadEvent({ id: 'dl-2', status: 'completed', track: localTrack({ id: 'reset-id', youtube_id: 'reset' }) });
    expect(prepare).not.toHaveBeenCalled();
  });
});
