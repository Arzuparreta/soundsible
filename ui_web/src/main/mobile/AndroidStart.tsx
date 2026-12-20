import { openTrackMenu } from '../components/trackActions';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import { openMetadataEditor } from '../components/MetadataEditor';
import { openPlaylistPicker } from '../components/PlaylistPicker';
import Login, { SessionError, SessionField, SessionForm, SessionHint, SessionInput, SessionScreen } from '../../shell/Login';
import { Stack } from '../../design/Stack';
import Button from '../../design/Button';
import { nativeCopy } from './clipboard';
import { chooseNativeImport } from './import';
import SharedPlayer from './SharedPlayer';
import NativeSettingsAbout from './SettingsAbout';
import { actions as sharedActions, applyDownloadEvent, collectionItemId, state as sharedState } from '../../stores';
import { bustCovers } from '../../lib/media';
import { savedFromTrack } from '../../lib/saved';
import { holdsCollection, syncLibrary } from '../../stores/library';
import type { DownloadEvent } from '../../types/download';
import { syncSavedEntities } from '../../lib/savedEntities';
import { toast } from '../../lib/toast';
import { NativeLive } from './Live';
import NativeInvite from './Invite';
import { nativeInviteLink } from './inviteLink';
import { nativeDevices, type NativeDeviceState } from './devices';
import { createNativeRemote } from './remote';
import { createRemoteProgramTransport } from '../lib/program/remoteTransport';
import { openConnectSheet } from '../../shell/ConnectSheet';
import { createNativeResume } from './resume';
import { claimPairing, pairingCode, pairingPayload, PairingError, type PairingTarget } from './pairing';
import type { NativeInstallation } from './NativePlayerShell';
import { createEffect, createMemo, createSignal, on, onCleanup, onMount, Show } from 'solid-js';
import { t } from '../../lib/i18n';
import { createAccountRefresh } from './accountRefresh';
import type { Track } from '../../types/music';
import { ApiError, request, setUnauthorizedHandler } from '../../lib/http';
import type { User } from '../../lib/session';
import { nativeShareTrack } from './share';
import { createIncomingLinks } from './incoming';
import IncomingSong from './IncomingSong';
import { engine, useEngine, watchEngine } from './engine';
import { dispatchDiscoveryFeedReady } from '../../lib/discoveryEvents';
import type { CollectionChanged, DiscoveryFeedReady } from '../../lib/generated/eventsContract';
import { createNativeFileDeletion } from './fileDeletion';
import { openNativeMetadataEditor } from './metadataEditor';
import { retireNativeSource } from './sourceRetirement';
import { nativeProgramTransport, mixedProgram } from './playback';
import { createProgramRuntime, type ProgramCommand, type ProgramState } from '../lib/program/runtime';
import { ContextMenuOutlet, dismissContextMenu } from '../../lib/contextMenu';
import { discardOverlays } from '../../lib/overlay';
import { ToastOutlet } from '../../lib/toast';
import { queueTrack } from '../lib/program/tracks';
import { createAutoOfflineDownloads } from './autoOfflineDownloads';
import { offline, availableProgram, acquiredMusic, preferOfflineTracks, type OfflineState, type OfflineCommand } from './offline';
import { offlineActions, openOfflineManager, trackOfflineState } from './OfflineManager';
import styles from './AndroidStart.module.css';

