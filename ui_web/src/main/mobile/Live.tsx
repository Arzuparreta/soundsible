import { createSignal, onMount, onCleanup } from 'solid-js';
import Live, { type LiveViewRuntime } from '../routes/Live';
import { nativeLive, type NativeLiveState, type NativeLiveCommand } from './live';
import type { CommunityConfig, LiveDeck, LiveSession } from '../lib/community';
import { nativeShareLive } from './share';
import { liveArtworkUrl } from './livePresentation';

export function NativeLive(props: { generation: () => number; current: () => boolean; username: string; onAuthExpired?: () => void }) {
  const [state, setState] = createSignal<NativeLiveState | null>(null);
  const [config, setConfig] = createSignal<CommunityConfig | null>(null);
  const [rooms, setRooms] = createSignal<LiveSession[]>([]);
  const [busy, setBusy] = createSignal(false), [error, setError] = createSignal(false);
  let alive = true, refreshSequence = 0, refreshing = false;
  let listener: { remove(): Promise<void> } | undefined;
  const failed = (error: unknown) => {
    if (!valid()) return;
    if ((error as { code?: string })?.code === 'AUTH_EXPIRED') props.onAuthExpired?.();
    else setError(true);
  };
  const valid = () => alive && props.current();
  const accept = (next: NativeLiveState) => { if (valid() && next.generation === props.generation()) setState(next); };
  const host = () => state()?.host?.session ? state()?.host : null;
  const listening = () => state()?.listener?.session ? state()?.listener : null;
  const room = () => host() ?? listening();
  async function refresh() {
    if (!valid() || refreshing) return;
    refreshing = true;
    const sequence = ++refreshSequence;
    try {
      const data = await nativeLive.liveDirectory({ generation: props.generation() });
      if (!valid() || sequence !== refreshSequence) return;
      const selected = data.config;
      setConfig(selected);
      if (selected.state !== 'available' || !selected.api_url) { setRooms([]); return; }
      if (!Array.isArray(data.sessions) || data.sessions.length > 100 || data.sessions.some(entry =>
        typeof entry?.id !== 'string' || typeof entry?.title !== 'string' || typeof entry?.host?.display_name !== 'string' || typeof entry?.whep_url !== 'string')) throw new Error('Invalid directory');
      if (valid() && sequence === refreshSequence) { setRooms(data.sessions); setError(false); }
    } catch (error) { if (valid() && sequence === refreshSequence) failed(error); }
    finally { refreshing = false; }
  }
  async function command(next: Omit<NativeLiveCommand, 'generation'>) {
    if (!valid() || busy()) throw new Error('Live controls are unavailable');
    setBusy(true); setError(false);
    try {
      accept(await nativeLive.liveCommand({ ...next, generation: props.generation() }));
      if (['liveStart', 'liveStop', 'liveTitle', 'liveLeave'].includes(next.action)) void refresh();
    }
    catch (error) { failed(error); throw error; }
    finally { if (valid()) setBusy(false); }
  }
  async function share(session: LiveSession) {
    if (!valid() || busy()) throw new Error('Live controls are unavailable');
    setBusy(true);
    try { await nativeShareLive(session, props.generation, valid); }
    catch (error) { failed(error); throw error; }
    finally { if (valid()) setBusy(false); }
  }
  const safeDeck = (deck: LiveDeck, roomId: string) => ({
    ...deck,
    artwork_url: liveArtworkUrl(deck.artwork_url, config()?.api_url, roomId),
  });
  function roomProgram(active: ReturnType<typeof room>) {
    const program = active?.program ?? active?.session?.program;
    const id = active?.session?.id;
    if (!program || !id) return null;
    return {
      ...program,
      primary: program.primary ? safeDeck(program.primary, id) : null,
      secondary: program.secondary ? safeDeck(program.secondary, id) : null,
    };
  }
  const safeSession = (entry: LiveSession): LiveSession => ({
    ...entry,
    program: entry.program ? {
      ...entry.program,
      primary: entry.program.primary ? safeDeck(entry.program.primary, entry.id) : null,
      secondary: entry.program.secondary ? safeDeck(entry.program.secondary, entry.id) : null,
    } : entry.program,
  });
  onMount(() => {
    void nativeLive.addListener('nativeLiveState', accept).then(handle => {
      if (valid()) listener = handle;
      else void handle.remove();
    }).catch(failed);
    void nativeLive.liveState().then(accept).catch(failed);
  });
  onCleanup(() => { alive = false; void listener?.remove(); });

  const runtime: LiveViewRuntime = {
    native: true,
    communityConfig: () => config() ? { ...config()!, enabled: config()!.state === 'available' && !!state()?.ready } : null,
    communityError: () => error() ? 'unavailable' : !config() ? 'loading' : config()!.state === 'available' ? null : config()!.state as 'disabled' | 'invalid' | 'unavailable',
    hostSession: () => host()?.session ?? null,
    joinedSession: () => listening()?.session ?? null,
    liveMessages: () => room()?.messages ?? [],
    liveProgram: () => roomProgram(room()),
    liveSessions: () => rooms().map(safeSession),
    listenerState: () => error() && listening() ? 'failed' : listening()?.connected ? 'connected' : listening() ? 'connecting' : 'idle',
    publisherState: () => error() && host() ? 'failed' : host()?.connected ? 'connected' : host() ? 'connecting' : 'idle',
    publisherConnected: () => host()?.connected ?? false,
    listenerStream: () => null,
    nativePlaying: () => !!listening()?.playing,
    liveMediaSecure: () => true,
    initCommunity: refresh,
    refreshLiveSessions: refresh,
    createHostSession: title => command({ action: 'liveStart', title }),
    endHostSession: () => command({ action: 'liveStop' }),
    updateHostTitle: title => command({ action: 'liveTitle', title }),
    joinLiveSession(entry) {
      const origin = config()?.api_url;
      if (origin) void command({ action: 'liveListen',
        session: { ...entry, api_url: origin, guest_name: props.username },
      }).catch(() => {});
    },
    leaveLiveSession: () => command({ action: 'liveLeave' }),
    startListening: () => command({ action: listening()?.playing ? 'livePause' : 'liveResume' }),
    retryListening: () => command({ action: 'liveResume' }),
    retryCommunity: refresh,
    retryHostPublisher: refresh,
    sendChatMessage: text => command({ action: 'liveChat', text }),
    share,
  };
  return <Live runtime={runtime} name={props.username} />;
}
