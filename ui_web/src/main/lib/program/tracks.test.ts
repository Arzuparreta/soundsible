import { expect, it } from 'vitest';
import { programTrack, queueTrack } from './tracks';
import type { Track } from '../../../types/music';
const episode = { id: 'episode-guid', title: 'Episode', artist: 'Show', media_kind: 'podcast_episode', source: 'preview', podcast_enclosure_url: 'https://example.com/episode' } as Track;
it('distinguishes podcast proxy identity from preview video identity', () => {
  expect(programTrack(episode)).toMatchObject({ source: 'podcast', mediaKind: 'podcast_episode', enclosure: episode.podcast_enclosure_url, id: 'episode-guid' });
  expect(programTrack({ ...episode, source: undefined })).toMatchObject({ source: 'local', mediaKind: 'podcast_episode' });
});
it('refuses a missing or non-http enclosure before replacing a program', () => {
  expect(programTrack({ ...episode, podcast_enclosure_url: undefined })).toBeNull();
  expect(programTrack({ ...episode, podcast_enclosure_url: 'file:///private' })).toBeNull();
});

it('keeps the station Media path alongside the enclosure used for podcast progress', () => {
  const mediaPath = '/api/v1/media/episode:signed';
  const row = programTrack({ ...episode, podcast_media_path: mediaPath });
  expect(row).toMatchObject({ mediaPath, enclosure: episode.podcast_enclosure_url });
  expect(queueTrack(row!)).toMatchObject({ podcast_media_path: mediaPath });
});

it('keeps an unresolved catalogue identity in the native queue until playback', () => {
  const pending = { id: 'deezer:track:7', title: 'Song', artist: 'Artist', pendingResolve: { catalogItemId: 'deezer:track:7', title: 'Song', artist: 'Artist' } };
  expect(programTrack(pending)).toMatchObject({ source: 'pending', id: pending.id, pendingResolve: pending.pendingResolve });
  const invalid = { ...pending, pendingResolve: { ...pending.pendingResolve, title: '' } };
  expect(programTrack(invalid)).toBeNull();
  expect(queueTrack(programTrack(pending)!)).toMatchObject({ source: 'preview', pendingResolve: pending.pendingResolve });
});

it('hands the native queue the record and the place on it, and nothing that is not one', () => {
  const song = { id: 'AbCdEfGhIjK', title: 'Song', artist: 'Artist', album: 'Album', source: 'preview' } as Track;
  expect(programTrack({ ...song, album_artist: 'Artist', track_number: 3, disc_number: 1, year: 2001 }))
    .toMatchObject({ album_artist: 'Artist', track_number: 3, disc_number: 1, year: 2001 });
  expect(programTrack({ ...song, track_number: 0, disc_number: 1.5, year: 20101012 }))
    .toMatchObject({ track_number: undefined, disc_number: undefined, year: undefined });
});

it('files a queued stream under the record it was queued with', () => {
  const entry = { source: 'preview', id: 'A1111111111', title: 'Song', artist: 'Artist', album: 'Discovery',
    album_artist: 'Daft Punk', track_number: 3, disc_number: 1, year: 2001 } as const;
  // A stream saved from search knows another release; the queue's wins, whole.
  const saved = { id: 'A1111111111', title: 'Song', artist: 'Artist', album: 'Song (Single)', track_number: 1, source: 'preview' } as Track;
  expect(queueTrack(entry, saved)).toMatchObject({ album: 'Discovery', album_artist: 'Daft Punk', track_number: 3, disc_number: 1, year: 2001 });
  // Queued without a record, the saved one stands.
  expect(queueTrack({ ...entry, album: undefined }, saved)).toMatchObject({ album: 'Song (Single)', track_number: 1 });
  // A file the library holds keeps its own tags.
  const owned = { id: 'abc', title: 'Song', artist: 'Artist', album: 'Other', track_number: 7 } as Track;
  expect(queueTrack({ ...entry, source: 'local', id: 'abc' }, owned)).toBe(owned);
  expect(queueTrack(entry)).toMatchObject({ id: 'A1111111111', source: 'preview', album: 'Discovery', track_number: 3 });
});

it('preserves artwork cover URLs across programTrack and queueTrack for previews, podcasts, and pending items', () => {
  const preview = { id: 'AbCdEfGhIjK', title: 'Preview', artist: 'Artist', source: 'preview' as const, cover: 'https://i.ytimg.com/vi/AbCdEfGhIjK/hqdefault.jpg' } as Track;
  const programPreview = programTrack(preview)!;
  expect(programPreview.cover).toBe(preview.cover);
  expect(queueTrack(programPreview).cover).toBe(preview.cover);

  const podcast = { ...episode, cover: '/api/podcasts/artwork?url=https%3A%2F%2Fexample.com%2Fart.jpg' } as Track;
  const programPodcast = programTrack(podcast)!;
  expect(programPodcast.cover).toBe(podcast.cover);
  expect(queueTrack(programPodcast).cover).toBe(podcast.cover);

  const pending = { id: 'deezer:track:7', title: 'Song', artist: 'Artist', cover: 'https://cdn-images.dzcdn.net/images/cover/abc/500x500-000000-80-0-0.jpg', pendingResolve: { catalogItemId: 'deezer:track:7', title: 'Song', artist: 'Artist' } } as Track;
  const programPending = programTrack(pending)!;
  expect(programPending.cover).toBe(pending.cover);
  expect(queueTrack(programPending).cover).toBe(pending.cover);
});