export default function AndroidStart(props: { installation: NativeInstallation; switchLibrary: () => Promise<void> }) {
  const [program, setProgram] = createSignal<ProgramState | null>(null);
  const [programPending, setProgramPending] = createSignal(false);
  let generation = -1;
  let authFailureHandled = false;
  const runtime = createProgramRuntime(nativeProgramTransport, {
    state: state => {
      setProgram(state);
      if (state?.errorStatus === 401 && !authFailureHandled) { authFailureHandled = true; void expireSession(); }
    },
    pending: setProgramPending,
    error: () => { if (user()) toast.error(t('common.loadFailed')); else setError(t('common.loadFailed')); },
  });
  // While another device is controlled, the player surfaces read its program and send it their commands.
  const [remoteProgram, setRemoteProgram] = createSignal<ProgramState | null>(null);
  const [remotePending, setRemotePending] = createSignal(false);
  const controlling = () => remote.control.target() !== null;
  const shown = () => (controlling() ? remoteProgram() : program());
  const shownPending = () => (controlling() ? remotePending() : programPending());
  const execute = (command: ProgramCommand) => (controlling() ? remoteRuntime.execute(command) : runtime.execute(command));
  function bindPrograms() { void Promise.all([runtime.bind(generation), remoteRuntime.bind(generation)]); }
  const [origin, setOrigin] = createSignal('');
  const [server, setServer] = createSignal('');
  const [user, setUser] = createSignal<User | null>(null);
  const [needsLogin, setNeedsLogin] = createSignal(false);
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal('');
  const [stale, setStale] = createSignal(false);
  const [eventsOnline, setEventsOnline] = createSignal(false);
  const { song: incoming, invitation: incomingInvite } = createIncomingLinks();
  const incomingSong = (): Track | null => {
    const capsule = incoming.selection()?.capsule;
    if (!capsule) return null;
    return sharedState.library.find(track => (track.youtube_id === capsule.yt || track.source === 'preview' && track.id === capsule.yt)) ?? {
      id: capsule.yt, source: 'preview', youtube_id: capsule.yt, title: capsule.title, artist: capsule.artist,
      album: capsule.album, duration: capsule.duration ?? 0,
    } as Track;
  };
  const incomingPlayable = () => {
    const track = incomingSong();
    return !!track && (!stale() || !!offlineState() && availableProgram([track], 0, offlineState()!).index === 0);
  };
  const [offlineState, setOfflineState] = createSignal<OfflineState | null>(null);
  async function offlineCommand(command: OfflineCommand) {
    const current = epoch;
    try {
      const result = await offline.command({ ...command, ...(command.action === 'prepare' ? { playlists: sharedState.playlists } : {}), generation });
      if (current === epoch) {
        const lostProfile = !result.user && !!offlineState()?.user && !!user();
        if (JSON.stringify(result) !== JSON.stringify(offlineState())) setOfflineState(result);
        if (lostProfile) await expireSession();
      }
    } catch {
      if (current === epoch) {
        await restoreOffline(false).catch(() => {});
        if (current === epoch) toast.error(t(command.action === 'remove' ? 'android.offlineRemovalFailed' : 'android.offlineFailed'));
      }
    }
  }
  const autoOfflineEnabled = () => offlineState()?.autoOffline !== false;
  const autoOfflineTracker = createAutoOfflineDownloads({
    enabled: () => !!user() && !stale() && autoOfflineEnabled(),
    canStartNow: () => document.visibilityState === 'visible',
    existingItems: () => offlineState()?.items ?? [],
    prepare(tracks) {
      if (generation < 0 || !tracks.length) return;
      void offlineCommand({ action: 'prepare', tracks, playlists: sharedState.playlists });
    },
  });
  createEffect(() => {
    if (!user() || stale()) return;
    autoOfflineTracker.reconcileLibrary(sharedState.library);
  });
  async function restoreOffline(restoreLibrary = true, duringStartup = false) {
    const current = epoch;
    const result = await offline.command({ action: 'state', generation });
    const account = user();
    if (current !== epoch || (account && result.user && result.user.id !== account.id)) return;
    const lostProfile = !result.user && !!offlineState()?.user && !!account;
    if (JSON.stringify(result) !== JSON.stringify(offlineState())) setOfflineState(result);
    if (lostProfile) { await expireSession(); return; }
    if (restoreLibrary && (stale() || duringStartup) && !user() && result.user && result.items.some(item => item.state === 'ready')) {
      setStale(true);
      setUser(result.user);
    }
  }
  const [inviteToken, setInviteToken] = createSignal<string | null>(null);
  let epoch = 0;
  let syncEpoch = 0;
  let cancelEvents: (() => void) | undefined;
  let controller = new AbortController();
  function reset(stopPlayback = true) {
    epoch++; syncEpoch++; autoOfflineTracker.clear(); setInviteToken(null); discardOverlays(); dismissContextMenu(); controller.abort(); controller = new AbortController();
    cancelEvents?.(); cancelEvents = undefined;
    if (stopPlayback) {
      window.history.replaceState(null, '', '#/');
      const active = program();
      if (active?.queue.length) void nativeProgramTransport.command({ generation, action: 'stop', queueToken: active.queueToken, programToken: active.programToken }).catch(() => {});
      runtime.unbind();
    }
    remote.reset(); setRemoteProgram(null);
    setOfflineState(null); setProgram(null); setUser(null); setEventsOnline(false); setStale(false);
  }
  let expiration: Promise<void> | null = null;
  function expireSession(): Promise<void> {
    if (expiration) return expiration;
    reset(); setBusy(true); setNeedsLogin(false);
    expiration = (async () => {
      try {
        const next = await engine.clear({ forget: false });
        generation = next.generation; bindPrograms(); useEngine(next); setNeedsLogin(true);
      } catch { setError(t('android.connectFailed')); }
      finally { setBusy(false); expiration = null; }
    })();
    return expiration;
  }
  const sync = createAccountRefresh(syncOnce, () => epoch, () => !!user());
  async function refreshAccount() {
    await sync();
    if (!user() || stale()) return;
    await Promise.all([sharedActions.loadDownloads(), syncSavedEntities()]);
  }
  const fileDeletion = createNativeFileDeletion(() => epoch, () => !!user() && !stale(), () => controller.signal,
    () => [...sharedState.library, ...(offlineState()?.user?.id === user()?.id ? offlineState()?.items.map(item => item.track) ?? [] : [])], async id => {
      const owner = epoch;
      await retireNativeSource(nativeProgramTransport, id, generation, () => epoch === owner && !!user());
    }, async id => {
      const owner = epoch, account = generation;
      try {
        const state = await offline.command({ action: 'remove', ids: [id], generation: account });
        if (owner !== epoch) return;
        setOfflineState(state);
        if (state.items.some(item => item.track.id === id)) throw new Error('Offline copy retirement not confirmed');
      } catch (failure) {
        if (owner === epoch) await restoreOffline(false).catch(() => {});
        throw failure;
      }
    }, sync);
  async function syncOnce() {
    if (!user()) return;
    const current = epoch;
    const job = ++syncEpoch;
    try {
      const state = await request<{ requires_login: boolean; user: User | null }>('/api/auth/state', { signal: controller.signal });
      if (current !== epoch || job !== syncEpoch) return;
      if (!state.user || (user() && user()!.id !== state.user.id)) { await expireSession(); return; }
      // The store's own read: `actions.syncLibrary` comes back here.
      await syncLibrary();
      if (current !== epoch || job !== syncEpoch) return;
      setStale(sharedState.libraryError);
      setError('');
    } catch (failure) {
      if (current !== epoch || job !== syncEpoch) return;
      if (failure instanceof ApiError && failure.status === 401) await expireSession();
      else if (failure instanceof ApiError && failure.status === 403) { setError(t('android.permissionDenied')); setStale(false); }
      else setStale(true);
    }
  }
  async function resolveIdentity() {
    const current = epoch;
    let state = await request<{ requires_login: boolean; user: User | null }>('/api/auth/state', { signal: controller.signal });
    if (current !== epoch) return;
    // The passwordless instance still gets a real account session for sockets.
    if (!state.requires_login) {
      const signed = await request<{ user: User }>('/api/auth/login', { method: 'POST', body: { device_name: await sessionName() }, signal: controller.signal });
      state = { ...state, user: signed.user };
    }
    if (current !== epoch) return;
    setNeedsLogin(!state.user);
    if (!state.user) { await expireSession(); return; }
    if (user() && user()!.id !== state.user.id) { await expireSession(); return; }
    setStale(false);
    setUser(state.user);
    await refreshAccount();
    if (current !== epoch || !user()) return;
    try { await attachEvents(current); } catch { if (current === epoch) setEventsOnline(false); }
  }
  async function attachEvents(current: number) {
    cancelEvents?.(); cancelEvents = undefined;
    const stop = await watchEngine((event, data) => {
      if (current !== epoch || !user()) return;
      if (event === 'connect') { setEventsOnline(true); void refreshAccount(); }
      else if (event === 'disconnect' || event === 'connect_error') setEventsOnline(false);
      else if (event === 'discovery_feed_ready') dispatchDiscoveryFeedReady((data ?? {}) as DiscoveryFeedReady);
      // Same frames as the web's socket: a completion lists the song as just
      // downloaded and refreshes the library at once.
      else if (event === 'downloader_update') {
        const detail = (data ?? {}) as DownloadEvent;
        applyDownloadEvent(detail);
        autoOfflineTracker.onDownloadEvent(detail);
      }
      else {
        // A collection event: as on the web's socket, the store already holding
        // the cursor it names has nothing to pull.
        const changed = (data ?? {}) as Partial<CollectionChanged>;
        if (changed.cover_changed) bustCovers();
        if (holdsCollection(changed.cursor)) return;
        if (event === 'saved_entities_updated') void syncSavedEntities();
        else void sync();
      }
    });
    if (current !== epoch) stop(); else cancelEvents = stop;
  }
  async function revalidateIdentity() {
    const current = epoch;
    setBusy(true); setError('');
    try {
      await resolveIdentity();
    } catch (failure) {
      if (current !== epoch) return;
      if (failure instanceof ApiError && failure.status === 401) await expireSession();
      else if (failure instanceof ApiError && failure.status === 403) { setError(t('android.permissionDenied')); setStale(false); }
      else setStale(true);
    } finally { if (current === epoch) setBusy(false); }
  }
  async function refresh() {
    if (busy()) return;
    const current = epoch;
    if (user()) await refreshAccount(); else await revalidateIdentity();
    if (current === epoch && user() && !eventsOnline()) {
      try { await attachEvents(current); } catch { if (current === epoch) setEventsOnline(false); }
    }
  }

  async function connect(event?: SubmitEvent) {
    event?.preventDefault();
    if (busy()) return;
    setBusy(true); setError(''); reset();
    const owner = epoch;
    try {
      const invitation = nativeInviteLink(origin().trim());
      const next = await engine.configure({ origin: invitation?.origin ?? origin().trim() });
      if (owner !== epoch) return;
      generation = next.generation; bindPrograms(); useEngine(next); setServer(next.origin); setOrigin(next.origin);
      if (invitation) { setNeedsLogin(false); setInviteToken(invitation.token); }
      else await resolveIdentity();
    } catch { setError(t('android.connectFailed')); }
    // A sign out during this attempt owns the busy state from then on.
    finally { if (owner === epoch) setBusy(false); }
  }
  // This phone's registration with Core, so a resumed session can be handed to it.
  const [device, setDevice] = createSignal<NativeDeviceState | null>(null);
  onMount(() => {
    let alive = true, listener: { remove(): Promise<void> } | undefined;
    void nativeDevices.deviceState().then(state => { if (alive) setDevice(state); }).catch(() => {});
    void nativeDevices.addListener('nativeDeviceState', state => { if (alive) setDevice(state); }).then(handle => { if (alive) listener = handle; else void handle.remove(); }).catch(() => {});
    onCleanup(() => { alive = false; void listener?.remove(); });
  });
  const remote = createNativeRemote({
    generation: () => generation,
    device: () => { const state = device(); return state?.generation === generation ? state : null; },
  });
  const remoteRuntime = createProgramRuntime(createRemoteProgramTransport(remote.control, () => generation), {
    state: setRemoteProgram, pending: setRemotePending,
    // The controller has already said why a command was not applied.
    error: () => {},
  });
  // Retry any explicit selection made before the service could accept a watch.
  // The native state is published periodically, so react only to readiness changes.
  const devicesReady = createMemo(() => { const state = device(); return !!user() && program() !== null && state?.generation === generation && state.connected === true; });
  createEffect(on(devicesReady, ready => { if (ready) remote.control.onConnect(); }));
  function openDevices() {
    openConnectSheet(remote.control, {
      get name() { return device()?.device_name || t('deviceSheet.fallbackDevice'); },
      get formFactor() { return Math.min(screen.width, screen.height) >= 600 ? 'tablet' : 'phone'; },
      deviceType: 'android',
      track: () => { const local = program(); const item = local?.items[local.index]; return item ? queueTrack(item) : null; },
      playing: () => !!program()?.playing,
      playCopy: async (track, positionSec) => {
        const queue = mixedProgram([track], 0);
        if (!user() || stale() || queue.index < 0) return false;
        try {
          await runtime.execute({ action: 'queue', tracks: queue.tracks, index: queue.index, positionMs: Math.round(positionSec * 1000) });
          return true;
        } catch { return false; }
      },
    });
  }
  const resumeOffer = createNativeResume({
    identity: () => { user(); return epoch; },
    available: () => !!user() && !stale(),
    idle: () => !program()?.queue.length,
    // `generation` is not reactive; the account signal is set after it, so read it to re-check this phone's registration.
    self: () => { const account = user(); const state = device(); return account && state?.connected && state.generation === generation ? state.device_id : null; },
  });
  /** Core names each session after the device it came from, as it appears in Settings → Devices. */
  const sessionName = () => engine.deviceName().then(value => value.name).catch(() => 'Android');
  const [manualPairing, setManualPairing] = createSignal(false);
  let pairingInput: HTMLInputElement | undefined;
  /** Signing in by a code another device is showing: that account, on that server, as an ordinary session. */
  async function pair(target: PairingTarget) {
    if (busy()) return;
    setBusy(true); setError(''); reset();
    const owner = epoch;
    try {
      const next = await engine.configure({ origin: target.origin });
      generation = next.generation; bindPrograms(); useEngine(next); setServer(next.origin); setOrigin(next.origin);
      await claimPairing(target.code, controller.signal);
      setManualPairing(false);
      await resolveIdentity();
    } catch (failure) {
      setError(failure instanceof PairingError ? t(`android.pairing.${failure.reason}`) : t('android.connectFailed'));
    } finally { if (owner === epoch) setBusy(false); }
  }
  async function scanPairing() {
    if (busy()) return;
    setError('');
    let text: string;
    try { text = (await engine.scanPairing({ hint: t('android.pairing.hint'), close: t('common.close') })).text; }
    catch (failure) {
      const code = (failure as { code?: string } | null)?.code;
      if (code === 'PAIRING_CAMERA_DENIED') { setError(t('android.pairing.cameraDenied')); setManualPairing(true); }
      else if (code === 'PAIRING_CAMERA_UNAVAILABLE') { setError(t('android.pairing.cameraUnavailable')); setManualPairing(true); }
      return;
    }
    const target = pairingPayload(text);
    if (!target) { setError(t('android.pairing.notSoundsible')); return; }
    await pair(target);
  }
  async function pairWithCode(event: SubmitEvent) {
    event.preventDefault();
    if (busy()) return;
    const code = pairingCode(pairingInput?.value ?? '');
    if (!code) { setError(t('android.pairing.badCode')); return; }
    let target: URL | null = null;
    // On the sign-in screen of a known server there is no address field.
    const typed = origin().trim() || server();
    try { target = new URL(nativeInviteLink(typed)?.origin ?? typed); } catch { target = null; }
    if (!target || !['http:', 'https:'].includes(target.protocol)) { setError(t('android.pairing.needsServer')); return; }
    await pair({ origin: target.origin, code });
  }
  async function signIn(username: string, password: string) {
    await request('/api/auth/login', { method: 'POST', body: { username, password, device_name: await sessionName() }, signal: controller.signal });
    await resolveIdentity();
  }
  async function leave(forget: boolean) {
    // The player is already usable while the startup account check runs, so a
    // signed-in account can leave then; `reset` discards the check.
    if (busy() && !user()) return;
    setBusy(true); reset(); setError('');
    try { await request('/api/auth/logout', { method: 'POST', timeoutMs: 3000 }); }
    catch { /* Local credential removal also works when the engine is offline. */ }
    finally {
      const next = await engine.clear({ forget }); generation = next.generation; bindPrograms(); useEngine(next);
      if (forget) { setServer(''); setNeedsLogin(false); }
      else setNeedsLogin(true);
      setBusy(false);
    }
  }
  /** Only this explicit choice leaves the current account; receiving the link changed nothing. */
  async function useIncomingInvite(invitation: { token: string; origin: string; invitationToken: string }) {
    if (busy()) return;
    try {
      await incomingInvite.dismiss(invitation.token);
      if (incomingInvite.selection() || busy()) return;
      if (user() || server()) { await leave(true); if (incomingInvite.selection() || busy()) return; }
      setOrigin(`${invitation.origin}/player/#/invite/${invitation.invitationToken}`);
      await connect();
    } catch { setError(t('android.connectFailed')); }
  }
  onMount(() => {
    setUnauthorizedHandler(() => { void expireSession(); });
    void engine.state().then(async state => {
      if (disposed) return;
      generation = state.generation; useEngine(state); bindPrograms(); setOrigin(state.origin); setServer(state.origin);
      window.__SOUNDSIBLE_BOOT__?.complete();
      if (state.origin) {
        const owner = epoch;
        await Promise.all([revalidateIdentity(), restoreOffline(true, true).catch(() => {})]);
        if (owner === epoch && !user() && stale()) await restoreOffline().catch(() => {});
        if (owner === epoch && user() && !stale() && !sharedState.libraryReady) await sync();
      }
    }).catch(() => {
      if (!disposed) { setError(t('android.connectFailed')); window.__SOUNDSIBLE_BOOT__?.complete(); }
    });
    const refreshOffline = createAccountRefresh(async () => {
      await restoreOffline().catch(() => {});
    }, () => epoch, () => generation >= 0 && !!server());
    let disposed = false;
    let offlineListener: { remove(): Promise<void> } | undefined;
    void offline.addListener('offlineChanged', event => {
      if (!disposed && event.generation === generation && document.visibilityState === 'visible') void refreshOffline();
    }).then(listener => { if (disposed) void listener.remove(); else offlineListener = listener; }).catch(() => {});
    const activePoll = setInterval(() => {
      if (document.visibilityState !== 'visible') return;
      if (offlineState()?.items.some(item => item.state === 'queued' || item.state === 'downloading')) void refreshOffline();
    }, 1000);
    // A terminal frame can be missed while a socket reconnects. Reconcile
    // active server jobs early enough that a failed episode offers Retry again.
    const downloadsPoll = setInterval(() => {
      if (user() && document.visibilityState === 'visible' &&
          sharedState.downloads.queue.some(item => item.status === 'pending' || item.status === 'downloading')) {
        void sharedActions.loadDownloads();
      }
    }, 5000);
    const interval = setInterval(() => {
      if (!user() || document.visibilityState !== 'visible') return;
      void sync();
      if (!eventsOnline()) void sharedActions.loadDownloads();
    }, 30000);
    const resume = () => {
      if (document.visibilityState !== 'visible') return;
      if (user()) void refreshAccount();
      void refreshOffline().then(() => {
        if (user() && !stale()) autoOfflineTracker.reconcileLibrary(sharedState.library);
      });
    };
    document.addEventListener('visibilitychange', resume);
    onCleanup(() => { disposed = true; void offlineListener?.remove(); clearInterval(interval); clearInterval(activePoll); clearInterval(downloadsPoll); document.removeEventListener('visibilitychange', resume); reset(false); runtime.unbind(); remoteRuntime.unbind(); setUnauthorizedHandler(null); });
  });
  function LivePage() {
    const current = epoch;
    return <NativeLive generation={() => generation} current={() => current === epoch && !!user()}
      username={user()?.display_name || user()?.username || 'DJ'} onAuthExpired={() => void expireSession()} />;
  }
  function editMetadata(track: Track) {
    const owner = epoch;
    openNativeMetadataEditor(track, () => owner === epoch && !!user() && !stale(), sharedActions.syncLibrary,
      id => sharedState.library.find(row => row.id === id), saved => runtime.execute({
        action: 'metadata',
        tracks: [{
          id: saved.id, title: saved.title, artist: saved.artist, album: saved.album ?? '',
          album_artist: saved.album_artist, album_id: saved.album_id, artist_id: saved.artist_id,
        }],
      }));
  }
  /** Pairing signs in with a code shown by another Soundsible, on the first
   * connection and on the sign-in screen of a known server alike. */
  const Pairing = () => <>
    <Stack data-pairing>
      <Button variant="secondary" type="button" data-pairing-scan disabled={busy()} onClick={() => void scanPairing()}>{t('android.pairing.scan')}</Button>
      <Button variant="secondary" type="button" data-pairing-manual aria-expanded={manualPairing()} disabled={busy()} onClick={() => setManualPairing(open => !open)}>{t('android.pairing.useCode')}</Button>
    </Stack>
    <Show when={manualPairing()}><SessionForm data-pairing-form onSubmit={pairWithCode}>
      <SessionField label={t('android.pairing.code')}>
        <SessionInput ref={pairingInput} data-pairing-code required maxLength={12}
          autocomplete="one-time-code" autocapitalize="characters" spellcheck={false} disabled={busy()} />
      </SessionField>
      <SessionHint>{t('android.pairing.codeHint')}</SessionHint>
      <Button type="submit" disabled={busy()}>{t('android.pairing.pair')}</Button>
    </SessionForm></Show>
  </>;
  return <div data-testid={server() ? 'android-configured' : 'android-unconfigured'}>
    <Show when={incomingInvite.selection()}>{invitation => <section class={styles.library} data-testid="android-incoming-invite">
      <h2>{t('invite.title')}</h2><p>{invitation().origin}</p><Show when={user()}><p>{t('android.inviteSignsOut')}</p></Show>
      <button data-invite-connect disabled={busy()} onClick={() => void useIncomingInvite(invitation())}>{t(user() ? 'android.useInvite' : 'android.connect')}</button>
      <button data-invite-dismiss onClick={() => void incomingInvite.dismiss(invitation().token).catch(() => setError(t('common.loadFailed')))}>{t('common.close')}</button>
    </section>}</Show>
    <Show when={!user()}>
      <Show when={needsLogin() && !inviteToken()} fallback={
        <SessionScreen title={t('android.title')} description={t('android.serverHint')}>
          <SessionForm onSubmit={connect}>
            <SessionField label={t('android.server')}>
              <SessionInput type="url" required value={origin()} autocomplete="url"
                disabled={busy()} onInput={event => setOrigin(event.currentTarget.value)} />
            </SessionField>
            <Button type="submit" disabled={busy()}>{t('android.connect')}</Button>
          </SessionForm>
          <Pairing />
          <Button type="button" variant="secondary" onClick={props.switchLibrary}>{t('standalone.switchToDevice')}</Button>
          <Show when={inviteToken()}>{token => {
            const captured = epoch;
            return <NativeInvite token={token()} current={() => captured === epoch && !user()} onCancel={() => { setInviteToken(null); setNeedsLogin(true); }}
              onAccepted={async () => { if (captured !== epoch) return; setInviteToken(null); await revalidateIdentity(); }} />;
          }}</Show>
          <SessionError message={error()} />
          <Show when={busy()}><p role="status">{t('common.loading')}</p></Show>
          <Show when={stale()}><p role="status">{t('library.unreachable')} <Button variant="secondary" disabled={busy()} onClick={() => void refresh()}>{t('common.retry')}</Button></p></Show>
        </SessionScreen>
      }>
        <Login authenticate={signIn}>
          <Button variant="secondary" type="button" disabled={busy()} onClick={() => {
            setNeedsLogin(false);
          }}>{t('android.changeServer')}</Button>
          <Pairing />
          <Button type="button" variant="secondary" onClick={props.switchLibrary}>{t('standalone.switchToDevice')}</Button>
          <SessionError message={error()} />
        </Login>
      </Show>
    </Show>
    <IncomingSong incoming={incoming} track={incomingSong} disabled={!user() || !incomingPlayable() || shownPending() || !shown()?.ready}
      onMenu={(track, event) => openTrackMenu(track, {
        onAddToPlaylist: openPlaylistPicker, onEditMetadata: openMetadataEditor, onPlayOnDevice: openPlayOnDevice,
      }, event)} onPlay={async track => {
        const captured = epoch;
        const copies = offlineState();
        const available = stale()
          ? (copies ? availableProgram([track], 0, copies) : { tracks: [], index: -1 })
          : preferOfflineTracks([track], 0, copies);
        const queue = mixedProgram(available.tracks, available.index);
        if (!user() || !incomingPlayable() || queue.index < 0) throw new Error('Playback unavailable');
        await execute({ action: 'queue', tracks: queue.tracks, index: queue.index });
        if (captured !== epoch) throw new Error('Account changed');
      }} />
    <Show when={controlling() && remote.control.held()?.live?.phase === 'needs_gesture'}><p role="status">{t('deviceSheet.needsGesture', { device: remote.control.controlledName() })}</p></Show>
    <Show when={user()?.id} keyed>{_accountId => <SharedPlayer account={user()!} installation={props.installation}
      program={shown} execute={execute} connected={eventsOnline} offline={offlineState} disconnected={stale}
      device={device} resumeOffer={resumeOffer.offer} leave={() => leave(false)} live={LivePage}
      accountChanged={async updated => {
        // As the native account screen did: keep the offline profile and the
        // live events (a new username needs a new connection) on this account.
        const owner = epoch;
        if (updated.id !== user()?.id) return;
        setUser(updated); await restoreOffline(false);
        if (owner !== epoch) return;
        await sync();
        if (owner === epoch && user()) await attachEvents(owner);
      }}
      platform={{
        librarySwitch: { label: () => t('standalone.switchToDevice'), hint: () => t('standalone.stationActive'), select: props.switchLibrary },
        openDevices, editMetadata, changeServer: () => { void leave(true); },
        about: () => <NativeSettingsAbout station={{ identity: () => generation, available: () => !stale(), online: eventsOnline }} />,
        openOffline() {
          const captured = generation, owner = epoch;
          openOfflineManager(offlineState, async command => {
            if (captured !== generation) return;
            await offlineCommand(command);
            // A copy of a song the station no longer has was the programme's only
            // source: removing it retires the song, as deleting it from the library does.
            if (command.action !== 'remove' || stale()) return;
            for (const id of command.ids) {
              if (sharedState.library.some(row => row.id === id)) continue;
              try { await retireNativeSource(nativeProgramTransport, id, generation, () => epoch === owner && !!user()); }
              catch { toast.error(t('android.offlineRemovalFailed')); }
            }
          });
        },
        autoOffline: () => autoOfflineEnabled(),
        setAutoOffline: enabled => offlineCommand({ action: 'autoOffline', enabled }),
        trackOfflineDownload: request => autoOfflineTracker.track(request),
        offlineActions: tracks => offlineActions(tracks, offlineState, offlineCommand, () => generation),
        offlineStatus: track => trackOfflineState(track, offlineState()),
        async prepareOffline(tracks) {
          const captured = generation;
          const local = acquiredMusic(tracks);
          if (!local.length || captured !== generation) return;
          await offlineCommand({ action: 'prepare', tracks: local, playlists: sharedState.playlists });
        },
        chooseImport: signal => chooseNativeImport(generation, signal),
        origin: server,
        share(track) {
          const captured = generation;
          return nativeShareTrack(track, () => generation, () => captured === generation && !!user());
        },
        copy: (value, sensitive = false) => nativeCopy(() => generation)(value, sensitive),
        remote: controlling, remoteTarget: remote.control.target, remoteName: remote.control.controlledName, remoteUnreachable: remote.control.unreachable,
        can: command => controlling() ? remote.control.can(command) : command !== 'transport.set_muted' && command !== 'transport.set_volume',
        pending: shownPending,
      }}
      overrides={{
        async setAutoplayEnabled(enabled) {
          return runtime.execute({ action: 'autoplay', enabled }).then(() => true, () => false);
        },
        async setVolumeLeveling(enabled) {
          return runtime.execute({ action: 'leveling', enabled }).then(() => true, () => false);
        },
        async setDjMixing(enabled) {
          return runtime.execute({ action: 'mixing', enabled }).then(() => true, () => false);
        },
        // A reload from the shared views checks the account and the station
        // first, as the native Refresh did: if the station does not answer,
        // the app turns to its offline copies instead of an empty error.
        syncLibrary: () => sync(),
        setDeviceName(name) {
          const selected = generation;
          void nativeDevices.deviceRename({ generation: selected, name }).then(next => {
            if (generation === selected) setDevice(next);
          }).catch(() => toast.error(t('common.loadFailed')));
        },
        async removeCollectionTrack(track, keepSaved) {
          // As on the web: a song found in search knows its library item only
          // through the file or the entry it was just saved as, and a stream
          // with no item yet is simply unsaved.
          const itemId = collectionItemId(track);
          if (!itemId && track.source === 'preview') { sharedActions.toggleSaved(savedFromTrack(track)); return; }
          try { await fileDeletion.remove(itemId ? { ...track, item_id: itemId } : track, keepSaved); }
          catch { toast.error(t('common.loadFailed')); }
          finally { if (!stale()) await sharedActions.syncLibrary(); }
        },
        resumeHere() { void resumeOffer.resume().then(failure => { if (failure) toast.error(failure); }); },
        dismissResume: resumeOffer.dismiss,
      }}
    />}</Show>
    <Show when={!user()}><ContextMenuOutlet /><ToastOutlet /></Show>
  </div>;
}
