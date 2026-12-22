import type { SavedEntity } from './savedEntities';
import { ApiError, request } from './http';
import { contractHeaders } from './contract';
import type { SyncDocument } from './generated/syncContract';
import type { WorkReference } from './http';
import type { DownloadEvidence } from './track';
export { request, setUnauthorizedHandler, ApiError } from './http';
import type {
  ListeningPlanIntent,
  ListeningPlanProfile,
  ListeningPlanResponse,
  DjPlanResponse,
  DjRouteKind,
  DjPlacementResponse,
  DjRepairResponse,
  DjTransitionResponse,
  DjPlacementsResponse,
} from './generated/djContract';
export type {
  ListeningPlanIntent,
  ListeningPlanProfile,
  DjMetricCoverage,
  DjTransitionPlan,
  ListeningPlanItem,
  ListeningPlanResponse,
  DjPlanResponse,
  DjRouteKind,
  DjPlacementResponse,
  DjRepairResponse,
  DjAnalysis,
  DjPlacementItem,
  DjRepairItem,
  DjTransitionResponse,
  DjRequestStatus,
  DjPlacementsResponse,
} from './generated/djContract';
import type {
  CatalogAlbum,
  CatalogItem,
  CatalogArtist,
  CatalogGenre,
  CatalogResolveResponse,
  CatalogSaveResponse,
  CatalogSearchResponse,
  CatalogYear,
  SavedEntry,
  Track,
  PlaylistMap,
  LibrarySettings,
  SearchResult,
  ArtistProfile,
  AlbumProfile,
  LyricsResponse,
} from '../types/music';
import type { PodcastSubscription, PodcastEpisode } from '../types/podcast';
import type { DownloadQueueItem } from '../types/download';
import type { PlaybackSessionSnapshot } from './playbackSession';
import type { MigrationJob } from './migrationApi';

/** What `/api/library/saved/set` takes at once. */
const SAVED_BATCH = 500;

export interface ArtistDiscography {
  artist: string;
  deezer_id: string;
  releases: Array<{ deezer_id: string; title: string; record_type: string; year?: number | null; track_ids: string[] }>;
  tracklist: CatalogItem[];
  /** Releases whose listing could not be read. */
  partial_failures: string[];
  /** The catalogue ran past what one collection holds. */
  truncated: boolean;
}

function savedEntityResponse(response: { entities: SavedEntity[] }): SavedEntity[] {
  if (!Array.isArray(response.entities)) throw new Error('Invalid saved entities response');
  return response.entities;
}

export interface SubsonicAccess {
  username: string;
  configured: boolean;
  created_at: string | null;
  last_used_at: string | null;
  last_client: string | null;
}

export interface LibraryScanStatus {
  scan_id: string | null;
  state: 'idle' | 'queued' | 'scanning' | 'completed' | 'failed';
  discovered: number;
  processed: number;
  added: number;
  updated: number;
  unchanged: number;
  failed: number;
  started_at: string | null;
  finished_at: string | null;
  error: string | null;
}

export interface PreviewPreparation {
  artwork?: { url: string; width: number; height: number };
  state: 'cold' | 'pending' | 'streamable' | 'ready' | 'unavailable';
  reason?: string;
  retry_after?: number;
  downloaded_bytes?: number;
  total_bytes?: number;
  progress?: number;
  buffered_seconds?: number;
  eta_seconds?: number;
}

export interface DownloadItem {
  source_type: string;
  song_str: string;
  video_id: string;
  display_title?: string;
  display_artist?: string;
  thumbnail_url?: string;
  duration_sec?: number;
  metadata_evidence?: DownloadEvidence | null;
  /** Identity keys of the song being downloaded (see `lib/playbackIdentity.ts`).
   * A saved song carries its entry's keys, so the file joins that song — and
   * keeps the day it was saved — rather than arriving as a new one. */
  identity_keys?: string[];
}

interface RawResult {
  id?: string;
  videoId?: string;
  video_id?: string;
  title?: string;
  channel?: string;
  uploader?: string;
  artist?: string;
  artist_is_channel?: boolean;
  duration?: number;
  thumbnail?: string;
  recommendation_identity?: string;
  recommendation_source?: string;
  reason?: string;
  reason_code?: string;
}

function normalizeResult(r: RawResult): SearchResult {
  return {
    id: r.id ?? r.videoId ?? r.video_id ?? '',
    title: r.title ?? '',
    channel: r.channel ?? r.uploader ?? r.artist,
    artist: r.artist,
    artist_is_channel: r.artist_is_channel,
    duration: typeof r.duration === 'number' ? r.duration : undefined,
    thumbnail: r.thumbnail,
    recommendation_identity: r.recommendation_identity,
    recommendation_source: r.recommendation_source,
    reason: r.reason,
    reason_code: r.reason_code,
  };
}

export interface DiscoveryActionState {
  in_library?: boolean;
  saved?: boolean;
  playable?: boolean;
  downloadable?: boolean;
  needs_resolution?: boolean;
}

export interface DiscoveryFeedItem {
  id: string;
  media_type?: string;
  source?: string;
  track_id?: string;
  title: string;
  artist: string;
  artists?: string[] | null;
  artist_is_channel?: boolean;
  album?: string;
  duration?: number;
  cover?: string;
  deezer_id?: string;
  rank?: number;
  reason?: string;
  reason_code?: string;
  recommendation_identity?: string;
  recording_ambiguous?: boolean;
  confidence?: number;
  action_state?: DiscoveryActionState;
  external_ids?: Record<string, string | number | boolean | null | undefined>;
  raw?: Record<string, unknown>;
}

export interface DiscoveryFeedSection {
  id: string;
  title: string;
  reason?: string;
  reason_key?: string;
  reason_params?: Record<string, string>;
  item_ids?: string[];
  section_type?: string;
  title_key?: string;
  title_params?: Record<string, string>;
  score?: number;
}

export interface DiscoveryBrowseItem extends CatalogItem {
  reason_artist?: string;
  record_type?: string;
  release_date?: string;
  is_new?: boolean;
}

export interface DiscoveryBrowseSection {
  id: 'new_releases' | 'release_radar' | 'artists' | 'albums';
  popular: boolean;
  items: DiscoveryBrowseItem[];
}

export interface DiscoveryNewReleasesResponse {
  generated_at?: number;
  items?: DiscoveryBrowseItem[];
  revalidating?: boolean;
}

export interface DiscoveryMusicFeed {
  browse_sections?: DiscoveryBrowseSection[];
  browse_error?: boolean;
  v?: 1;
  generated_at?: number;
  cached?: boolean;
  stale?: boolean;
  revalidating?: boolean;
  needs_seed?: boolean;
  error?: string;
  items?: DiscoveryFeedItem[];
  sections?: DiscoveryFeedSection[];
  profile?: {
    maturity: 'cold' | 'warming' | 'established';
    event_count: number;
    distinct_tracks: number;
    learning_enabled: boolean;
  };
}




