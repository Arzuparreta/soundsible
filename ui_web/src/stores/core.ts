/**
 * The store itself: shape, initial value, and the primitives every domain
 * module writes through.
 *
 * `index.ts` had grown to ~3,600 lines covering nine domains. Splitting it
 * starts here, because everything else needs `state`/`setState` and importing
 * them from the barrel would make every domain module circular.
 *
 * `setState` is exported to sibling store modules only — never to components,
 * which go through `actions`.
 */

import { createSignal } from 'solid-js';
import type { Continuation } from '../lib/continuation';
import { createStore, reconcile } from 'solid-js/store';
import {
  detectDeviceName,
  detectFormFactor,
  isTvShell,
  TV_REMOTE_COMMANDS,
  WEB_REMOTE_COMMANDS,
} from '../lib/deviceIdentity';
import { randomId } from '../lib/randomId';

import type {
  DeviceRegistration,
  PreviewPreparation,
  RemotePlaybackState,
} from '../lib/api';
import { storedVolume } from '../lib/audioPreferences';
import type { AutoModeState, AutoProfile } from '../lib/generatedQueue';
import type { PlaybackQueueEntry } from '../lib/playbackQueue';
import { loadVisualPreferences, type InterfaceSize } from '../lib/visualPreferences';
import type {
  CatalogArtist,
  CatalogGenre,
  CatalogYear,
  LibrarySettings,
  PlaylistMap,
  SavedEntry,
  Track,
} from '../types/music';
import type { PodcastSubscription } from '../types/podcast';
import type { CompletedDownload, DownloadQueueItem } from '../types/download';
import { loadTheme, type Theme } from '../boot/themes';
import { readCustomColors } from '../boot/customColors.js';
import type { CustomColors } from '../lib/colorPreferences';


/** The theme vocabulary lives with the boot palette table, which has to stay
 *  import-free; re-exported here because most of the app reaches for it from
 *  the store. */
export type { Theme, ResolvedTheme } from '../boot/themes';
export type RepeatMode = 'off' | 'all' | 'one';
/**
 * `starved` is the end of the queue with nothing to follow *yet* — the generated
 * lane ran dry and the plan that would extend it has not arrived. It is
 * deliberately not `paused`: paused is a decision the listener made, starved is
 * a promise the player still owes them, and something is always on its way to
 * resolve it.
 */
export type PlaybackPhase =
  | 'idle' | 'loading' | 'playing' | 'paused' | 'buffering' | 'recovering' | 'failed' | 'starved';

export interface DownloadsState {
  /** Live queue (pending/downloading/failed). Completed items leave the queue. */
  queue: DownloadQueueItem[];
  /** Requests being prepared or enqueued on this client, by song or episode key. */
  requesting: Record<string, symbol | undefined>;
  /** Whether the engine pump is actively working. */
  isProcessing: boolean;
  /** Ephemeral "just finished" entries, auto-expired ~5s after completion. */
  recent: CompletedDownload[];
  /** Finished downloads whose file the library has not listed yet. A song
   * stays "downloading" through this gap instead of offering ⬇ again for the
   * moment between the engine's `completed` event and the library refresh. */
  landing: DownloadQueueItem[];
}

