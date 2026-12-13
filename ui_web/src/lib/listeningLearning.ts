import type { Track } from '../types/music';
import { forwardListeningDelta, listenedEvent, listeningOutcome, listeningThreshold } from './listeningPolicy.generated';
import { randomId } from './randomId';
import { isPodcastTrack } from './track';

/** Counts real, forward playback time without treating seeks as listening. */
export class ListeningLearning {
  private trackId = '';
  private playSessionId = '';
  private lastPosition: number | null = null;
  private listenedSeconds = 0;
  private emitted = false;
  private outcomeEmitted = false;

  constructor(
    private readonly emit: (event: string, payload: Record<string, unknown>) => void,
    private readonly thresholdSeconds = listeningThreshold,
  ) {}

  update(track: Track | null, position: number, playing: boolean): void {
    const nextId = track?.id ?? '';
    if (nextId !== this.trackId) {
      this.trackId = nextId;
      this.playSessionId = nextId ? randomId() : '';
      this.lastPosition = Number.isFinite(position) ? position : null;
      this.listenedSeconds = 0;
      this.emitted = false;
      this.outcomeEmitted = false;
      return;
    }
    if (!track || !Number.isFinite(position)) return;

    const previous = this.lastPosition;
    this.lastPosition = position;
    if (!playing || previous == null) return;
    // timeupdate cadence is normally <1s. Larger jumps are seeks or a
    // suspended tab catching up and must not manufacture listening.
    const delta = forwardListeningDelta(previous, position);
    if (!delta) return;
    this.listenedSeconds += delta;
    const event = listenedEvent(isPodcastTrack(track), this.listenedSeconds, this.thresholdSeconds);
    if (this.emitted || !event) return;

    this.emitted = true;
    this.emit(event, this.payload(track));
  }

  complete(track: Track | null, duration = track?.duration ?? 0): void {
    this.finish(track, duration, false);
  }

  skip(track: Track | null, duration = track?.duration ?? 0): void {
    this.finish(track, duration, true);
  }

  private finish(track: Track | null, duration: number, skipped: boolean): void {
    if (!track || this.outcomeEmitted || track.id !== this.trackId) return;
    const total = Number(duration || 0);
    const event = listeningOutcome(
      isPodcastTrack(track), track.recommendation?.source ?? '', this.listenedSeconds, total, skipped, this.thresholdSeconds,
    );
    if (!event) return;
    this.outcomeEmitted = true;
    this.emit(event, this.payload(track, total));
  }

  private deezerId(track: Track): string | undefined {
    const direct = (track as { deezer_id?: string }).deezer_id;
    if (direct && /^\d+$/.test(direct)) return direct;
    for (const key of [track.id, track.canonical_identity, track.recommendation?.identity, ...(track.originKeys ?? [])]) {
      const s = key?.trim() ?? '';
      const id = s.startsWith('music:deezer:') ? s.slice(13) : s.startsWith('deezer:') ? s.slice(7) : '';
      if (id && /^\d+$/.test(id)) return id;
    }
    return undefined;
  }

  private payload(track: Track, durationSec = Number(track.duration || 0)): Record<string, unknown> {
    const podcast = isPodcastTrack(track);
    const queueSource = (track as { queueSource?: string }).queueSource;
    const base = {
      title: track.title,
      artist: track.artist,
      album: track.album,
      source: track.recommendation?.source || queueSource || (track.source === 'preview' ? 'preview' : 'library'),
      play_session_id: this.playSessionId || undefined,
      listened_sec: Math.round(this.listenedSeconds),
      duration_sec: durationSec > 0 ? Math.round(durationSec) : undefined,
    };
    return podcast
      ? {
          ...base,
          media_type: 'podcast_episode',
          podcast_feed_id: track.podcast_feed_id,
          podcast_episode_id: track.podcast_episode_guid,
          podcast_show_title: track.artist,
        }
      : {
          ...base,
          media_type: 'music_track',
          track_id: track.id,
          youtube_id: track.youtube_id || (track.source === 'preview' ? track.id : undefined),
          deezer_id: this.deezerId(track),
          deezer_artist_id: track.deezer_artist_id || undefined,
        };
  }
}
