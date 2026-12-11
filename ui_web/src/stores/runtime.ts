import { PODCAST_CHECKPOINT_MS } from "../lib/podcastPolicy.generated";
import { installAppearanceAutomation } from '../lib/colorPreferences';
import { preferenceActions, setDeviceNameChangeListener } from './preferences';
import { isAppleMobile } from '../lib/audio/appleMobile';
import type { RuntimeLifetime } from '../lib/runtimeLifetime';
import { syncSavedEntities } from "../lib/savedEntities";
import { refreshSession, user } from "../lib/session";
import { createSocket, type AppSocket, type DeviceCommandAck, type DeviceCommandRequest } from "../lib/socket";
import type { CollectionChanged } from "../lib/generated/eventsContract";
import { dispatchDiscoveryFeedReady } from "../lib/discoveryEvents";
import { api } from "../lib/api";
import { audioService, onProgramEvent, setProgramTransportReporter, type ProgramMediaEventName, type ProgramPlaybackSnapshot } from "../lib/audio";
import { ProgramMediaSession, type MediaSessionSyncReason } from "../lib/mediaSession";
import { recordPlaybackDiagnostic, startAutomaticPlaybackDiagnostics } from "../lib/playbackDiagnostics";
import { takeConnectionFailures } from '../lib/connectionEvidence';
import { recoverConnection } from '../lib/connectionRecovery';
import { bustCovers } from "../lib/media";
import { isPodcastTrack } from "../lib/track";
import { createShortcutHandler, VOLUME_CONTROL_SELECTOR } from "../lib/shortcuts";
import { nudgeVolumeGain } from "../lib/volumeScale";
import { ListeningLearning } from "../lib/listeningLearning";
import { liveHandoffPending } from "../lib/liveHandoff";
import type { Track } from "../types/music";
import { applyVisualPreferences } from "../lib/visualPreferences";
import { applyDownloadEvent } from "./downloads";
import { holdsCollection } from "./library";
import { refreshLinkReading } from "../lib/linkQuality";
import { state, setState, nowPlayingOpen, setNowPlayingOpen } from "./core";
import { remoteStore, setRemoteStore } from "./remoteLink";
import { announceTheme, applyTheme } from "./theme";
import type { EmitPlaybackEvent, PlayerActions, PlaybackAttempt, PublishedPlaybackState } from "./contracts";
export interface RuntimePorts {
  RESUME_HANDOFF_ATTEMPTS: number;
  RESUME_SEARCH_ATTEMPTS: number;
  emitPlaybackEvent: EmitPlaybackEvent;
  updateMediaSession: (track: Track | null, reason?: MediaSessionSyncReason, forceMetadata?: boolean) => void;
  programMediaSession: ProgramMediaSession;
  ensureAutoplay: (force?: boolean) => Promise<boolean>;
  discardFutureSuggestions: (source?: 'autoplay' | 'radio') => void;
  applyVolumeLeveling: (enabled: boolean) => void;
  applyDjMixing: (enabled: boolean) => void;
  clearStallTimer: () => void;
  cancelActiveAttempt: (reason?: string) => void;
  pushPlaybackState: (opts?: {
    keepalive?: boolean;
    body?: PublishedPlaybackState;
  }) => Promise<number | null>;
  startSessionSync: () => void;
  handleDeviceCommand: (payload: DeviceCommandRequest, ack?: (response: DeviceCommandAck) => void) => Promise<void>;
  unmatchedSelection: {
    queueId: string;
    paused: boolean;
  } | null;
  beginLoad: () => number;
  onEnded: () => void;
  activeAttempt: PlaybackAttempt | null;
  onPlaybackFailed: (generation: number, reason?: string, media?: Record<string, number | boolean>) => void;
  loadGeneration: number;
  scheduleStallRecovery: (delayMs?: number) => void;
  STARTUP_RECOVERY_MS: number;
  STALL_RECOVERY_MS: number;
  rememberDjExploration: () => void;
  consecutiveLoadFailures: number;
  flushWhenAudible: () => void;
  stageNext: () => void;
  emitAttempt: (attempt: PlaybackAttempt, phase: string, terminalState: string, extra?: Record<string, number | boolean>, failureReason?: string) => void;
  podcastProgressSavedAt: number;
  savePodcastProgress: (completed?: boolean, position?: number) => void;
  listeningLearning: ListeningLearning;
  evaluateDjRunway: () => void;
  watchRunway: (snapshot: ProgramPlaybackSnapshot) => void;
  updatePositionState: (reason?: MediaSessionSyncReason) => void;
  revalidatePreparation: () => void;
  resumeFromStarved: () => void;
  actions: Pick<PlayerActions, 'autoSkip' | 'cycleRepeat' | 'enterAutoMode' | 'exitAutoMode' | 'loadDownloads' | 'next' | 'pausePlayback' | 'playTrack' | 'prev' | 'resumePlayback' | 'seek' | 'seekBy' | 'setVolume' | 'syncLibrary' | 'syncLibrarySoon' | 'toggleFavouriteTrack' | 'toggleMute' | 'togglePlay' | 'toggleShuffle'>;
  osSeekStep: () => number;
  loudnessAsked: Set<string>;
  sessionOutOfDate: () => boolean;
  playbackStateBody: (override?: Partial<{
    track: Track | null;
    position_sec: number;
    is_playing: boolean;
  }>) => PublishedPlaybackState;
  livePosition: () => number;
  searchForResume: (attempts: number) => Promise<void>;
}