export interface PlaybackState {
  currentTrack: Track | null;
  isPlaying: boolean;
  /** Audio for `currentTrack` is being resolved/buffered and no sound is out yet.
   * Previews pay a multi-second yt-dlp resolution on the engine, so this is the
   * difference between "the app ignored my tap" and "it is working on it". Also
   * set when a playing track re-buffers mid-stream. */
  isLoading: boolean;
  /** The current track could not be played at all. Keeps the transport showing a
   * retry instead of a dead play button. */
  loadError: boolean;
  /** Detailed transport state; isLoading/loadError remain compatibility views. */
  phase: PlaybackPhase;
  /** Live facts for the current cold internet preview. Cleared for local audio. */
  previewPreparation?: PreviewPreparation | null;
  /** The platform refused `play()` without a fresh gesture. The transport turns
   * this into a visible invitation to tap instead of a player that simply
   * stopped. */
  needsGesture: boolean;
  currentTime: number;
  duration: number;
  queue: PlaybackQueueEntry[];
  index: number;
  shuffle: boolean;
  repeat: RepeatMode;
  /** 0..1, persisted via the audio service. */
  volume: number;
  muted: boolean;
  /** Whether the queue came from a radio session. Reset to false on any
   * non-radio play (playTrack/playFrom without `{ radio: true }`, playNow,
   * playEpisode). The seed COULD already be playing when radio started;
   * see `startRadio` for the keep-currentTrack branch. */
  radioMode: boolean;
  /** True while the radio mix is still loading in the background. The UI
   * badge pulses during this window; falls back to plain radio badge after. */
  radioLoading: boolean;
  /** Track id of the seed used to start the current radio. Useful to
   * preserve the seed vs mix identity without inferring from the queue. */
  radioSeedId: string | null;
  /** Account preference. Generated similar music is always the final lane,
   * behind explicit requests and the finite playback context. */
  autoplayEnabled: boolean;
  continuation: Continuation | null;
  autoplayLoading: boolean;
  /** Play every song at a similar loudness. Account preference, but read from
   * localStorage at startup so the first track of a session is already levelled
   * rather than waiting on a round trip. */
  volumeLeveling: boolean;
  /** Let the DJ mix between songs. Off, the DJ keeps its route and plays each
   * song whole, one after another. Account preference, mirrored in
   * localStorage like `volumeLeveling` for a session restored near a seam. */
  djMixing: boolean;
}

export interface CatalogState {
  artists: CatalogArtist[];
  genres: CatalogGenre[];
  years: CatalogYear[];
  /** A catalog fetch has settled at least once. Same role as `libraryReady`:
   * an empty grid before this is an unanswered question, not an empty shelf. */
  ready: boolean;
  loading: boolean;
  /** Bumped whenever the catalog is refetched. The album grid asks the engine
   * for its own page — ordering and filtering are questions only the engine can
   * answer across the whole library — so it needs a signal saying "the shelf
   * moved, ask again" rather than a copy of the albums to diff against. */
  revision: number;
}

export interface AppState {
  online: boolean;
  device: DeviceRegistration;
  theme: Theme;
  customColors: CustomColors;
  interfaceSize: InterfaceSize;
  highContrast: boolean;
  haptics: boolean;
  loading: boolean;
  /** The last library sync did not complete. What is on screen is whatever we
   * had before — possibly nothing. Lets the empty state say "couldn't reach
   * your station" instead of the untrue "your library is empty". */
  libraryError: boolean;
  /** A library sync has settled at least once, so `library` is now an answer
   * rather than an absence. Anything that treats an empty library as a fact —
   * empty states, discovery seeds — must wait for this instead of reading the
   * boot-time empty array. */
  libraryReady: boolean;
  /** Tracks with a file behind them, as the engine scanned them. */
  library: Track[];
  /** Authoritative server collection; null only for older engines. */
  collectionItems: Track[] | null;
  /** Songs in the library that are not (or not only) a file, newest first.
   * Identity-keyed, so an entry follows its song across a download instead of
   * pointing at one id. `favourite` on an entry is the heart, not the save. */
  saved: SavedEntry[];
  playlists: PlaylistMap;
  librarySettings: LibrarySettings;
  podcastSubscriptions: PodcastSubscription[];
  /** The library's structure as the engine resolved it — the same records and
   * credits any Subsonic client browses. Kept apart from `library` because it
   * answers a different question: `library` is every track, this is what those
   * tracks add up to. */
  catalog: CatalogState;
  playback: PlaybackState;
  autoMode: AutoModeState;
  downloads: DownloadsState;
}