export interface DjMusicSetSource {
  id: string;
  label: string;
  tracks: Track[];
  activation: number;
}

/** How the DJ endpoints identify one track's audio. */
export interface DjItemRef {
  item_id?: string;
  id?: string;
  track_id?: string;
  youtube_id?: string;
  discovery_youtube_id?: string;
  source?: string;
  title: string;
  artist: string;
  artist_is_channel?: boolean;
  album?: string;
  duration?: number;
}




export interface DjRouteRef extends DjItemRef {
  queue_id: string;
  /** Only `dj-repair` reads this: it is the difference between a song the
   * listener put here and filler the DJ is free to replace. */
  route_kind?: DjRouteKind;
}




import type { DeviceFormFactor } from './deviceIdentity';
export type { DeviceFormFactor } from './deviceIdentity';

export type LivePlaybackPhase =
  | 'loading'
  | 'playing'
  | 'paused'
  | 'buffering'
  | 'error'
  | 'needs_gesture'
  | 'idle';

export interface LiveDjTransition {
  status: 'idle' | 'armed' | 'mixing';
  next_queue_id?: string;
  at?: number;
}

export interface LiveDjState {
  phase: import('./generatedQueue').AutoPhase;
  repairing: boolean;
  pending_direction: boolean;
  mixing: boolean;
  transition: LiveDjTransition;
}

export interface LivePlaybackState {
  phase: LivePlaybackPhase;
  duration: number;
  volume?: { level: number; muted: boolean };
  dj: LiveDjState | null;
}

export interface DeviceRegistration {
  device_id: string;
  device_name: string;
  device_type: string;
  form_factor: DeviceFormFactor;
  instance_id: string;
  protocol: number;
  commands: string[];
}

/** A device registered for playback in the current scope. */
export interface Device {
  device_id: string;
  device_name?: string;
  device_type?: string;
  form_factor?: DeviceFormFactor;
  online?: boolean;
  last_seen_ts?: number;
  socket_active?: boolean;
  protocol?: number | null;
  commands?: string[];
  playing?: {
    track: Track;
    is_playing: boolean;
    position_sec: number;
    measured_at_ms: number;
    mode: 'normal' | 'dj' | 'radio' | 'podcast';
    rev: number;
  } | null;
}

export type DeviceCommandAnswer =
  | { status: 'applied'; rev?: number; state?: Record<string, unknown> }
  | { status: 'rejected'; reason: string; step?: 'export' | 'import' }
  | { status: 'unreachable'; reason: string; step?: 'export' | 'import' };

function commandAnswerFromError(err: unknown): DeviceCommandAnswer | null {
  if (!err || typeof err !== 'object' || !('payload' in err)) return null;
  const payload = (err as { payload?: unknown }).payload;
  if (!payload || typeof payload !== 'object') return null;
  const status = (payload as { status?: unknown }).status;
  if (status !== 'rejected' && status !== 'unreachable') return null;
  const reason = (payload as { reason?: unknown }).reason;
  const step = (payload as { step?: unknown }).step;
  return {
    status,
    reason: typeof reason === 'string' ? reason : 'invalid_state',
    ...(step === 'export' || step === 'import' ? { step } : {}),
  };
}

/** Connect payload the engine attaches to a pairing session (QR + LAN URLs). */
export interface PairingConnect {
  claim_url?: string | null;
  player_url?: string | null;
  suggested_base_url?: string | null;
  presentable?: boolean;
  qr_text?: string;
  lan_enabled?: boolean;
}

/** Playback state shared across devices (`/api/playback/state`). */
export interface RemotePlaybackState {
  device_id?: string;
  device_name?: string;
  track_id?: string;
  track?: Track | null;
  position_sec?: number;
  is_playing?: boolean;
  /** The session behind the song: queue, transport preferences and the whole
   * Auto Mode workspace when Auto was driving. Absent on states published
   * before the snapshot existed, or by a device that had nothing to describe. */
  session?: PlaybackSessionSnapshot | null;
  /** Unix seconds the engine last stored this state. */
  updated_at?: number;
}

/** A pairing session as the owner sees it (`_session_response`). */
export interface PairingSession {
  session_id: string;
  status: 'pending' | 'claimed' | 'completed' | 'cancelled' | 'expired' | string;
  code: string;
  device_name?: string | null;
  device_type?: string | null;
  claimed_at?: string | null;
  completed_at?: string | null;
  expires_at?: string | null;
  connect?: PairingConnect;
}

/** A device that completed pairing and holds a long-lived token. */
export interface PairedDevice {
  token_id: string;
  name?: string | null;
  device_type?: string | null;
  scopes?: string[];
  created_at?: string | null;
  last_used_at?: string | null;
  revoked_at?: string | null;
}

export interface TvAuthRequest {
  code: string;
  redemption_handle: string;
  device_name: string;
  expires_at: string;
  expires_in_sec: number;
  poll_interval_ms: number;
  approve_path: string;
  approve_url: string;
}

export interface TvAuthStatus {
  status: 'pending' | 'approved' | 'denied' | 'cancelled' | 'expired' | 'redeemed' | string;
  device_name: string;
  expires_at: string;
}

export interface TvAuthLookup {
  code: string;
  device_name: string;
  status: string;
  expires_at: string;
}

export interface TvAuthRedeemResult {
  user: import('./session').User;
  device_name: string;
}

export interface TvAuthApproveResult {
  status: string;
  device_name: string;
  user: import('./session').User;
}

export interface PairingClaimSessionResult {
  user?: import('./session').User;
  session?: PairingSession;
  auto_confirmed?: boolean;
}

/** Shape returned by every playlist mutation (`_playlist_mutation_response`). */
export interface CollectionSnapshot {
  files: Track[];
  settings: LibrarySettings;
  library_revision: number;
  podcast_subscriptions: PodcastSubscription[];
  etag?: string;
  items: Track[];
  saved: SavedEntry[];
  playlists: PlaylistMap;
  revision: number;
}

export interface PlaylistMutation {
  item_id?: string;
  items?: Track[];
  saved?: SavedEntry[];
  status?: string;
  playlists?: PlaylistMap;
  settings?: LibrarySettings;
}

export interface LibrarySnapshot {
  collection_identity?: boolean;
  tracks?: Track[];
  playlists?: PlaylistMap;
  settings?: LibrarySettings;
  podcast_subscriptions?: PodcastSubscription[];
  /** Opaque, account-scoped validator from the response ETag. */
  revision?: string;
}

export interface LibraryDelta {
  collection_identity?: boolean;
  kind: 'delta';
  base_revision: string;
  revision: string;
  upserts: Track[];
  removed: string[];
  order?: string[];
  fields: Partial<LibrarySnapshot>;
}

