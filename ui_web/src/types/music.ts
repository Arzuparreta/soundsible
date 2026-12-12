export interface Track {
  artwork_scope?: string;
  artwork_revision?: string;
  artwork_width?: number;
  artwork_height?: number;
  /** Stable musical element in the account; id identifies the playback source. */
  item_id?: string;
  /** A playlist can still reference a song that was removed from the library. */
  in_library?: false;
  can_remove_download?: boolean;
  unavailable?: boolean;
  id: string;
  title: string;
  artist: string;
  /** The display credit is an uploader, not a musical performer. */
  artist_is_channel?: boolean;
  source_title?: string;
  source_artist?: string;
  artist_id?: string;
  album_id?: string;
  deezer_artist_id?: string;
  deezer_album_id?: string;
  /** Ordered performers when the source provided real structured credits. */
  artists?: string[] | null;
  album?: string;
  album_artist?: string | null;
  /** Where the song sits on its record. */
  track_number?: number | null;
  disc_number?: number | null;
  disc_total?: number | null;
  is_compilation?: boolean;
  year?: number | null;
  genre?: string | null;
  duration?: number;
  youtube_id?: string | null;
  /** Graph node that discovered this song. Playback may use a better upload. */
  discovery_youtube_id?: string | null;
  /** Trust/timeline class of the YouTube upload currently being played. */
  playback_source_kind?: string | null;
  canonical_identity?: string | null;
  media_kind?: string | null;
  podcast_episode_guid?: string | null;
  /** Original enclosure URL retained only for token refresh during recovery. */
  podcast_enclosure_url?: string | null;
  podcast_media_path?: string;
  podcast_feed_id?: string | null;
  podcast_rss_url?: string | null;
  isrc?: string | null;
  musicbrainz_id?: string | null;
  audio_quality?: 'unknown' | 'lossy' | 'lossless';
  /** Bytes on disk, and the bitrate the encoder was asked for. What has to
   * cross the network is the first one — on a 24-bit FLAC they differ by a lot,
   * which is exactly when it matters. See `lib/linkQuality.ts`. */
  file_size?: number;
  bitrate?: number;
  /** When this song joined the library, naive UTC ISO-8601 — from the engine
   * for a file, from the saved entry for a song that streams. The one field
   * "recently added" is allowed to be built on; see `lib/libraryOrder.ts`. */
  added_at?: string | null;
  /** EBU R128 integrated loudness, measured once by the engine. Absent until
   * the file has been measured, which is what keeps an unmeasured track at
   * unity gain instead of guessing. */
  loudness_lufs?: number | null;
  /** True peak in dBFS, from the same pass. The player refuses any part of a
   * boost that would push this past the output ceiling. */
  loudness_peak_dbtp?: number | null;
  cover?: string;
  source?: 'preview';
  /** Identity keys of the row this track was resolved from (see
   * `lib/playbackIdentity.ts`). Set when a catalog row resolves into a playable
   * video, so the row keeps recognising itself as "playing" even though the two
   * share no id. Library tracks never carry it. */
  originKeys?: string[];
  /** Present only when a recommendation surface created this playable item. */
  recommendation?: RecommendationContext;
  /** Atomic playback-unit identity (C1): movements of one recording of a work
   * share `unitId` so shuffle, queue edits, and loudness treat them as one unit. */
  unitId?: string;
  unitIndex?: number;
  unitTotal?: number;
  unitLabel?: string;
  attaccaNext?: boolean;
  composer?: string;
  workTitle?: string;
  workId?: string;
  recordingId?: string;
  movementLabel?: string;
  catalogueNumber?: string;
  performersSummary?: string;
  sourceKind?: string;
  sourceWarning?: string;
  verified?: boolean;
}

/**
 * A song in your library that is not (or not only) a file.
 *
 * Identity is the `keys` set (see `lib/playbackIdentity.ts`), never a single id
 * — a song changes id at every hop, so storing one would mean the entry
 * survives exactly one of them. The rest is a snapshot: enough to render and
 * stream the song when the library has never heard of it.
 *
 * `favourite` is the mark the heart sets. It is a property *of* a saved song,
 * which is why saving and marking cannot be the same act.
 */