function initialAutoProfile(): AutoProfile {
  const value = localStorage.getItem('auto:profile');
  return value === 'familiar' || value === 'explore' ? value : 'balanced';
}

export { randomId };

/** Random per page load; distinguishes two tabs sharing a persistent device_id. */
const INSTANCE_ID = randomId();

function loadDevice(): DeviceRegistration {
  let id = localStorage.getItem('device_id');
  if (!id) {
    id = randomId();
    localStorage.setItem('device_id', id);
  }
  return {
    device_id: id,
    device_name: localStorage.getItem('device_name') ?? detectDeviceName(),
    device_type: 'web',
    form_factor: detectFormFactor(),
    instance_id: INSTANCE_ID,
    protocol: 1,
    commands: isTvShell() ? [...TV_REMOTE_COMMANDS] : [...WEB_REMOTE_COMMANDS],
  };
}

/** Volume levelling, read synchronously so the first track of a session is
 * already levelled. The account is the source of truth and reconciles a moment
 * later in `initStore`; this mirror is what removes the startup race. */
export const VOLUME_LEVELING_KEY = 'volumeLeveling';

function loadVolumeLeveling(): boolean {
  return localStorage.getItem(VOLUME_LEVELING_KEY) !== 'off';
}

export const DJ_MIXING_KEY = 'djMixing';

function loadDjMixing(): boolean {
  return localStorage.getItem(DJ_MIXING_KEY) !== 'off';
}

function initialState(): AppState {
  const initialVisualPreferences = loadVisualPreferences();
  return {
  online: false,
  device: loadDevice(),
  theme: loadTheme(),
  customColors: readCustomColors(),
  interfaceSize: initialVisualPreferences.interfaceSize,
  highContrast: initialVisualPreferences.highContrast,
  haptics: localStorage.getItem('haptics') !== 'off',
  loading: false,
  libraryError: false,
  libraryReady: false,
  library: [],
  collectionItems: null,
  saved: [],
  playlists: {},
  librarySettings: {},
  podcastSubscriptions: [],
  catalog: {
    artists: [],
    genres: [],
    years: [],
    ready: false,
    loading: false,
    revision: 0,
  },
  playback: {
    currentTrack: null,
    isPlaying: false,
    isLoading: false,
    loadError: false,
    phase: 'idle',
    previewPreparation: null,
    needsGesture: false,
    currentTime: 0,
    duration: 0,
    queue: [],
    index: -1,
    shuffle: false,
    repeat: 'off',
    volume: storedVolume(),
    muted: false,
    radioMode: false,
    radioLoading: false,
    radioSeedId: null,
    autoplayEnabled: true,
    continuation: null,
    autoplayLoading: false,
    volumeLeveling: loadVolumeLeveling(),
    djMixing: loadDjMixing(),
  },
  autoMode: {
    active: false,
    profile: initialAutoProfile(),
    sources: [],
    heard: [],
    avoidedIdentities: [],
    transition: { status: 'idle' },
    pendingDirection: false,
    repairing: false,
    phase: 'idle',
    activity: null,
    plan: {},
    staleSeams: [],
  },
  downloads: {
    queue: [],
    requesting: {},
    isProcessing: false,
    recent: [],
    landing: [],
  },
  };
}
const [state, setState] = createStore<AppState>(initialState());

export function resetAccountState(): void {
  setState(reconcile(initialState(), { merge: false }));
  setNowPlayingOpen(false);
  setResumeState(null);
}

/** Now-Playing sheet open state (UI-only). */
export { state, setState };

/** Now-Playing sheet open state (UI-only). */
export const [nowPlayingOpen, setNowPlayingOpen] = createSignal(false);

/** Cross-device resume candidate: another device's playback state we can pick up.
 * Set once on boot, cleared when the user accepts or dismisses it. */
export const [resumeState, setResumeState] = createSignal<RemotePlaybackState | null>(null);
