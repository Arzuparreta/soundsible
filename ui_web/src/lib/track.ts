import type { Track } from '../types/music';
import type { PodcastEpisode } from '../types/podcast';
import { podcastArtworkPath } from './podcastArtwork';

/** Podcast skip-forward / skip-back interval in seconds across all transport controls. */
export { PODCAST_SKIP_SECONDS } from './podcastPolicy.generated';

/**
 * A track is a podcast episode when it carries podcast provenance — either the
 * library `media_kind` marker (set on downloaded episodes) or an episode guid
 * (set on streamed episodes). The music-library surfaces, radio, and the
 * generic playback queue all key off this to keep podcasts out of music flows.
 */
export function isPodcastTrack(track: Pick<Track, 'media_kind' | 'podcast_episode_guid'>): boolean {
  return track.media_kind === 'podcast_episode' || !!track.podcast_episode_guid;
}

/** Inverse of {@link isPodcastTrack}: the track belongs in the music library. */
export function isMusicTrack(track: Pick<Track, 'media_kind' | 'podcast_episode_guid'>): boolean {
  return !isPodcastTrack(track);
}

/**
 * Build a playable preview Track from a podcast episode, tagged as a podcast so
 * the rest of the app treats it correctly: no "save to library", no radio, and
 * no music-queue operations (its stream is a minted token, not a `previewUrl`,
 * so the generic queue cannot re-load it). The id mirrors the episode key used
 * by {@link PodcastShow} so the "now playing" highlight lines up.
 *
 * `showImage` is the artwork of last resort. A streamed episode is a preview
 * track, so `trackCoverUrl` has nothing but `cover` to go on — no engine row to
 * ask — and an episode that carries no art of its own would otherwise reach the
 * player, the queue and the lock screen blank. The show's cover is what a
 * podcast app shows there anyway.
 */
export function podcastEpisodeToTrack(
  ep: PodcastEpisode,
  showTitle?: string,
  feedId?: string,
  showImage?: string | null,
): Track {
  const key = ep.guid || ep.enclosure_url;
  return {
    id: key,
    title: ep.title,
    artist: showTitle ?? '',
    duration: ep.duration_sec,
    cover: podcastArtworkPath(ep.image || showImage),
    source: 'preview',
    media_kind: 'podcast_episode',
    podcast_episode_guid: key,
    podcast_enclosure_url: ep.enclosure_url,
    ...(ep.media_path ? { podcast_media_path: ep.media_path } : {}),
    podcast_feed_id: feedId,
  };
}

/**
 * Attach a safe feed enclosure URL to a downloaded podcast track when the
 * library row lacks one, so resume progress recorded while streaming the
 * episode (including before subscribing) joins the local copy on web and
 * Android.
 */
export function withPodcastEnclosure(track: Track, enclosureUrl?: string | null): Track {
  const candidate = track.podcast_enclosure_url || enclosureUrl;
  if (!candidate || candidate === track.podcast_enclosure_url || candidate.length > 4096) return track;
  try {
    const parsed = new URL(candidate);
    if ((parsed.protocol !== 'http:' && parsed.protocol !== 'https:') || parsed.username || parsed.password) {
      return track;
    }
  } catch {
    return track;
  }
  return { ...track, podcast_enclosure_url: candidate };
}

/** What a download is told about a preview beyond its title and artist. */
export interface DownloadEvidence {
  album: string;
  album_artist?: string;
  track_number?: number;
  disc_number?: number;
  year?: number;
  musicbrainz_id?: string;
}

/**
 * The release a preview names, for the engine to tag the file with.
 *
 * A song chosen from the catalog knows its record: the album, where the song
 * sits on it and when it came out. Without them the file is tagged from the
 * upload — no album, track 1, and the video's upload date for a year. The
 * title and artist travel separately as the item's display fields.
 *
 * Nothing is invented: without an album there is no evidence to send, and a
 * position or year that is not one stays out, within the bounds
 * `/api/catalog/save` keeps.
 */
export function downloadEvidence(track: Track): DownloadEvidence | null {
  const album = track.album?.trim();
  if (!album) return null;
  const evidence: DownloadEvidence = { album };
  const albumArtist = track.album_artist?.trim();
  if (albumArtist) evidence.album_artist = albumArtist;
  const within = (value: number | null | undefined, low: number, high: number) =>
    typeof value === 'number' && Number.isInteger(value) && value >= low && value <= high ? value : undefined;
  const trackNumber = within(track.track_number, 1, 999);
  const discNumber = within(track.disc_number, 1, 99);
  const year = within(track.year, 1000, 9999);
  if (trackNumber) evidence.track_number = trackNumber;
  if (discNumber) evidence.disc_number = discNumber;
  if (year) evidence.year = year;
  if (track.musicbrainz_id) evidence.musicbrainz_id = track.musicbrainz_id;
  return evidence;
}