export interface SavedEntry {
  item_id?: string;
  keys: string[];
  title?: string;
  artist?: string;
  album?: string;
  /** The record the song is on, and its place there: what a download of a
   * saved song that is not a file yet is filed under. */
  album_artist?: string;
  track_number?: number;
  disc_number?: number;
  year?: number;
  duration?: number;
  thumbnail?: string;
  recording_ambiguous?: boolean;
  favourite?: boolean;
  /** When the song joined the library — the same date its file carries once
   * downloaded, decided by the engine (`shared/library_dates.py`). */
  added_at?: string | null;
  /** When the mark went on; absent while it is off. Never moves `added_at`. */
  favourited_at?: string | null;
}

export interface RecommendationContext {
  identity: string;
  source: 'discover' | 'radio' | 'auto_mode' | 'autoplay' | 'podcast';
  reason?: string;
  reason_code?: string;
  discovery_youtube_id?: string;
}

export interface RichLyricSegment {
  /** Start time in milliseconds. */
  t: number;
  /** End time in milliseconds. */
  e: number;
  /** Segment text (syllable or word; trailing space marks a word boundary). */
  x: string;
}

export interface RichLyricLine {
  t: number;
  e: number;
  bg?: boolean;
  s: RichLyricSegment[];
}

export interface RichSyncedLyrics {
  granularity: 'syllable' | 'word';
  lines: RichLyricLine[];
  dur?: number | null;
}

export interface LyricsResponse {
  status: 'pending' | 'ready' | 'not_found' | 'unavailable';
  synced: string | null;
  /** Optional word/syllable-synced lines from Phase 2 enrichment. */
  rich_synced?: RichSyncedLyrics | null;
  plain: string | null;
  instrumental: boolean;
  cached: boolean;
  pending?: boolean;
  /** Phase 2 background enrichment is in flight; the panel may poll once or twice. */
  enriching?: boolean;
  /** The timed lines can be followed as they are: the upload's timeline is the
   * album's, and the recording is as long as the one they were timed for. */
  timing_safe?: boolean;
  /** Seconds of the recording the timed lines were written against. */
  synced_duration?: number | null;
  /** A listener's correction: the lines sit this much later in this audio. */
  offset_ms?: number | null;
  /** Who supplied the rendered lines; lrc.red's terms ask for a credit linking to it. */
  provider?: 'lrclib' | 'lrc.red' | 'netease' | null;
}

export interface SearchResult {
  id: string;
  /** The song title; the server strips an upload's "(Official Video)" etc. */
  title: string;
  channel?: string;
  /** The performer the server read out of the upload, when it could. */
  artist?: string;
  /** `artist` is only the channel's name: there was nothing better to read. */
  artist_is_channel?: boolean;
  duration?: number;
  thumbnail?: string;
  recommendation_identity?: string;
  recommendation_source?: string;
  reason?: string;
  reason_code?: string;
}

export type CatalogItemType = 'library_track' | 'track' | 'artist' | 'album' | 'playlist';

export interface CatalogActionState {
  in_library?: boolean;
  playable?: boolean;
  downloadable?: boolean;
  needs_resolution?: boolean;
}

export interface CatalogItem {
  item_id?: string | null;
  id: string;
  type: CatalogItemType;
  source: string;
  title: string;
  subtitle?: string;
  artist?: string;
  album?: string;
  duration?: number;
  cover?: string;
  popularity?: number;
  track_id?: string | null;
  external_ids?: Record<string, string | number | boolean | null | undefined>;
  attribution_url?: string;
  recording_ambiguous?: boolean;
  action_state?: CatalogActionState;
  raw?: Partial<Track> & Record<string, unknown>;
}

export interface CatalogSection {
  id: string;
  /** How the section wants to be drawn. Absent on responses predating the contract. */
  layout?: 'hero' | 'rows' | 'grid' | 'grid_round';
  item_ids: string[];
  /** Pre-cap member count, for "see all N" without a second request. */
  total?: number;
}

