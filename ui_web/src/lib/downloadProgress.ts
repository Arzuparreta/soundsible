import type { DownloadQueueItem } from '../types/download';

/** The part of a queue row a progress indicator reads. */
export type DownloadState = Pick<DownloadQueueItem, 'status' | 'phase' | 'progress_percent'>;

/** A download a surface is still arranging (a catalog match, a version to
 * choose) before the queue has a row for it: it can only say "working on it". */
export const ARRANGING_DOWNLOAD: DownloadState = { status: 'pending' };

/** What the engine reported of a download, as a whole percent from 0 to 100,
 * or null while it has not said (pending, or a source with no known size). */
export function downloadPercent(item: Pick<DownloadQueueItem, 'progress_percent'>): number | null {
  const raw = Number(item.progress_percent);
  return item.progress_percent != null && Number.isFinite(raw) ? Math.min(100, Math.max(0, raw)) : null;
}

/** How much of a counted download has arrived, from 0 to 1: tracks of an
 * album, bytes of an offline file. Null while there is nothing to count. */
export function countedFraction(done: number, total: number): number | null {
  return total > 0 ? Math.min(1, Math.max(0, done / total)) : null;
}

/**
 * How full a download's ring is, from 0 to 1, or null when it can only say
 * "working on it". A file being processed or waiting for the library to list
 * it has every byte already, so it shows a full ring rather than falling back
 * to the spinner it started with.
 */
export function downloadFraction(item: DownloadState): number | null {
  if (item.status === 'completed' || item.phase === 'processing') return 1;
  if (item.status !== 'downloading') return null;
  const percent = downloadPercent(item);
  return percent == null ? null : percent / 100;
}