/** Owns runtime behaviour; cross-domain work enters through explicit ports. */
export interface StoreInitOptions {
  /** Use a surface-specific palette without changing the shared browser preference. */
  fixedTheme?: 'dark';
  /** Install global desktop/player keyboard shortcuts (disabled on D-pad TV surfaces). */
  desktopShortcuts?: boolean;
  /** Optional explicit remote command allow-list applied to `state.device.commands`. */
  remoteCommands?: readonly string[];
  /** Skip loading the regular Soundsible library and downloads on isolated surfaces such as Classic. */
  skipLibrarySync?: boolean;
  /** Skip pre-warming the regular Soundsible discovery feed on isolated surfaces such as Classic. */
  skipDiscoverWarmup?: boolean;
  /** Disable regular Soundsible autoplay suggestions on surfaces owning their own continuation (such as Classic). */
  disableAutoplay?: boolean;
}

export function createRuntime(ports: RuntimePorts, lifetime: RuntimeLifetime) {
  let socket: AppSocket | null = null;
  function displayMode(): string {
    if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return 'unknown';
    return window.matchMedia('(display-mode: standalone)').matches || (window.navigator as Navigator & {
      standalone?: boolean;
    }).standalone === true ? 'standalone' : 'browser';
  }
  function installAudioUnlock(): void {
    if (typeof window === 'undefined') return;
    const unlock = () => {
      recordPlaybackDiagnostic('gesture.audio_unlock');
      audioService.unlockAudio();
      // A generic tap may initialize audio, but only Play may lift a pause.
    };
    // Capture, so it runs ahead of the click handler that starts the first track.
    lifetime.listen(window, 'pointerdown', unlock, {
      capture: true
    });
    lifetime.listen(window, 'touchend', unlock, {
      capture: true
    });
    lifetime.listen(window, 'keydown', unlock, {
      capture: true
    });
  }
  function initStore(options?: StoreInitOptions): void {
    if (socket) return;
    if (options?.remoteCommands) {
      setState('device', 'commands', [...options.remoteCommands]);
    }
    lifetime.start();
    if (options?.disableAutoplay) {
      setState('playback', 'autoplayEnabled', false);
    }
    const diagnosticUser = user()?.id;
    if (diagnosticUser) lifetime.own(startAutomaticPlaybackDiagnostics({
      userId: diagnosticUser,
      deviceId: state.device.device_id,
      platform: isAppleMobile(navigator) ? `ios-reported-${navigator.userAgent.match(/OS ([\d_]+)/)?.[1]?.replaceAll('_', '.') ?? 'unknown'}` : 'other',
      displayMode: displayMode()
    }, api.sendPlaybackTrace, () => user()?.id === diagnosticUser, import.meta.env.DEV));

    // Read now, spent later. Live clears the marker as soon as it has opened the
    // room it was sent here to open, and that can happen before the library sync
    // this decision waits on has come back.
    const resumeAttempts = liveHandoffPending() ? ports.RESUME_HANDOFF_ATTEMPTS : ports.RESUME_SEARCH_ATTEMPTS;
    installAudioUnlock();
    ports.programMediaSession.setReporter(event => {
      ports.emitPlaybackEvent('ui_media_session_sync', {
        metadata_revision: event.revision,
        source_playing: event.sourcePlaying,
        state_matches: event.expectedState === event.declaredState
      }, {
        media_session_state: event.declaredState,
        sync_reason: event.reason,
        display_mode: displayMode()
      });
    });
    setProgramTransportReporter(event => {
      ports.emitPlaybackEvent(event.kind === 'inactive_deck_play' ? 'ui_inactive_deck_play' : 'ui_program_transport', {
        active_deck: event.activeIndex,
        dominant: event.dominant,
        hidden: event.hidden,
        deck_0_playing: event.deck0Playing,
        deck_1_playing: event.deck1Playing
      }, {
        transport_action: event.kind,
        transport_origin: event.origin,
        mix_phase: event.mixPhase,
        display_mode: displayMode()
      });
      // A stale element just tried to reclaim the platform session. Publish the
      // canonical programme again after the audio layer has stopped it.
      if (event.kind === 'inactive_deck_play' && state.playback.currentTrack) {
        ports.updateMediaSession(state.playback.currentTrack, 'source_anomaly', true);
      }
    });
    applyVisualPreferences({
      interfaceSize: state.interfaceSize,
      highContrast: state.highContrast
    });
    if (options?.fixedTheme) {
      applyTheme(options.fixedTheme);
    } else {
      lifetime.own(installAppearanceAutomation(() => ({ theme: state.theme, colors: state.customColors }), preferenceActions.setTheme));
      applyTheme(state.theme);
      // Catch the shell up on a preference chosen before it could be told.
      announceTheme();
    }
    try {
      void api.getDiscoverySettings().then(lifetime.guard(settings => {
        if (!options?.disableAutoplay && typeof settings.autoplay_enabled === 'boolean') {
          setState('playback', 'autoplayEnabled', settings.autoplay_enabled);
          if (!state.playback.continuation) {
            if (settings.autoplay_enabled) queueMicrotask(() => void ports.ensureAutoplay());
            else ports.discardFutureSuggestions('autoplay');
          }
        }
        // Reconcile the localStorage mirror the store booted from. A ramp
        // rather than a jump, so a device that disagreed with the account
        // corrects itself without a lurch a second into the session.
        if (typeof settings.volume_leveling === 'boolean' && settings.volume_leveling !== state.playback.volumeLeveling) {
          ports.applyVolumeLeveling(settings.volume_leveling);
        }
        if (typeof settings.dj_mixing === 'boolean' && settings.dj_mixing !== state.playback.djMixing) {
          ports.applyDjMixing(settings.dj_mixing);
        }
      })).catch(lifetime.guard(() => {}));
    } catch {
      // Test doubles and older engines may not expose this setting yet.
    }

    /** The store consumes one programme, never either implementation deck. */
    const a = {
      addEventListener: (type: ProgramMediaEventName, handler: (snapshot: ProgramPlaybackSnapshot, event: Event) => void) => lifetime.own(onProgramEvent(type, lifetime.guard(handler)))
    };
    a.addEventListener('sourcesettled', () => {
      // Retiring/preloading a source can change WebKit's selected media element.
      // Reconcile after ownership changes, even while hidden, without play().
      ports.updateMediaSession(state.playback.currentTrack, 'sources_settled');
    });
    a.addEventListener('outputhealth', () => {
      const health = audioService.outputHealth();
      if (health === 'healthy') return;
      ports.clearStallTimer();
      if (health === 'recovering') {
        setState('playback', {
          isPlaying: false,
          isLoading: true,
          phase: 'recovering'
        });
      } else {
        ports.cancelActiveAttempt('output_recovery_failed');
        setState('playback', {
          isPlaying: false,
          isLoading: false,
          phase: 'paused',
          needsGesture: true
        });
      }
      ports.updateMediaSession(state.playback.currentTrack, 'output_change');
      ports.pushPlaybackState();
    });
    a.addEventListener('play', () => {
      setState('playback', 'isPlaying', true);
      ports.pushPlaybackState();
    });
    a.addEventListener('pause', () => {
      // The outgoing song stopping for a selection that is still being matched.
      if (ports.unmatchedSelection && !ports.unmatchedSelection.paused) return;
      ports.beginLoad();
      ports.clearStallTimer();
      if (state.playback.phase === 'loading' || state.playback.phase === 'recovering') ports.cancelActiveAttempt('program_pause');
      setState('playback', {
        isPlaying: false,
        isLoading: false,
        phase: 'paused'
      });
      ports.updateMediaSession(state.playback.currentTrack, 'paused');
      ports.pushPlaybackState();
    });
    a.addEventListener('ended', () => ports.onEnded());
    lifetime.own(audioService.setGaplessBoundaryHandler?.(() => {
      if (state.playback.repeat === 'one') return;
      ports.actions.next('ended');
    }) ?? (() => {}));
    a.addEventListener('error', snapshot => {
      // `stop()` clears src, which some engines report as an error. Nothing is
      // loaded and nothing is expected to be — not a playback failure.
      if (!snapshot.hasSource) return;
      // Restoring this device's last session primes the track while leaving it
      // paused. A stale or temporarily unreachable stream may reject that
      // best-effort preload, but nobody asked Soundsible to play it. Only a real
      // playback attempt is allowed to fail visibly.
      if (!ports.activeAttempt) return;
      ports.onPlaybackFailed(ports.loadGeneration, 'media_error', {
        media_error_code: snapshot.mediaErrorCode,
        network_state: snapshot.networkState,
        ready_state: snapshot.readyState
      });
    });
    // A seek the listener asked for. Remembered so that the `waiting` it is about
    // to cause is not filed as a stream that died.
    a.addEventListener('seeking', () => {
      if (ports.activeAttempt) ports.activeAttempt.seekPending = true;
    });
    // Buffering, both cold (nothing has sounded yet) and mid-track. Either way the
    // transport shows progress instead of a stuck play button — but only the second
    // one is a delivery failure, and they are counted apart.
    a.addEventListener('waiting', () => {
      if (!state.playback.currentTrack) return;
      const attempt = ports.activeAttempt;
      if (attempt && attempt.bufferStartedAt === null) {
        attempt.bufferStartedAt = performance.now();
        if (attempt.audibleAt !== null) {
          if (attempt.seekPending) attempt.seekRebufferCount += 1;else attempt.rebufferCount += 1;
        }
      }
      setState('playback', {
        isLoading: true,
        phase: 'buffering'
      });
      // A wait long enough to notice is a wait worth explaining. The reading is
      // throttled inside, so a track that stalls repeatedly asks once.
      void refreshLinkReading();
      ports.scheduleStallRecovery(attempt?.audibleAt == null ? ports.STARTUP_RECOVERY_MS : ports.STALL_RECOVERY_MS);
    });
    a.addEventListener('canplay', () => {
      // `canplay` can precede actual audio by a noticeable amount; `playing` is
      // the only event that closes the user's click-to-sound attempt.
      const attempt = ports.activeAttempt;
      if (attempt && attempt.canPlayAt === null) attempt.canPlayAt = performance.now();
    });
    // First 'playing' after a user-initiated load → click-to-sound latency.
    a.addEventListener('playing', snapshot => {
      ports.rememberDjExploration();
      ports.clearStallTimer();
      setState('playback', {
        isLoading: false,
        loadError: false,
        phase: 'playing'
      });
      ports.updateMediaSession(state.playback.currentTrack, 'playing');
      ports.consecutiveLoadFailures = 0;
      ports.flushWhenAudible();
      // Only verified previews can reach this deck, so staging here reads the
      // engine's disk cache instead of competing with the track that just began.
      ports.stageNext();
      const attempt = ports.activeAttempt;
      if (!attempt || state.playback.currentTrack?.id !== attempt.trackId) return;
      const now = performance.now();
      const spell = attempt.bufferStartedAt === null ? 0 : Math.max(0, now - attempt.bufferStartedAt);
      attempt.bufferStartedAt = null;
      if (attempt.audibleAt === null) attempt.startupStallMs += spell;else attempt.rebufferMs += spell;
      attempt.seekPending = false;
      if (attempt.audibleAt === null) {
        attempt.audibleAt = now;
        // No stall counters here. At this instant nothing can have stalled yet —
        // the sound has only just started — so any number reported here describes
        // the wait that `click_to_playing_ms` already describes. `ui_play_delivery`
        // asks the stall question at a time when it has an answer.
        ports.emitAttempt(attempt, 'ui_click_to_playing', 'playing', {
          click_to_playing_ms: Math.round(now - attempt.startedAt),
          ...(attempt.loadedMetadataAt === null ? {} : {
            loadedmetadata_ms: Math.round(attempt.loadedMetadataAt - attempt.startedAt)
          }),
          ...(attempt.canPlayAt === null ? {} : {
            canplay_ms: Math.round(attempt.canPlayAt - attempt.startedAt)
          }),
          startup_stall_ms: Math.round(attempt.startupStallMs),
          recovery_count: attempt.recoveryCount,
          ready_state: snapshot.readyState,
          network_state: snapshot.networkState,
          buffered_ahead_ms: Math.max(0, Math.round((snapshot.bufferedEnd - snapshot.position) * 1000))
        });
      } else if (attempt.recoveryCount > attempt.reportedRecoveryCount) {
        ports.emitAttempt(attempt, 'ui_recovery_succeeded', 'playing', {
          rebuffer_count: attempt.rebufferCount,
          rebuffer_ms: Math.round(attempt.rebufferMs),
          recovery_count: attempt.recoveryCount
        });
        attempt.reportedRecoveryCount = attempt.recoveryCount;
      }
    });
    a.addEventListener('timeupdate', snapshot => {
      const position = snapshot.position;
      setState('playback', 'currentTime', position);
      if (Date.now() - ports.podcastProgressSavedAt >= PODCAST_CHECKPOINT_MS) ports.savePodcastProgress();
      ports.listeningLearning.update(state.playback.currentTrack, position, snapshot.playing);
      if (snapshot.playing) ports.rememberDjExploration();
      ports.evaluateDjRunway();
      ports.watchRunway(snapshot);
    });
    const setDur = (snapshot: ProgramPlaybackSnapshot) => {
      setState('playback', 'duration', snapshot.duration);
      ports.updatePositionState();
    };
    a.addEventListener('durationchange', setDur);
    a.addEventListener('loadedmetadata', snapshot => {
      const attempt = ports.activeAttempt;
      if (attempt && attempt.loadedMetadataAt === null) attempt.loadedMetadataAt = performance.now();
      setDur(snapshot);
    });
    // A seek from anywhere — our transport, the lock screen, a car button — has
    // to re-anchor the OS scrubber or it keeps counting from the old position.
    a.addEventListener('seeked', () => ports.updatePositionState('seeked'));
    a.addEventListener('ratechange', () => ports.updatePositionState());
    let hiddenSince: number | null = null;
    lifetime.listen(document, 'visibilitychange', () => {
      if (document.visibilityState === 'hidden') ports.savePodcastProgress();
      if (document.visibilityState === 'hidden') {
        hiddenSince = Date.now();
        return;
      }
      // Coming back from a freeze. The store's clock stopped where the page did,
      // so anything derived from it — the scrubber, the OS position, the DJ
      // runway — has been reading a position the music left behind long ago.
      const wasPlaying = state.playback.isPlaying;
      const snapshot = audioService.snapshot();
      const position = snapshot.position;
      const drift = Math.abs(position - (state.playback.currentTime || 0));
      if (state.playback.currentTrack) {
        const nextPhase = snapshot.playing
          ? 'playing'
          : state.playback.phase === 'playing' || state.playback.phase === 'buffering'
            ? 'paused'
            : state.playback.phase;
        setState('playback', {
          currentTime: position,
          duration: snapshot.duration > 0 ? snapshot.duration : state.playback.duration,
          isPlaying: snapshot.playing,
          phase: nextPhase,
        });
        // The element is the authority after a spell asleep, and the OS card may
        // have been reading a state nobody corrected while the page was frozen.
        ports.updateMediaSession(state.playback.currentTrack, 'visibility_resume', true);
        if (wasPlaying !== snapshot.playing || drift > 1) {
          void ports.pushPlaybackState();
        }
        if (hiddenSince !== null && drift > 1) {
          ports.emitPlaybackEvent('ui_visibility_resume', {
            hidden_sec: Math.round((Date.now() - hiddenSince) / 1000),
            drift_sec: Math.round(drift)
          });
        }
      }
      hiddenSince = null;
      ports.revalidatePreparation();
      // Whatever stopped while we were away gets one more chance now.
      ports.resumeFromStarved();
      if (state.playback.phase === 'buffering') {
        const attempt = ports.activeAttempt;
        ports.scheduleStallRecovery(attempt?.audibleAt == null ? ports.STARTUP_RECOVERY_MS : ports.STALL_RECOVERY_MS);
      }
    });
    // Page Lifecycle's counterpart to the above, fired on the document: iOS can
    // freeze a backgrounded page outright, and a page that is thawed rather than
    // merely revealed does not always get a `visibilitychange` of its own.
    lifetime.listen(document, 'resume', () => {
      ports.revalidatePreparation();
      ports.resumeFromStarved();
    });
    ports.programMediaSession.installActions({
      play: () => ports.actions.resumePlayback('media_session'),
      pause: () => ports.actions.pausePlayback('media_session'),
      next: () => {
        if (state.autoMode.active) void ports.actions.autoSkip();else ports.actions.next();
      },
      previous: () => ports.actions.prev(),
      seekTo: position => ports.actions.seek(position),
      seekBackward: offset => ports.actions.seekBy(-(offset ?? ports.osSeekStep())),
      seekForward: offset => ports.actions.seekBy(offset ?? ports.osSeekStep())
    });
    socket = createSocket();
    const ownedSocket = socket;
    for (const failure of takeConnectionFailures()) recordPlaybackDiagnostic('connection.boot_failure', { ...failure });
    socket.on('connect_error', lifetime.guard(() => recordPlaybackDiagnostic('connection.state', {
      state: 'offline', reason: 'socket_connect_error'
    })));
    const reconnect = () => {
      if (document.visibilityState !== 'hidden' && !ownedSocket.connected) ownedSocket.connect();
    };
    lifetime.listen(window, 'online', reconnect);
    lifetime.listen(window, 'pageshow', reconnect);
    lifetime.listen(document, 'visibilitychange', reconnect);
    lifetime.listen(document, 'resume', reconnect);
    lifetime.own(() => {
      ownedSocket.disconnect();
      socket = null;
    });
    lifetime.own(() => {
      setProgramTransportReporter(null);
      ports.programMediaSession.setReporter(null);
      ports.programMediaSession.uninstallActions();
    });
    let socketConnected = false;
    const emitDeviceRegistration = (force = false): void => {
      if (!socket) return;
      if (!force && !socket.connected && !socketConnected) return;
      const registration = { ...state.device, commands: [...state.device.commands] };
      socket.emit('playback_register', registration);
      void api.registerDevice(registration).catch(lifetime.guard(() => {}));
    };
    let renameTimer: ReturnType<typeof setTimeout> | null = null;
    setDeviceNameChangeListener(() => {
      if (renameTimer) clearTimeout(renameTimer);
      renameTimer = setTimeout(() => {
        renameTimer = null;
        emitDeviceRegistration();
      }, 100);
    });
    lifetime.own(() => {
      if (renameTimer) {
        clearTimeout(renameTimer);
        renameTimer = null;
      }
      setDeviceNameChangeListener(null);
    });
    socket.on('connect', lifetime.guard(() => {
      socketConnected = true;
      recordPlaybackDiagnostic('connection.state', { state: 'online' });
      if (!options?.skipLibrarySync) void syncSavedEntities();
      ports.revalidatePreparation();
      setState('online', true);
      if (!options?.skipLibrarySync && state.libraryError) void ports.actions.syncLibrary();
      emitDeviceRegistration(true);
      remoteStore()?.onRemoteConnect();
      if (!options?.skipLibrarySync) void ports.actions.loadDownloads(); // re-seed the queue after a (re)connect
      // The station is reachable again: if the music ran out while it was not,
      // this is the moment that ends the silence.
      ports.resumeFromStarved();
    }));
    socket.on('disconnect', lifetime.guard((reason?: string) => {
      socketConnected = false;
      recordPlaybackDiagnostic('connection.state', { state: 'offline', reason: 'socket_disconnected' });
      setState('online', false);
      // The station drops a socket whose credential lapsed — including a
      // revoked TV/session credential — and Socket.IO never retries a
      // server-side disconnect on its own. Reconnect once synchronously and
      // refresh auth so a revoked session returns to sign-in.
      if (reason === 'io server disconnect') {
        reconnect();
        void refreshSession().catch(() => {});
      }
    }));
    // A sweep measured more of the library. Nothing re-levels mid-song; the new
    // numbers ride the refreshed library and apply from the next track on.
    socket.on('loudness_updated', lifetime.guard(() => {
      // New numbers landed, so what was asked for before is now answerable from
      // the library. Anything still missing after the resync is worth asking again.
      ports.loudnessAsked.clear();
      if (!options?.skipLibrarySync) ports.actions.syncLibrarySoon();
    }));
    // The collection events carry the sync cursor of the collection after the
    // change; the store already holding it (this device made the change, or
    // pulled since) has nothing to read.
    socket.on('library_updated', lifetime.guard((payload?: CollectionChanged) => {
      // Cover edits on another device only reach this tab through this event —
      // bust the local cache-buster so the new art is fetched instead of the
      // long-lived cached image. Gated on the flag so unrelated library changes
      // (scans, renames, deletes) don't force every visible cover to refetch.
      if (payload?.cover_changed) bustCovers();
      // Shares the coalescing window with download completions, which arrive for
      // the same writes moments earlier.
      if (!options?.skipLibrarySync && !holdsCollection(payload?.cursor)) ports.actions.syncLibrarySoon();
    }));
    // The collection changes without the library changing — a song saved or
    // hearted on another device, or a catalog row that just finished resolving to
    // a playable video.
    socket.on('saved_entities_updated', lifetime.guard((payload?: CollectionChanged) => {
      if (!options?.skipLibrarySync && !holdsCollection(payload?.cursor)) void syncSavedEntities();
    }));
    socket.on('favourites_updated', lifetime.guard((payload?: CollectionChanged) => {
      if (options?.skipLibrarySync || holdsCollection(payload?.cursor)) return;
      if (state.collectionItems !== null) {
        ports.actions.syncLibrarySoon();
        return;
      }
      void api.getSaved().then(lifetime.guard(saved => setState('saved', saved))).catch(lifetime.guard(() => {}));
    }));
    socket.on('downloader_update', lifetime.guard(data => applyDownloadEvent(data ?? {})));
    socket.on('discovery_feed_ready', lifetime.guard(data => dispatchDiscoveryFeedReady(data ?? {})));

    // ── Remote control: this device acts on commands from another device. ──
    socket.on('device_command', lifetime.guard((payload, ack) => {
      void ports.handleDeviceCommand(payload, ack);
    }));
    // Controlling other devices loads with the socket, not with the first paint.
    void import('./remote').then(lifetime.guard(m => {
      m.attachRemoteSocket(ownedSocket, lifetime);
      setRemoteStore(m);
    }));

    ports.startSessionSync();

    // Keep the published position fresh while playing (and retry any failed
    // session publication while paused).
    lifetime.setInterval(() => {
      if (!state.playback.currentTrack) return;
      if (state.playback.isPlaying || ports.sessionOutOfDate()) void ports.pushPlaybackState();
    }, 15000);
    const pushStateOnUnload = () => {
      ports.savePodcastProgress();
      if (!state.playback.currentTrack) return;
      ports.pushPlaybackState({
        keepalive: true,
        body: ports.playbackStateBody({
          position_sec: ports.livePosition(),
          is_playing: false
        })
      });
    };
    lifetime.listen(window, 'beforeunload', pushStateOnUnload);
    lifetime.listen(window, 'pagehide', pushStateOnUnload);
    if (!options?.skipLibrarySync) {
      const currentLibrary = lifetime.capture();
      lifetime.own(recoverConnection(async () => {
        await ports.actions.syncLibrary();
        if (!currentLibrary()) return true;
        if (state.libraryError) return false;
        ports.searchForResume(resumeAttempts);
        return true;
      }));
      void ports.actions.loadDownloads();
    }
    if (!options?.skipDiscoverWarmup) {
      // Warm the discovery feed so Search and Podcasts render cached rails instantly.
      void import('../lib/discover').then(lifetime.guard(m => {
        lifetime.own(m.resetDiscover);
        m.ensureDiscover();
      }));
      void import('../lib/discoveryFeedStore').then(lifetime.guard(m => {
        lifetime.own(m.resetDiscoveryFeed);
      }));
    }

    // Global keyboard shortcuts (desktop). The decision table lives in
    // lib/shortcuts so it can be tested without a DOM; the store only supplies
    // the context snapshot and the callbacks. Disabled on D-pad TV surfaces so
    // arrow/Enter keys stay owned by spatial remote navigation.
    if (typeof window !== 'undefined' && options?.desktopShortcuts !== false) {
      // While another device is controlled the shortcuts act on it, as every player control does.
      const shown = () => {
        const m = remoteStore();
        return m?.remoteTarget()
          ? { playback: m.remotePlayback, autoMode: m.remoteAutoMode, actions: m.remoteActionsFor(ports.actions as PlayerActions) }
          : { playback: state.playback, autoMode: state.autoMode, actions: ports.actions };
      };
      const can = (command: string) => remoteStore()?.remoteCan(command) ?? true;
      lifetime.listen(window, 'keydown', createShortcutHandler(() => ({
        autoModeActive: shown().autoMode.active,
        nowPlayingOpen: nowPlayingOpen(),
        autoModeAvailable: !shown().playback.currentTrack || !isPodcastTrack(shown().playback.currentTrack!),
        // Asked of the browser per key rather than tracked with pointer events:
        // a control removed under the cursor, or a window left and re-entered,
        // can never leave a stale "hovered" behind.
        volumeHovered: document.querySelector(`${VOLUME_CONTROL_SELECTOR}:hover`) !== null
      }), {
        togglePlay: () => shown().actions.togglePlay(),
        // Auto Mode owns the queue: skipping has to go through the generated
        // session coordinator
        // so it can pick a replacement, not walk a queue it is rewriting.
        next: () => {
          if (shown().autoMode.active) void shown().actions.autoSkip();else shown().actions.next();
        },
        prev: () => shown().actions.prev(),
        seekBy: delta => shown().actions.seek(Math.max(0, shown().playback.currentTime + delta)),
        // `setVolume` clamps, and already lifts mute when the level goes
        // above zero — turning it up is a request to hear something.
        nudgeVolume: delta => {
          if (can('transport.set_volume')) shown().actions.setVolume(nudgeVolumeGain(shown().playback.volume, delta));
        },
        toggleMute: () => {
          if (can('transport.set_muted')) shown().actions.toggleMute();
        },
        toggleShuffle: () => shown().actions.toggleShuffle(),
        cycleRepeat: () => shown().actions.cycleRepeat(),
        toggleFavourite: () => {
          const track = shown().playback.currentTrack;
          // Whatever is playing can be saved — owning the file is not a
          // precondition, only being a song is (podcasts have their own shelf).
          if (track && !isPodcastTrack(track)) ports.actions.toggleFavouriteTrack(track);
        },
        enterAutoMode: () => shown().actions.enterAutoMode(),
        exitAutoMode: () => shown().actions.exitAutoMode(),
        closeNowPlaying: () => setNowPlayingOpen(false),
        // Loaded on use: lib/searchFocus imports the stores, so a static
        // import would close a cycle back into this file.
        focusSearch: () => void import('../lib/searchFocus').then(m => m.openSearch())
      }));
    }
  }
  const domainActions = {};
  return {
    actions: domainActions,
    initStore
  };
}