/** How the album grid asks for its rows. `sort` is one of the engine's own
 * orderings; a genre or a year narrows the grid without changing what "sorted"
 * means, and the engine reconciles the two. */
export interface AlbumBrowseQuery {
  sort?: string;
  genre?: string;
  year?: number;
  limit?: number;
  offset?: number;
}

function albumQuery(params?: AlbumBrowseQuery): string {
  const search = new URLSearchParams();
  if (params?.sort) search.set('sort', params.sort);
  if (params?.genre) search.set('genre', params.genre);
  if (params?.year !== undefined) search.set('year', String(params.year));
  if (params?.limit !== undefined) search.set('limit', String(params.limit));
  if (params?.offset) search.set('offset', String(params.offset));
  const qs = search.toString();
  return qs ? `?${qs}` : '';
}

/** Endpoint methods over the engine REST contract. */
export interface CatalogRecordingQuery {
  artist: string;
  title: string;
  duration?: number;
  external_ids?: Record<string, unknown>;
  recording_ambiguous?: boolean;
}

export const api = {
  health: () => request<{ status?: string }>('/api/health'),
  /** Hand the desktop shell the palette it has to paint its own screens with.
   *  Only reachable with an owner token, which only /player/desktop/ injects. */
  setDesktopAppearance: (theme: string, colors: Record<string, string>, variants?: import('./colorPreferences').DesktopVariants) =>
    request<{ status?: string }>('/api/desktop/appearance', {
      method: 'PUT',
      body: { theme, colors, variants },
      timeoutMs: 5000,
    }),
  registerDevice: (d: DeviceRegistration) =>
    request<void>('/api/devices/register', { method: 'POST', body: d }),
  /** Devices registered for playback in this scope (for remote control). */
  listDevices: () => request<{ devices?: Device[]; server_now_ms?: number }>('/api/devices'),
  /** Send a remote command to another device; returns the contract answer even on 4xx/5xx. */
  deviceCommand: async (
    deviceId: string,
    name: string,
    args: Record<string, unknown> = {},
    opts?: { signal?: AbortSignal; timeoutMs?: number },
  ): Promise<DeviceCommandAnswer> => {
    try {
      return await request<DeviceCommandAnswer>(`/api/devices/${encodeURIComponent(deviceId)}/commands`, {
        method: 'POST',
        body: { name, args },
        signal: opts?.signal,
        timeoutMs: opts?.timeoutMs ?? 10_000,
      });
    } catch (err) {
      const answer = commandAnswerFromError(err);
      if (answer) return answer;
      throw err;
    }
  },
  /** Transfer the active session from one device to another; returns the contract answer. */
  transfer: async (
    fromDeviceId: string,
    toDeviceId: string,
    opts?: { signal?: AbortSignal; timeoutMs?: number },
  ): Promise<DeviceCommandAnswer> => {
    try {
      return await request<DeviceCommandAnswer>('/api/devices/transfer', {
        method: 'POST',
        body: { from_device_id: fromDeviceId, to_device_id: toDeviceId },
        signal: opts?.signal,
        timeoutMs: opts?.timeoutMs ?? 15_000,
      });
    } catch (err) {
      const answer = commandAnswerFromError(err);
      if (answer) return answer;
      throw err;
    }
  },

  /** Warm previews the user is likely to play next: the engine resolves their
   * stream URLs in the background and, with `download`, also caches the audio
   * on disk. Best-effort — errors are the caller's to swallow. */
  prefetchPreviews: (videoIds: string[], download = false, work?: WorkReference) =>
    request<{
      status?: string;
      queued?: string[];
      preparation?: Record<string, PreviewPreparation>;
    }>('/api/preview/prefetch', {
      method: 'POST',
      body: { video_ids: videoIds, download },
      timeoutMs: 5000,
      work,
    }),
  previewInterest: (videoIds: string[], revision: number, work: WorkReference) =>
    request<void>('/api/preview/interest', { method: 'POST',
      body: { video_ids: videoIds, revision }, work, keepalive: true }),
  previewStatuses: (videoIds: string[], work?: WorkReference) =>
    request<{ preparation?: Record<string, PreviewPreparation> }>('/api/preview/status', {
      method: 'POST',
      body: { video_ids: videoIds },
      timeoutMs: 5000,
      work,
    }),
  cancelPreview: (videoId: string) =>
    request<{ cancelled?: boolean }>(`/api/preview/cancel/${encodeURIComponent(videoId)}`, {
      method: 'POST',
      timeoutMs: 5000,
    }),
  /** Local-only playback latency telemetry (see docs/TELEMETRY_PRIVACY.md). */
  sendPlaybackTrace: (body: import('./playbackTraceOutbox').TraceBatch) =>
    request<{ id: string; enabled: boolean }>('/api/playback/trace', {
      method: 'POST', body, timeoutMs: 5000, keepalive: true,
    }),
  sendPlayTiming: (body: {
    v?: number;
    attempt_id?: string;
    track_id?: string;
    device_id?: string;
    phase?: string;
    source_kind?: 'local' | 'preview' | 'podcast';
    cache_state?: 'unknown' | 'disk' | 'url_warm' | 'cold';
    trigger?: string;
    queue_lane?: string;
    terminal_state?: string;
    egress?: 'direct' | 'relay' | 'unknown';
    failure_reason?: string;
    /** State of the Web Audio context when the event was recorded. */
    /** `standalone` for an installed PWA, `browser` for a tab — the two behave
     * differently enough around audio that an event is ambiguous without it. */
    display_mode?: string;
    transport_action?: string;
    transport_origin?: string;
    mix_phase?: string;
    media_session_state?: string;
    sync_reason?: string;
    segments?: Record<string, number | boolean | string>;
  }) => request<{ status?: string }>('/api/playback/play-timing', { method: 'POST', body, timeoutMs: 5000 }),

  // ── Cross-device playback state (for resume) ──
  /** Most recent playback state from another device (204 → none). */
  getPlaybackState: (excludeDeviceId: string) =>
    request<RemotePlaybackState | undefined>(
      `/api/playback/state?exclude_device=${encodeURIComponent(excludeDeviceId)}`,
    ),
  /** Publish this device's playback state so others can offer to resume it.
   *
   * `session` is a delta: omitted leaves whatever the engine already holds for
   * this device — position pings are frequent and the session behind them
   * rarely changes — while an explicit `null` clears it. */
  putPlaybackState: (body: {
    track_id: string | null;
    track: Track | null;
    position_sec: number;
    is_playing: boolean;
    device_id: string;
    device_name?: string;
    device_type?: string;
    instance_id?: string;
    seq?: number;
    live?: LivePlaybackState;
    session?: PlaybackSessionSnapshot | null;
  }, opts?: { keepalive?: boolean }) =>
    request<{ status?: string; rev?: number }>('/api/playback/state', { method: 'PUT', body, keepalive: opts?.keepalive }),

  // ── Device pairing (owner side; admin-scoped, allowed on the trusted LAN) ──
  /** Open an auto-confirming pairing session; returns the code + QR connect payload. */
  createPairingSession: () =>
    request<PairingSession>('/api/pairing/sessions', {
      method: 'POST',
      body: { auto_confirm: true, display_active: true },
    }),
  /** Poll all sessions to track a session's status (no single-session GET exists). */
  listPairingSessions: () => request<{ sessions?: PairingSession[] }>('/api/pairing/sessions'),
  cancelPairingSession: (id: string) =>
    request<PairingSession>(`/api/pairing/sessions/${encodeURIComponent(id)}/cancel`, { method: 'POST' }),
  /** Keep a session auto-confirmable while its sheet is open; close it otherwise. */
  setPairingDisplay: (id: string, active: boolean) =>
    request<PairingSession>(
      `/api/pairing/sessions/${encodeURIComponent(id)}/${active ? 'display-open' : 'display-close'}`,
      { method: 'POST', body: active ? { auto_confirm: true } : undefined },
    ),
  /** Devices that completed pairing and hold a long-lived token. */
  listPairedDevices: () => request<{ devices?: PairedDevice[] }>('/api/paired-devices'),
  revokePairedDevice: (tokenId: string) =>
    request<PairedDevice>(`/api/paired-devices/${encodeURIComponent(tokenId)}/revoke`, { method: 'POST' }),
  claimPairingSession: (code: string, deviceName: string) =>
    request<PairingClaimSessionResult>('/api/pairing/sessions/claim', {
      method: 'POST',
      body: {
        code,
        device_name: deviceName,
        device_type: 'web',
        credential: 'session',
      },
    }),

  // ── Smart TV device authorization ──
  createTvAuthRequest: (deviceName?: string) =>
    request<TvAuthRequest>('/api/tv-auth/requests', {
      method: 'POST',
      body: deviceName ? { device_name: deviceName } : {},
    }),
  getTvAuthStatus: (redemptionHandle: string) =>
    request<TvAuthStatus>('/api/tv-auth/status', {
      method: 'POST',
      body: { redemption_handle: redemptionHandle },
    }),
  redeemTvAuthRequest: (redemptionHandle: string) =>
    request<TvAuthRedeemResult>('/api/tv-auth/redeem', {
      method: 'POST',
      body: { redemption_handle: redemptionHandle },
    }),
  cancelTvAuthRequest: (redemptionHandle: string) =>
    request<{ status: string }>('/api/tv-auth/cancel', {
      method: 'POST',
      body: { redemption_handle: redemptionHandle },
    }),
  lookupTvAuthCode: (code: string) =>
    request<TvAuthLookup>('/api/tv-auth/lookup', {
      method: 'POST',
      headers: { 'X-Soundsible-CSRF': '1' },
      body: { code },
    }),
  approveTvAuthCode: (code: string) =>
    request<TvAuthApproveResult>('/api/tv-auth/approve', {
      method: 'POST',
      headers: { 'X-Soundsible-CSRF': '1' },
      body: { code },
    }),
  denyTvAuthCode: (code: string) =>
    request<{ status: string }>('/api/tv-auth/deny', {
      method: 'POST',
      headers: { 'X-Soundsible-CSRF': '1' },
      body: { code },
    }),

  /** The whole library in one payload. Deliberately past the default deadline:
   * a few thousand tracks over a phone's link to a home server can outrun 8s,
   * and giving up there is what turns a large library into an empty screen. */
  getCollection: async (revision?: string): Promise<CollectionSnapshot | null> => {
    let etag: string | undefined;
    const snapshot = await request<CollectionSnapshot | null>('/api/library/collection', {
      cache: 'no-store', timeoutMs: 30000, ifNoneMatch: revision, onETag: value => { etag = value ?? undefined; },
    });
    return snapshot ? { ...snapshot, etag } : null;
  },
  /** The account's collection in one document (contract v1). Null when it has
   * not changed since `cursor`. Past the default deadline for the same reason
   * as `getCollection`. */
  getSync: (cursor?: string): Promise<SyncDocument | null> =>
    request<SyncDocument | null>('/api/v1/sync', {
      headers: contractHeaders, cache: 'no-store', timeoutMs: 30000, ifNoneMatch: cursor && `W/"${cursor}"`,
    }),
  getLibrary: async (revision?: string): Promise<LibrarySnapshot | LibraryDelta | null> => {
    let nextRevision: string | undefined;
    let collection = false;
    let receivedSnapshot = false;
    const since = revision?.replace(/^W\//, '').replace(/^"|"$/g, '');
    const path = `/api/library?delta=1${since ? `&since=${encodeURIComponent(since)}` : ''}`;
    const payload = await request<LibrarySnapshot | LibraryDelta | null>(path, {
      timeoutMs: 30000,
      ifNoneMatch: revision,
      // The store owns the validator; never let an HTTP cache substitute a
      // snapshot from an earlier account or hide a 304 behind a cached 200.
      cache: 'no-store',
      onETag: etag => { receivedSnapshot = true; nextRevision = etag ?? undefined; },
      onResponse: response => { collection = response.headers.get("X-Soundsible-Collection") === "true"; },
    });
    if (payload === null && !receivedSnapshot) return null;
    if (payload && 'kind' in payload && payload.kind === 'delta') return { ...payload, ...(collection ? { collection_identity: true } : {}) };
    if (!payload || !('tracks' in payload) || !Array.isArray(payload.tracks)) throw new Error('Invalid library snapshot');
    return { ...payload, revision: nextRevision, ...(collection ? { collection_identity: true } : {}) };
  },
  /** The songs in the library that have no file of their own — identity plus
   * snapshot, newest first, each carrying whether it is marked a favourite. */
  getSavedEntities: () => request<{ entities: SavedEntity[] }>('/api/library/saved-entities').then(savedEntityResponse),
  setSavedEntity: (entry: SavedEntity, saved: boolean) =>
    request<{ entities: SavedEntity[] }>('/api/library/saved-entities', {
      method: 'PUT', body: { entry, saved },
    }).then(savedEntityResponse),
  getSaved: () =>
    request<{ version?: number; saved?: SavedEntry[] }>(
      `/api/library/saved?t=${Date.now()}`,
    ).then((res) => res.saved ?? []),
  /** Put a song in the library, or take it out. Nothing is downloaded. */
  /** Save many songs, or take them out, without flipping any — an album in
   * one act. Sent in batches the engine accepts. */
  setSavedEntries: async (entries: SavedEntry[], saved: boolean, options: { signal?: AbortSignal } = {}) => {
    for (let start = 0; start < entries.length; start += SAVED_BATCH) {
      await request<{ changed?: number }>('/api/library/saved/set', {
        method: 'POST',
        body: { entries: entries.slice(start, start + SAVED_BATCH), saved }, signal: options.signal,
      });
    }
  },
  toggleSaved: (entry: SavedEntry) =>
    request<{ is_saved?: boolean }>('/api/library/saved/toggle', {
      method: 'POST',
      body: { entry },
    }),
  /** Mark a song out among the ones you have (saving it first if need be). */
  toggleFavourite: (favourite: SavedEntry) =>
    request<{ is_favourite?: boolean }>('/api/library/favourites/toggle', {
      method: 'POST',
      body: { favourite },
    }),
  // ── Browsing the normalized catalog ──
  // The engine decides which record a track belongs to and who performs on it
  // (`shared/library_catalog.py`); these read that decision rather than
  // re-deriving it here from the flat list. Entities come back with track ids,
  // which the store already resolves into playable tracks.
  /** Albums, in one of the orderings the engine also serves over Subsonic. */
  /** How fast the engine is actually delivering audio to this client, and from
   * where it sees it. Read from real playback, so it costs no extra bytes. */
  getLinkQuality: () =>
    request<{
      scope: 'local' | 'lan' | 'tailnet' | 'remote' | null;
      kbps: number | null;
      samples: number;
      measured_at: number | null;
    }>('/api/playback/link', { timeoutMs: 8000 }),
  getLibraryAlbums: (params?: AlbumBrowseQuery) =>
    request<{ albums?: CatalogAlbum[]; sort?: string }>(
      `/api/library/albums${albumQuery(params)}`,
      { timeoutMs: 15000 },
    ).then((res) => res.albums ?? []),
  /** One album and its tracks, in disc and track order. */
  getLibraryAlbum: (albumId: string) =>
    request<{ album: CatalogAlbum; track_ids?: string[] }>(
      `/api/library/albums/${encodeURIComponent(albumId)}`,
    ),
  /** Every artist with a track to their name. */
  getLibraryArtists: () =>
    request<{ artists?: CatalogArtist[] }>('/api/library/artists', { timeoutMs: 15000 })
      .then((res) => res.artists ?? []),
  /** One artist: what they perform on, and the records they are credited with. */
  getLibraryArtist: (artistId: string) =>
    request<{ artist: CatalogArtist; albums?: CatalogAlbum[]; track_ids?: string[] }>(
      `/api/library/artists/${encodeURIComponent(artistId)}`,
    ),
  getLibraryGenres: () =>
    request<{ genres?: CatalogGenre[] }>('/api/library/genres').then((res) => res.genres ?? []),
  getLibraryYears: () =>
    request<{ years?: CatalogYear[] }>('/api/library/years').then((res) => res.years ?? []),

  /** Start and observe a real server-side scan of the configured music roots. */
  startLibraryScan: (path?: string) =>
    request<LibraryScanStatus>('/api/library/scan', {
      method: 'POST',
      body: path ? { path } : {},
      timeoutMs: 15000,
    }),
  getLibraryScan: () =>
    request<LibraryScanStatus>(`/api/library/scan?t=${Date.now()}`, { timeoutMs: 15000 }),
  /** Legacy operation on a file ID. */
  deleteTrack: (id: string) =>
    request<{ status?: string }>(`/api/library/tracks/${encodeURIComponent(id)}`, {
      method: 'DELETE',
      timeoutMs: 15000,
    }),
  removeCollectionTrack: (itemId: string, keepSaved: boolean, signal?: AbortSignal) =>
    request<{ status: string; retired_file_ids: string[] }>(
      `/api/library/collection/${encodeURIComponent(itemId)}${keepSaved ? '/download' : ''}`,
      { method: 'DELETE', signal, timeoutMs: 15000 },
    ),

  // ── Lyrics (LRCLIB, then lrc.red, via the engine; library tracks are cached server-side) ──
  getTrackLyrics: (trackId: string, options: { signal?: AbortSignal } = {}) =>
    request<LyricsResponse>(`/api/library/tracks/${encodeURIComponent(trackId)}/lyrics`, {
      signal: options.signal, timeoutMs: 15000,
    }),
  /** Lyrics for tracks not in the library (previews), looked up by metadata. */
  getLyricsByMetadata: (p: {
    artist: string;
    title: string;
    album?: string;
    duration?: number;
    sourceKind?: string;
    youtubeId?: string;
    persist?: boolean;
    refresh?: boolean;
  }, options: { signal?: AbortSignal } = {}) => {
    const params = new URLSearchParams({ artist: p.artist, title: p.title });
    if (p.album) params.set('album', p.album);
    if (p.duration) params.set('duration', String(Math.round(p.duration)));
    if (p.sourceKind) params.set('source_kind', p.sourceKind);
    if (p.youtubeId) params.set('youtube_id', p.youtubeId);
    if (p.persist) params.set('persist', '1');
    if (p.refresh) params.set('refresh', '1');
    return request<LyricsResponse>(`/api/lyrics?${params.toString()}`, { signal: options.signal, timeoutMs: 15000 });
  },

  /** Line a recording's lyrics up by hand; `offsetMs: null` forgets it. A
   * library track is named by id, a stream by its video. */
  setLyricsOffset: (p: { trackId?: string; youtubeId?: string; offsetMs: number | null }) =>
    request<{ offset_ms: number | null }>('/api/lyrics/offset', {
      method: 'PUT',
      body: { track_id: p.trackId, youtube_id: p.youtubeId, offset_ms: p.offsetMs },
      timeoutMs: 15000,
    }),

  // ── Track metadata + cover ──
  // Library labels and a cover sidecar: the audio file, its id and its
  // playlist slots stay as they are (the same routes the Android app uses).
  updateTrackMetadata: (
    id: string,
    meta: { title?: string; artist?: string; album?: string; album_artist?: string | null },
  ) =>
    request<{ status?: string }>(`/api/library/track-labels/${encodeURIComponent(id)}/metadata`, {
      method: 'POST',
      body: meta,
      timeoutMs: 20000,
    }),
  /** Upload a cover image (multipart). */
  uploadTrackCover: (id: string, file: File) => {
    const fd = new FormData();
    fd.append('file', file);
    return request<{ status?: string }>(`/api/library/track-labels/${encodeURIComponent(id)}/cover`, {
      method: 'POST',
      body: fd,
      timeoutMs: 30000,
    });
  },
  /** Remove the cover art. */
  clearTrackCover: (id: string) =>
    request<{ status?: string }>(`/api/library/track-labels/${encodeURIComponent(id)}/cover/none`, {
      method: 'POST',
      timeoutMs: 20000,
    }),

  // ── Playlists (every mutation echoes back the full playlists + settings) ──
  createPlaylist: (name: string) =>
    request<PlaylistMutation>('/api/library/playlists', { method: 'POST', body: { name } }),
  deletePlaylist: (name: string) =>
    request<PlaylistMutation>(`/api/library/playlists/${encodeURIComponent(name)}`, { method: 'DELETE' }),
  renamePlaylist: (name: string, newName: string) =>
    request<PlaylistMutation>(`/api/library/playlists/${encodeURIComponent(name)}`, {
      method: 'PATCH',
      body: { name: newName },
    }),
  setPlaylistTracks: (name: string, trackIds: string[]) =>
    request<PlaylistMutation>(`/api/library/playlists/${encodeURIComponent(name)}`, {
      method: 'PATCH',
      body: { track_ids: trackIds },
    }),
  setPlaylistCover: (name: string, coverTrackId: string | null) =>
    request<PlaylistMutation>(`/api/library/playlists/${encodeURIComponent(name)}`, {
      method: 'PATCH',
      body: { cover_track_id: coverTrackId },
    }),
  reorderPlaylists: (order: string[]) =>
    request<PlaylistMutation>('/api/library/playlists', { method: 'PATCH', body: { order } }),
  addTrackToPlaylist: (name: string, trackId: string, entry?: SavedEntry) =>
    request<PlaylistMutation>(`/api/library/playlists/${encodeURIComponent(name)}/tracks`, {
      method: 'POST',
      body: entry ? { entry } : { track_id: trackId },
    }),
  removeTrackFromPlaylist: (name: string, trackId: string) =>
    request<PlaylistMutation>(
      `/api/library/playlists/${encodeURIComponent(name)}/tracks/${encodeURIComponent(trackId)}`,
      { method: 'DELETE' },
    ),

  /** Internet search. The first path is the fast YouTube extractor; YouTube
   * Music metadata enrichment is intentionally kept out of the blocking path. */
  searchYouTube: async (q: string, signal?: AbortSignal): Promise<SearchResult[]> => {
    const search = async (source: 'ytmusic' | 'youtube', enrich = true) => {
      const data = await request<{ results?: RawResult[] }>(
        `/api/downloader/youtube/search?q=${encodeURIComponent(q)}&source=${source}&limit=20&enrich=${enrich ? '1' : '0'}`,
        { signal, timeoutMs: 15000 },
      );
      return (data.results ?? []).map(normalizeResult).filter((r) => r.id);
    };

    try {
      const youtubeResults = await search('youtube');
      if (youtubeResults.length > 0 || signal?.aborted) return youtubeResults;
    } catch (error) {
      if (signal?.aborted) throw error;
    }
    return search('ytmusic', false);
  },
  /** Search-as-you-type suggestions (Google suggest, ds=yt). Best-effort. */
  suggest: async (q: string, signal?: AbortSignal): Promise<string[]> => {
    const data = await request<{ suggestions?: string[] }>(
      `/api/downloader/youtube/suggest?q=${encodeURIComponent(q)}`,
      { signal, timeoutMs: 5000 },
    );
    return Array.isArray(data.suggestions) ? data.suggestions : [];
  },
  /** Resolve a pasted YouTube URL/video id to display metadata without downloading. */
  peekYouTube: async (urlOrId: string, signal?: AbortSignal): Promise<SearchResult | null> => {
    const data = await request<{ peek?: RawResult | null }>(
      `/api/downloader/youtube/peek?url=${encodeURIComponent(urlOrId)}`,
      { signal, timeoutMs: 15000 },
    );
    const result = data.peek ? normalizeResult(data.peek) : null;
    return result?.id ? result : null;
  },
  /** Enqueue downloads (add to library). */
  enqueueDownload: (items: DownloadItem[]) =>
    request<{ status?: string; ids?: string[]; rejected?: unknown[] }>('/api/downloader/queue', {
      method: 'POST',
      body: { items },
      timeoutMs: 15000,
    }),
  getDiscoveryMusicFeed: (signal?: AbortSignal, refresh = false) =>
    request<DiscoveryMusicFeed>(`/api/discovery/music/feed?limit=10${refresh ? '&refresh=1' : ''}`, {
      signal,
      timeoutMs: 15000,
    }),
  planMusicQueue: (
    body: {
      intent: ListeningPlanIntent;
      profile?: ListeningPlanProfile;
      seed: {
        id?: string;
        track_id?: string;
        youtube_id?: string;
        discovery_youtube_id?: string;
        source?: string;
        title: string;
        artist: string;
        album?: string;
        duration?: number;
      };
      exclude?: string[];
      limit?: number;
    },
    signal?: AbortSignal,
  ) =>
    request<ListeningPlanResponse>('/api/discovery/music/plan', {
      method: 'POST',
      body,
      signal,
      timeoutMs: 45000,
    }),
  planDjQueue: (
    body: {
      session_id?: string;
      segment_index?: number;
      context?: DjItemRef[];
      seed?: {
        id?: string;
        track_id?: string;
        youtube_id?: string;
        source?: string;
        title: string;
        artist: string;
        album?: string;
        duration?: number;
      };
      source_policy?: 'explicit';
      exploration?: Track[];
      direction_revision?: number;
      sources?: DjMusicSetSource[];
      heard?: Track[];
      exclude?: string[];
      limit?: number;
    },
    signal?: AbortSignal,
    timeoutMs = 20_000,
  ) =>
    request<DjPlanResponse>('/api/discovery/music/dj-plan', {
      method: 'POST',
      body,
      // The planner answers from measured features or a conservative fallback,
      // never from a decode it has to wait for.
      timeoutMs,
      signal,
    }),
  placeDjTrack: (
    body: {
      seed: DjItemRef;
      route: DjRouteRef[];
      track: Track;
      requested_queue_id: string;
      before_queue_id?: string;
      source_policy?: 'explicit';
      exploration?: Track[];
      direction_revision?: number;
      sources?: DjMusicSetSource[];
      heard?: Track[];
      exclude?: string[];
    },
    signal?: AbortSignal,
  ) => request<DjPlacementResponse>('/api/discovery/music/dj-place', {
    method: 'POST',
    body,
    timeoutMs: 20000,
    signal,
  }),
  placeDjTracks: (
    body: {
      seed: DjItemRef; route: DjRouteRef[];
      source_policy?: 'explicit';
      exploration?: Track[];
      direction_revision?: number;
      before_queue_id?: string; sources?: DjMusicSetSource[]; heard?: Track[]; exclude?: string[];
      requests: Array<{ track: Track; requested_queue_id: string }>;
    },
  ): Promise<DjPlacementsResponse> => request('/api/discovery/music/dj-place', {
    method: 'POST', body, timeoutMs: 60000,
  }),
  /** Re-seam the whole route around the songs the listener pinned. Every ref
   * has to carry its `route_kind`; that is the only way the server can tell an
   * anchor from filler it may replace. */
  repairDjRoute: (
    body: {
      seed: DjItemRef;
      route: DjRouteRef[];
      source_policy?: 'explicit';
      exploration?: Track[];
      direction_revision?: number;
      sources?: DjMusicSetSource[];
      heard?: Track[];
      exclude?: string[];
      limit?: number;
    },
    signal?: AbortSignal,
  ) => request<DjRepairResponse>('/api/discovery/music/dj-repair', {
    method: 'POST',
    body,
    timeoutMs: 20000,
    signal,
  }),
  /** Re-plan one transition once its analysis has landed. Cache-only server
   * side, so it is cheap enough to ask for shortly before every handoff. */
  refineDjTransition: (
    body: {
      from: DjItemRef;
      to: DjItemRef;
    },
    signal?: AbortSignal,
  ) =>
    request<DjTransitionResponse>('/api/discovery/music/dj-transition', {
      method: 'POST',
      body,
      timeoutMs: 8000,
      signal,
    }),
  updateDjWork: (body: { active: boolean; revision: number; tracks?: DjItemRef[] }, work?: WorkReference) =>
    request<void>('/api/discovery/music/dj-work', { method: 'POST', body, work, keepalive: true }),
  emitDiscoveryEvent: (event: string, payload?: Record<string, unknown>) =>
    request<{ status?: string; recorded?: boolean }>('/api/discovery/events', {
      method: 'POST',
      body: { event, payload: payload ?? {} },
      timeoutMs: 5000,
    }),
  sendDiscoveryFeedback: (
    item: Record<string, unknown>,
    feedback: 'not_interested' | 'less_from_artist' = 'not_interested',
  ) =>
    request<{ status?: string; recorded?: boolean; event_id?: string | null }>(
      '/api/discovery/feedback',
      { method: 'POST', body: { feedback, item }, timeoutMs: 5000 },
    ),
  undoDiscoveryFeedback: (eventId: string) =>
    request<{ status?: string; undone?: boolean }>(
      `/api/discovery/feedback/${encodeURIComponent(eventId)}`,
      { method: 'DELETE', timeoutMs: 5000 },
    ),
  resetDiscoveryProfile: () =>
    request<{ status?: string }>('/api/discovery/profile', { method: 'DELETE', timeoutMs: 5000 }),
  /** `quick` answers from what the engine already holds, without waiting for
   * the network. An older engine ignores it and gives the complete answer. */
  searchCatalog: (q: string, signal?: AbortSignal, stage?: 'quick') =>
    request<CatalogSearchResponse>(
      `/api/catalog/search?q=${encodeURIComponent(q)}&type=all&limit=36${stage ? `&stage=${stage}` : ''}`,
      { signal, timeoutMs: 15000 },
    ),
  resolveCatalogItem: (body: CatalogRecordingQuery, signal?: AbortSignal) =>
    request<CatalogResolveResponse>('/api/catalog/resolve', { method: 'POST', body, signal, timeoutMs: 30000 }),
  saveCatalogItem: (body: {
    catalog_item_id?: string;
    source?: string;
    artist: string;
    title: string;
    duration?: number;
    recording_ambiguous?: boolean;
    cover?: string;
    external_ids?: Record<string, unknown>;
    confirm_video_id?: string;
    /** The row's identity keys; see `DownloadItem.identity_keys`. */
    identity_keys?: string[];
    /** The record the song is saved from, so the download files it there
     * rather than under whatever release YouTube tags. */
    album?: string;
    album_artist?: string;
    track_number?: number;
    disc_number?: number;
    year?: number;
  }) => request<CatalogSaveResponse>('/api/catalog/save', { method: 'POST', body, timeoutMs: 30000 }),

  getArtistProfile: (name: string, deezerId?: string, signal?: AbortSignal) =>
    request<ArtistProfile>(
      `/api/catalog/artist?name=${encodeURIComponent(name)}` +
        (deezerId ? `&deezer_id=${encodeURIComponent(deezerId)}` : ''),
      { signal, timeoutMs: 15000 },
    ),

  /** Download every song on an album the library does not hold yet. The
   * engine reads the tracklist itself; this only names the record. */
  startAlbumDownload: (deezerId: string, signal?: AbortSignal) =>
    request<{ job: MigrationJob }>('/api/catalog/album/download', {
      method: 'POST',
      body: { deezer_id: deezerId }, signal,
      timeoutMs: 30000,
    }),
  getAlbumDownload: (deezerId: string, signal?: AbortSignal) =>
    request<{ job: MigrationJob | null }>(`/api/catalog/album/download?deezer_id=${encodeURIComponent(deezerId)}`, { signal }),
  /** An artist's albums, singles and EPs as one list of songs, each once. */
  getArtistDiscography: (deezerId: string, signal?: AbortSignal) =>
    request<ArtistDiscography>(`/api/catalog/artist/discography?deezer_id=${encodeURIComponent(deezerId)}`, { timeoutMs: 60000, signal }),
  startArtistDownload: (deezerId: string, signal?: AbortSignal) =>
    request<{ job: MigrationJob }>('/api/catalog/artist/download', {
      method: 'POST',
      body: { deezer_id: deezerId }, signal,
      timeoutMs: 60000,
    }),
  getArtistDownload: (deezerId: string, signal?: AbortSignal) =>
    request<{ job: MigrationJob | null }>(`/api/catalog/artist/download?deezer_id=${encodeURIComponent(deezerId)}`, { signal }),

  getAlbumProfile: async (name: string, artist: string, deezerId?: string, signal?: AbortSignal) => {
    const profile = await request<AlbumProfile>(
      `/api/catalog/album?name=${encodeURIComponent(name)}` +
        `&artist=${encodeURIComponent(artist)}` +
        (deezerId ? `&deezer_id=${encodeURIComponent(deezerId)}` : ''),
      { signal, timeoutMs: 15000 },
    );
    if (!profile.reconciliation_needed || !profile.deezer_id) return profile;
    try {
      return await api.reconcileAlbum(profile.deezer_id, signal);
    } catch (error) {
      // Read-only clients can browse the same album without acquiring write
      // permission. Failed commits remain visible and can be retried.
      if (error instanceof ApiError && error.status === 403) return profile;
      throw error;
    }
  },
  reconcileAlbum: (id: string, signal?: AbortSignal): Promise<AlbumProfile> =>
    request<AlbumProfile>('/api/catalog/album/reconcile', {
      method: 'POST', body: { deezer_id: id }, signal, timeoutMs: 15000,
    }),

  // ── Podcasts ──
  /** `next` when the show's feed goes on past `episodes`: hand it to
   * `browsePodcastFeed` for the page that follows.
   *
   * `cached` answers at once with what the engine kept of the feed; with no
   * mode the engine looks at the feed for anything new since (cheaply, and not
   * twice within a minute), and `changed` says whether it found any; `refresh`
   * reads the feed whole, however recently it was read. */
  getPodcastEpisodes: (feedId: string, mode?: 'cached' | 'refresh') =>
    request<{ feed_id?: string; subscription?: PodcastSubscription; episodes?: PodcastEpisode[]; next?: number | null; changed?: boolean }>(
      `/api/podcasts/feeds/${encodeURIComponent(feedId)}/episodes${mode ? `?${mode}=1` : ''}`,
      { timeoutMs: 20000 },
    ),
  /** A show and its episodes read straight from its feed, for a show opened
   * before it is followed. A feed too long to read at once comes a page at a
   * time: `after` is the `next` of the page before. */
  browsePodcastFeed: (rssUrl: string, after?: number) =>
    request<{ rss_url?: string; show?: { title?: string; author?: string; image_url?: string }; episodes?: PodcastEpisode[]; next?: number | null }>(
      `/api/podcasts/episodes-by-url?rss_url=${encodeURIComponent(rssUrl)}${after ? `&after=${after}` : ''}`,
      { timeoutMs: 20000 },
    ),
  subscribePodcast: (body: {
    rss_url: string;
    title?: string;
    author?: string;
    image_url?: string;
    itunes_collection_id?: string;
  }) =>
    request<{ status?: string; subscription?: PodcastSubscription }>('/api/podcasts/subscribe', {
      method: 'POST',
      body,
      timeoutMs: 30000,
    }),
  unsubscribePodcast: (id: string) =>
    request<{ status?: string }>(`/api/podcasts/subscriptions/${encodeURIComponent(id)}`, {
      method: 'DELETE',
    }),
  /** Enqueue a podcast episode for download (source_type podcast_enclosure). */
  enqueuePodcastEpisode: (payload: {
    enclosure_url: string;
    guid?: string;
    title?: string;
    show_title?: string;
    thumbnail_url?: string;
    duration_sec?: number;
    podcast_feed_id?: string;
    podcast_rss_url?: string;
  }) =>
    request<{ status?: string; ids?: string[] }>('/api/downloader/queue', {
      method: 'POST',
      body: { items: [{ source_type: 'podcast_enclosure', ...payload }] },
      timeoutMs: 15000,
    }),
  /** Mint a short-lived stream token for an episode enclosure URL. */
  podcastPeek: (enclosureUrl: string) =>
    request<{ stream_token?: string }>('/api/podcasts/enclosure/peek', {
      method: 'POST',
      body: { enclosure_url: enclosureUrl },
      timeoutMs: 20000,
    }),

  // ── Download queue ──
  /** Current download queue + processing flag (seed for the live store slice). */
  getDownloadQueue: () =>
    request<{ is_processing?: boolean; queue?: DownloadQueueItem[]; logs?: string[] }>(
      '/api/downloader/queue/status',
    ),
  /** Reset a failed item back to pending so the pump re-processes it. */
  retryDownload: (id: string) =>
    request<{ status?: string; item?: DownloadQueueItem }>(
      `/api/downloader/queue/${encodeURIComponent(id)}/retry`,
      { method: 'POST' },
    ),
  /** Remove a single item from the queue. */
  removeDownload: (id: string) =>
    request<{ status?: string }>(`/api/downloader/queue/${encodeURIComponent(id)}`, {
      method: 'DELETE',
    }),
  /** Clear every non-downloading item from the queue. */
  clearDownloads: () =>
    request<{ status?: string }>('/api/downloader/queue', { method: 'DELETE' }),
  /** Clear only failed/interrupted items. */
  clearFailedDownloads: () =>
    request<{ status?: string; removed?: number }>('/api/downloader/queue/failed', {
      method: 'DELETE',
    }),

  // ── Settings / system ──
  getDiscoverySettings: () =>
    request<{
      learning_enabled?: boolean;
      autoplay_enabled?: boolean;
      volume_leveling?: boolean;
      dj_mixing?: boolean;
      podcast_country?: string;
    }>('/api/discovery/settings'),
  setPodcastCountry: (country: string) =>
    request<{ podcast_country: string }>('/api/discovery/settings', { method: 'PATCH', body: { podcast_country: country } }),
  setVolumeLeveling: (enabled: boolean) =>
    request<{ volume_leveling?: boolean }>('/api/discovery/settings', {
      method: 'PATCH',
      body: { volume_leveling: enabled },
    }),
  setDjMixing: (enabled: boolean) =>
    request<{ dj_mixing?: boolean }>('/api/discovery/settings', {
      method: 'PATCH',
      body: { dj_mixing: enabled },
    }),
  /** Ask the engine to measure these tracks ahead of its idle sweep. Advisory:
   * the player never waits on the answer. */
  requestLoudness: (trackIds: string[]) =>
    request<{ queued: number }>('/api/loudness/request', {
      method: 'POST',
      body: { track_ids: trackIds },
    }),
  setDiscoveryLearning: (enabled: boolean) =>
    request<{ learning_enabled?: boolean }>('/api/discovery/settings', {
      method: 'PATCH',
      body: { learning_enabled: enabled },
    }),
  setAutoplayEnabled: (enabled: boolean) =>
    request<{ autoplay_enabled?: boolean }>('/api/discovery/settings', {
      method: 'PATCH',
      body: { autoplay_enabled: enabled },
    }),
  /** Whether this account can be reached by a Subsonic client, and when it last was. */
  getSubsonicAccess: () => request<SubsonicAccess>('/api/auth/subsonic'),
  /** Mint a credential. The password is in this response and nowhere else after it. */
  createSubsonicAccess: () =>
    request<SubsonicAccess & { password: string }>('/api/auth/subsonic', { method: 'POST' }),
  revokeSubsonicAccess: () => request<SubsonicAccess>('/api/auth/subsonic', { method: 'DELETE' }),

  getDownloaderConfig: () =>
    request<{
      output_dir?: string;
      quality?: string;
      auto_update_ytdlp?: boolean;
      auto_update_curl_cffi?: boolean;
    }>('/api/downloader/config'),
  setDownloaderConfig: (cfg: {
    quality?: string;
    auto_update_ytdlp?: boolean;
    auto_update_curl_cffi?: boolean;
    output_dir?: string;
  }) =>
    request<{ status?: string }>('/api/downloader/config', { method: 'POST', body: cfg }),
  /** Drop video streams and cap artwork on the files this library holds.
   * `dry_run` reports without touching anything, which is how it should be read
   * first: the pass rewrites files and re-keys track ids. */
  repairLibrary: (dryRun = true) =>
    request<{ status?: string; dry_run?: boolean }>('/api/library/repair', {
      method: 'POST',
      body: { dry_run: dryRun },
      timeoutMs: 60000,
    }),
  cloudSync: () => request<{ status?: string }>('/api/downloader/sync', { method: 'POST', timeoutMs: 60000 }),
  wipeLibrary: () =>
    request<{ status?: string }>('/api/library/wipe', {
      method: 'POST',
      body: { confirm: 'CONFIRM' },
      timeoutMs: 30000,
    }),
  purgeMissing: () =>
    request<{ status?: string; removed?: number }>('/api/library/purge-missing', {
      method: 'POST',
      timeoutMs: 60000,
    }),
};