export interface CatalogSearchResponse {
  query: string;
  interpreted_as?: string | null;
  generated_at?: number;
  cached?: boolean;
  /** Id of the row confident enough to lead the page, or null when none is. */
  top_result?: string | null;
  items: CatalogItem[];
  sections: CatalogSection[];
  partial_failures?: Array<{ source: string; error: string }>;
}

export interface CatalogResolveResponse {
  item_id?: string;
  status?: 'resolved' | 'failed' | string;
  video_id?: string;
  confidence?: number;
  confidence_level?: string;
  confidence_reason?: string;
  best?: Record<string, unknown>;
  candidates?: Array<Record<string, unknown>>;
  reason?: string;
}

export interface CatalogSaveResponse {
  status?: 'queued' | 'needs_review' | 'failed' | string;
  queue_id?: string;
  video_id?: string;
  confidence?: number;
  confidence_level?: string;
  confidence_reason?: string;
  candidates?: Array<Record<string, unknown>>;
  reason?: string;
}

export type PlaylistMap = Record<string, string[]>;

export interface LibrarySettings {
  playlist_ids?: Record<string, string>;
  playlist_order?: string[];
  playlist_covers?: Record<string, string>;
}

export interface ArtistCandidate {
  deezer_id: string;
  name: string;
  picture: string;
  nb_fans: number;
  nb_album?: number;
}

/** A release on an artist's page. Deezer's artist/<id>/albums rows carry no
 * track count, so none is exposed here; `record_type` is what separates the
 * albums rail from the singles/EPs rail. */
export interface AlbumSummary {
  deezer_id: string;
  title: string;
  cover: string;
  year?: number | null;
  release_date?: string;
  record_type?: string;
}

export interface ArtistSummary {
  deezer_id: string;
  name: string;
  picture: string;
  nb_fans: number;
}

export interface ArtistProfile {
  name: string;
  resolved: boolean;
  deezer_id?: string | null;
  metadata?: { name: string; picture: string; nb_fans: number };
  candidates: ArtistCandidate[];
  top_tracks: CatalogItem[];
  albums: AlbumSummary[];
  singles_eps: AlbumSummary[];
  latest_release?: AlbumSummary | null;
  related_artists: ArtistSummary[];
  in_library: boolean;
  partial_failures?: Array<{ source: string; error: string }>;
  cached: boolean;
  generated_at?: number;
}

/**
 * An entity from the engine's normalized catalog (`/api/library/albums`,
 * `/api/library/artists`).
 *
 * Not to be confused with `AlbumSummary` / `ArtistSummary`, which describe
 * something on Deezer that may not exist here. These are records this library
 * actually holds, identified the way the engine identifies them — so two
 * records sharing a title are two ids, and a compilation is credited to Various
 * Artists rather than to whoever happened to be its first guest.
 */
export interface CatalogAlbum {
  id: string;
  title: string;
  album_artist: string;
  album_artist_id?: string | null;
  year?: number | null;
  genre?: string | null;
  is_compilation: boolean;
  track_count: number;
  duration: number;
  /** The album's opening track — the same artwork `/rest` serves for it. */
  cover_track_id?: string | null;
}

export interface CatalogArtist {
  id: string;
  name: string;
  track_count: number;
  album_count: number;
  cover_track_id?: string | null;
}

export interface CatalogGenre {
  name: string;
  song_count: number;
  album_count: number;
}

export interface CatalogYear {
  year: number;
  album_count: number;
  track_count: number;
}

export interface AlbumProfile {
  reconciliation_needed?: boolean;
  title: string;
  artist: string;
  artists?: string[];
  artist_deezer_id?: string | null;
  cover: string;
  year?: number | null;
  release_date?: string;
  label?: string;
  duration?: number;
  record_type?: string;
  genre?: string;
  tracklist: CatalogItem[];
  more_by_artist?: AlbumSummary[];
  /** The Deezer record the page settled on, when the link only named it. */
  deezer_id?: string | null;
  in_library: boolean;
  resolved: boolean;
  partial_failures?: Array<{ source: string; error: string }>;
  cached: boolean;
  generated_at?: number;
}
