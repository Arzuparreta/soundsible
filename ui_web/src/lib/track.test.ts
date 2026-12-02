import { describe, it, expect } from 'vitest';
import { downloadEvidence, isPodcastTrack, isMusicTrack, podcastEpisodeToTrack, withPodcastEnclosure } from './track';
import { podcastArtworkPath } from './podcastArtwork';
import type { Track } from '../types/music';
import type { PodcastEpisode } from '../types/podcast';

const music: Track = { id: 'm1', title: 'Song', artist: 'A' };

describe('isPodcastTrack / isMusicTrack', () => {
  it('flags downloaded episodes by media_kind', () => {
    const dl: Track = { ...music, media_kind: 'podcast_episode' };
    expect(isPodcastTrack(dl)).toBe(true);
    expect(isMusicTrack(dl)).toBe(false);
  });

  it('flags streamed episodes by podcast_episode_guid', () => {
    const stream: Track = { ...music, source: 'preview', podcast_episode_guid: 'guid-1' };
    expect(isPodcastTrack(stream)).toBe(true);
    expect(isMusicTrack(stream)).toBe(false);
  });

  it('treats plain music tracks (and preview music) as music', () => {
    const previewMusic: Track = { ...music, source: 'preview' };
    expect(isMusicTrack(music)).toBe(true);
    expect(isMusicTrack(previewMusic)).toBe(true);
    expect(isPodcastTrack(music)).toBe(false);
  });
});

describe('podcastEpisodeToTrack', () => {
  const ep: PodcastEpisode = {
    guid: 'ep-guid',
    title: 'Episode 1',
    enclosure_url: 'https://cdn.example/ep1.mp3',
    duration_sec: 1800,
    image: 'https://cdn.example/cover.jpg',
  };

  it('tags the track as a podcast so it stays out of music flows', () => {
    const t = podcastEpisodeToTrack(ep, 'My Show');
    expect(t.media_kind).toBe('podcast_episode');
    expect(t.podcast_episode_guid).toBe('ep-guid');
    expect(t.source).toBe('preview');
    expect(isPodcastTrack(t)).toBe(true);
    expect(t.artist).toBe('My Show');
    expect(t.id).toBe('ep-guid');
  });

  it('keeps the episode artwork when it has its own', () => {
    expect(podcastEpisodeToTrack(ep, 'My Show', 'feed-1', 'https://cdn.example/show.jpg').cover)
      .toBe(podcastArtworkPath('https://cdn.example/cover.jpg'));
  });

  it('falls back to the show artwork, so an episode never plays blank', () => {
    const noArt: PodcastEpisode = { ...ep, image: '' };
    expect(podcastEpisodeToTrack(noArt, 'My Show', 'feed-1', 'https://cdn.example/show.jpg').cover)
      .toBe(podcastArtworkPath('https://cdn.example/show.jpg'));
    expect(podcastEpisodeToTrack(noArt, 'My Show', 'feed-1', null).cover).toBeUndefined();
  });

  it('falls back to the enclosure url when the episode has no guid', () => {
    const noGuid: PodcastEpisode = { ...ep, guid: '' };
    const t = podcastEpisodeToTrack(noGuid);
    expect(t.id).toBe(noGuid.enclosure_url);
    expect(t.podcast_episode_guid).toBe(noGuid.enclosure_url);
    expect(isPodcastTrack(t)).toBe(true);
  });
});

describe('withPodcastEnclosure', () => {
  const localEpisode: Track = {
    id: 'local-ep-1',
    title: 'Episode 1',
    artist: 'My Show',
    media_kind: 'podcast_episode',
    podcast_episode_guid: 'ep-guid',
    podcast_feed_id: 'feed-1',
  };

  it('attaches a safe HTTP(S) enclosure URL without mutating the source track', () => {
    const httpsCopy = withPodcastEnclosure(localEpisode, 'https://cdn.example/ep1.mp3');
    expect(httpsCopy).not.toBe(localEpisode);
    expect(httpsCopy.podcast_enclosure_url).toBe('https://cdn.example/ep1.mp3');
    expect(localEpisode.podcast_enclosure_url).toBeUndefined();

    const httpCopy = withPodcastEnclosure(localEpisode, 'http://10.0.2.2:5097/directory/episode.mp4');
    expect(httpCopy.podcast_enclosure_url).toBe('http://10.0.2.2:5097/directory/episode.mp4');
  });

  it('returns the original track reference when already set or empty', () => {
    const withUrl: Track = { ...localEpisode, podcast_enclosure_url: 'https://cdn.example/existing.mp3' };
    expect(withPodcastEnclosure(withUrl, 'https://cdn.example/other.mp3')).toBe(withUrl);
    expect(withPodcastEnclosure(localEpisode, undefined)).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, null)).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, '')).toBe(localEpisode);
  });

  it('ignores unsafe, credentialed, invalid, or oversized URLs', () => {
    expect(withPodcastEnclosure(localEpisode, 'file:///private/ep1.mp3')).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, 'javascript:alert(1)')).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, 'not a url')).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, 'https://user:pass@cdn.example/ep1.mp3')).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, 'https://user@cdn.example/ep1.mp3')).toBe(localEpisode);
    expect(withPodcastEnclosure(localEpisode, `https://cdn.example/${'a'.repeat(4090)}`)).toBe(localEpisode);
  });
});

describe('downloadEvidence', () => {
  const preview: Track = { id: 'AbCdEfGhIjK', title: 'Song', artist: 'Artist', source: 'preview' };

  it('names the release a catalog song was chosen from', () => {
    expect(downloadEvidence({ ...preview, album: ' Album ', album_artist: 'Artist', musicbrainz_id: 'mbid' }))
      .toEqual({ album: 'Album', album_artist: 'Artist', musicbrainz_id: 'mbid' });
  });

  it('files the song where it sits on the record, and never under an upload date', () => {
    expect(downloadEvidence({ ...preview, album: 'Album', track_number: 3, disc_number: 2, year: 2010 }))
      .toEqual({ album: 'Album', track_number: 3, disc_number: 2, year: 2010 });
    // A video's upload date read as a year, and positions that are not ones.
    expect(downloadEvidence({ ...preview, album: 'Album', track_number: 0, disc_number: 1.5, year: 20101012 }))
      .toEqual({ album: 'Album' });
  });

  it('sends nothing when the preview names no album', () => {
    expect(downloadEvidence(preview)).toBeNull();
    expect(downloadEvidence({ ...preview, album: '  ', album_artist: 'Artist' })).toBeNull();
  });
});
