import { CollectionToolbar } from '../components/CollectionToolbar';
import Button from '../components/Button';
import { liveRoomSearchFields } from '../../lib/librarySearch';
import { NoCollectionMatches, createCollectionSearch } from '../components/CollectionSearch';
import { createEffect, createSignal, For, onCleanup, onMount, Show } from 'solid-js';
import { actions, state } from '../../stores';
import { user } from '../../lib/session';
import {
  communityConfig,
  communityError,
  createHostSession,
  endHostSession,
  hostSession,
  initCommunity,
  joinedSession,
  joinLiveSession,
  leaveLiveSession,
  listenerState,
  liveRoomLink,
  listenerStream,
  liveMediaSecure,
  liveProgram,
  liveSessions,
  publisherConnected,
  publisherState,
  refreshLiveSessions,
  retryCommunity,
  retryHostPublisher,
  retryListening,
  startListening,
  updateHostTitle,
  liveMessages, sendChatMessage,
  type CommunityConfig, type CommunityIssue, type LiveChatMessage, type LiveProgram, type MediaConnectionState,
  type LiveDeck,
  type LiveSession,
} from '../lib/community';
import { clearLiveHandoff, liveHandoffPending, secureLiveHandoffUrl } from '../../lib/liveHandoff';
import { t } from '../../lib/i18n';
import { ViewHeader } from '../../shell/ViewHeader';
import { EditIcon, ShareIcon } from '../../design/icons';
import { useAppBar } from '../../lib/appBar';
import { desktopShell } from '../../lib/shellLayout';
import { LiveRoomPanel } from '../components/LiveRoomPanel';
import styles from './Live.module.css';

export interface LiveViewRuntime {
  native?: boolean;
  communityConfig(): CommunityConfig | null;
  communityError(): CommunityIssue | null;
  hostSession(): LiveSession | null;
  joinedSession(): LiveSession | null;
  liveMessages(): LiveChatMessage[];
  liveProgram(): LiveProgram | null;
  liveSessions(): LiveSession[];
  listenerState(): MediaConnectionState;
  publisherState(): MediaConnectionState;
  publisherConnected(): boolean;
  listenerStream(): MediaStream | null;
  nativePlaying?: () => boolean;
  liveMediaSecure(): boolean;
  initCommunity(): unknown;
  refreshLiveSessions(): unknown;
  createHostSession(title: string): Promise<unknown>;
  endHostSession(): Promise<unknown>;
  updateHostTitle(title: string): Promise<unknown>;
  joinLiveSession(session: LiveSession): unknown;
  leaveLiveSession(): Promise<unknown>;
  startListening(): Promise<MediaStream | void>;
  retryListening(): Promise<unknown>;
  retryCommunity(): Promise<unknown>;
  retryHostPublisher(): Promise<unknown>;
  sendChatMessage(text: string): void | Promise<void>;
  share?: (session: LiveSession) => Promise<void>;
}

const webLiveRuntime: LiveViewRuntime = {
  communityConfig, communityError, hostSession, joinedSession, liveMessages, liveProgram,
  liveSessions, listenerState, publisherState, publisherConnected, listenerStream, liveMediaSecure,
  initCommunity, refreshLiveSessions, createHostSession, endHostSession, updateHostTitle,
  joinLiveSession, leaveLiveSession, startListening, retryListening, retryCommunity, retryHostPublisher,
  sendChatMessage,
};

/** How long the air stays quiet before the host card mentions it. */
const BREAK_NOTICE_SECONDS = 30;

/** Seconds the room has been silent, or null while the music is playing.
 *
 * The break is measured against the host's own clock inside the payload and
 * then advanced locally, so a listener whose clock disagrees still counts the
 * same break rather than an offset one. */
function breakElapsed(liveProgram: LiveViewRuntime['liveProgram']): () => number | null {
  const [seconds, setSeconds] = createSignal<number | null>(null);
  createEffect(() => {
    const program = liveProgram();
    const since = program?.transport === 'paused' ? program.paused_since : null;
    if (!program || since == null) {
      setSeconds(null);
      return;
    }
    const base = Math.max(0, Math.round((program.emitted_at - since) / 1000));
    const arrived = Date.now();
    setSeconds(base);
    const timer = window.setInterval(
      () => setSeconds(base + Math.round((Date.now() - arrived) / 1000)),
      1000,
    );
    onCleanup(() => window.clearInterval(timer));
  });
  return seconds;
}

function clock(seconds: number): string {
  const minutes = Math.floor(seconds / 60);
  return `${minutes}:${String(seconds % 60).padStart(2, '0')}`;
}

function DeckLine(props: { deck: LiveDeck | null | undefined; secondary?: boolean }) {
  return (
    <Show when={props.deck}>
      {(value) => (
        <div class={styles.deck} data-secondary={props.secondary ? '' : undefined}>
          <span class={styles.deckArt}>
            <Show when={value().artwork_url} fallback={<span>♪</span>}>
              <img src={value().artwork_url!} alt="" />
            </Show>
          </span>
          <span>
            <strong>{value().title}</strong>
            <small>{value().artist}</small>
          </span>
        </div>
      )}
    </Show>
  );
}

function SessionCard(props: { session: LiveSession; onJoin: () => void; own?: boolean }) {
  const status = () => (
    props.session.status === 'live' && props.session.program?.transport === 'paused'
      ? 'paused'
      : props.session.status
  );
  return (
    <button
      data-live-card={props.session.id}
      class={styles.card}
      type="button"
      data-own={props.own ? '' : undefined}
      disabled={props.own}
      onClick={props.onJoin}
    >
      <div class={styles.cardHead}>
        <span class={styles.avatar} style={{ background: props.session.host.avatar_color ?? undefined }}>
          {props.session.host.display_name.slice(0, 1).toUpperCase()}
        </span>
        <span>
          <strong>{props.session.title}</strong>
          <small>{props.session.host.display_name}</small>
        </span>
        <span class={styles.status} data-status={status()}>
          {t(`live.status.${status()}`)}
        </span>
      </div>
      <Show when={props.session.program?.primary} fallback={<p class={styles.waiting}>{t('live.waiting')}</p>}>
        <DeckLine deck={props.session.program?.primary} />
        <Show when={props.session.program?.secondary}>
          <div class={styles.transitionBar}>
            <span style={{ width: `${Math.round((props.session.program?.transition?.progress ?? 0) * 100)}%` }} />
          </div>
          <DeckLine deck={props.session.program?.secondary} secondary />
        </Show>
      </Show>
      <footer>
        {props.own
          ? t('live.ownRoom')
          : t('live.listeners', { count: props.session.listener_count })}
      </footer>
    </button>
  );
}

function ListenerRoom(props: { runtime: LiveViewRuntime }) {
  const { joinedSession, leaveLiveSession, liveProgram, listenerState, listenerStream, startListening, retryListening } = props.runtime;
  let audio: HTMLAudioElement | undefined;
  const [starting, setStarting] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  const onBreak = breakElapsed(liveProgram);

  createEffect(() => {
    const stream = listenerStream();
    if (audio && stream) {
      audio.srcObject = stream;
      if (listenerState() === 'connected') void audio.play().catch(() => setFailed(true));
    }
    if (listenerState() === 'connected') setFailed(false);
  });

  const listen = async () => {
    setStarting(true);
    setFailed(false);
    try {
      const stream = await startListening();
      if (audio && stream) {
        audio.srcObject = stream;
        await audio.play();
      }
    } catch {
      setFailed(true);
    } finally {
      setStarting(false);
    }
  };

  useAppBar({
    title: () => joinedSession()?.host.display_name ?? t('live.title'),
    back: () => void leaveLiveSession().catch(() => {}),
    actions: () => props.runtime.share ? [{
      label: t('live.share'),
      icon: () => <ShareIcon />,
      onSelect: () => {
        const session = joinedSession();
        if (session) void props.runtime.share?.(session).catch(() => {});
      },
    }] : [],
  });

  return (
    <section class={styles.room} data-live-listener>
      <div class={styles.roomStage}>
        <Show when={desktopShell()}>
          <div class={styles.roomTop}>
            <button type="button" onClick={() => void leaveLiveSession().catch(() => {})}>{t('common.back')}</button>
            <span>{joinedSession()?.host.display_name}</span>
          </div>
        </Show>
        <div class={styles.heroArt}>
          <Show when={liveProgram()?.primary?.artwork_url} fallback={<span>♪</span>}>
            <img src={liveProgram()!.primary!.artwork_url!} alt="" />
          </Show>
        </div>
        <div class={styles.now}>
          <span data-break={onBreak() !== null ? '' : undefined}>
            <Show
              when={onBreak() !== null}
              fallback={t(`live.status.${joinedSession()?.status ?? 'waiting'}`)}
            >
              {t('live.onBreak', { time: clock(onBreak()!) })}
            </Show>
          </span>
          <h2>{liveProgram()?.primary?.title ?? joinedSession()?.title}</h2>
          <p>{onBreak() !== null ? t('live.breakHint') : liveProgram()?.primary?.artist ?? t('live.waiting')}</p>
        </div>
        <Show when={liveProgram()?.secondary}>
          <div class={styles.blend}>
            <small>{liveProgram()?.transition?.technique?.replaceAll('_', ' ')}</small>
            <div role="progressbar"
              aria-label={liveProgram()?.transition?.technique?.replaceAll('_', ' ')}
              aria-valuenow={Math.round((liveProgram()?.transition?.progress ?? 0) * 100)}>
              <span style={{ width: `${Math.round((liveProgram()?.transition?.progress ?? 0) * 100)}%` }} />
            </div>
            <strong>{liveProgram()?.secondary?.title}</strong>
          </div>
        </Show>
        <Show when={!props.runtime.native}><audio ref={audio} autoplay /></Show>
        <button
          class={styles.listen}
          type="button"
          disabled={starting() || (!props.runtime.native && !liveProgram()?.primary)}
          onClick={() => void listen()}
        >
          {props.runtime.nativePlaying?.()
            ? t('common.pause')
            : listenerStream()
            ? t('live.listening')
            : starting()
              ? t('common.loading')
              : liveProgram()?.primary
                ? t('live.listen')
                : t('live.waiting')}
        </button>
        <Show when={failed() || listenerState() === 'failed'}>
          <p class={styles.error}>
            {t('live.listenFailed')}{' '}
            <button type="button" onClick={() => void retryListening().then(() => setFailed(false)).catch(() => setFailed(true))}>
              {t('common.retry')}
            </button>
          </p>
        </Show>
      </div>
      <LiveRoomPanel session={joinedSession} messages={props.runtime.liveMessages} send={props.runtime.sendChatMessage} />
    </section>
  );
}

/**
 * The host's room name, renamed in place. A visible command opens the edit —
 * no hidden double-click — and only the name changes: the room, its listeners
 * and the broadcast stay exactly as they are.
 */
function RoomTitle(props: { title: string; update: LiveViewRuntime['updateHostTitle'] }) {
  const [editing, setEditing] = createSignal(false);
  const [draft, setDraft] = createSignal('');
  const [saving, setSaving] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  let input: HTMLInputElement | undefined;
  let renameButton: HTMLButtonElement | undefined;

  const start = () => {
    setDraft(props.title);
    setFailed(false);
    setEditing(true);
  };
  const finish = () => {
    setEditing(false);
    setFailed(false);
    queueMicrotask(() => renameButton?.focus());
  };
  const save = async () => {
    const next = draft().trim();
    if (!next || saving()) return;
    if (next === props.title) {
      finish();
      return;
    }
    setSaving(true);
    setFailed(false);
    try {
      await props.update(next);
      finish();
    } catch {
      setFailed(true);
      input?.focus();
    } finally {
      setSaving(false);
    }
  };

  return (
    <Show
      when={editing()}
      fallback={
        <div class={styles.roomTitle}>
          <h2>{props.title}</h2>
          <button ref={renameButton} class={styles.rename} type="button" onClick={start}>
            <EditIcon size={16} />
            {t('common.rename')}
          </button>
        </div>
      }
    >
      <form
        class={styles.renameForm}
        onSubmit={(event) => {
          event.preventDefault();
          void save();
        }}
        onKeyDown={(event) => {
          if (event.key !== 'Escape' || saving()) return;
          event.preventDefault();
          event.stopPropagation();
          finish();
        }}
      >
        <label for="live-room-name">{t('live.roomName')}</label>
        <input
          ref={(element) => {
            input = element;
            queueMicrotask(() => { element.focus(); element.select(); });
          }}
          id="live-room-name"
          value={draft()}
          maxlength={96}
          required
          readOnly={saving()}
          aria-invalid={failed() || undefined}
          aria-describedby={failed() ? 'live-room-name-error' : undefined}
          onInput={(event) => setDraft(event.currentTarget.value)}
        />
        <div class={styles.renameActions}>
          <button type="submit" disabled={saving() || !draft().trim()} aria-busy={saving() || undefined}>
            {saving() ? t('common.loading') : t('common.save')}
          </button>
          <button class={styles.renameCancel} type="button" disabled={saving()} onClick={finish}>
            {t('common.cancel')}
          </button>
        </div>
        <Show when={failed()}>
          <p id="live-room-name-error" class={styles.error} role="alert">{t('live.renameFailed')}</p>
        </Show>
      </form>
    </Show>
  );
}

export default function Live(props: { runtime?: LiveViewRuntime; name?: string } = {}) {
  const runtime = props.runtime ?? webLiveRuntime;
  const {
    communityConfig, communityError, hostSession, joinedSession, liveProgram, liveSessions, publisherState,
    publisherConnected, liveMediaSecure, initCommunity, refreshLiveSessions, createHostSession,
    endHostSession, joinLiveSession, retryCommunity, retryHostPublisher, retryListening, updateHostTitle,
  } = runtime;
  const [title, setTitle] = createSignal('');
  const [creating, setCreating] = createSignal(false);
  const [copied, setCopied] = createSignal(false);
  let refreshTimer: number | undefined;
  const hostBreak = breakElapsed(liveProgram);
  /** Dead air is normal between songs; it only deserves a word once it lasts. */
  const resting = () => (hostBreak() ?? 0) >= BREAK_NOTICE_SECONDS;
  const mediaSecure = liveMediaSecure();
  const secureLiveUrl = () => secureLiveHandoffUrl(communityConfig()?.secure_url);
  /** Whether this page was opened by the banner below, on the other origin. */
  const handedOver = !runtime.native && liveHandoffPending();

  onMount(() => {
    setTitle(t('live.defaultTitle', { name: props.name ?? user()?.display_name ?? 'DJ' }));
    void initCommunity();
    refreshTimer = window.setInterval(() => void refreshLiveSessions(), 10_000);
  });
  onCleanup(() => window.clearInterval(refreshTimer));

  const create = async () => {
    setCreating(true);
    try {
      await createHostSession(title());
    } catch {
      /* the actionable global status owns the error */
    } finally {
      setCreating(false);
    }
  };

  /**
   * Somebody pressed "go live" on a station that could not, and was sent here.
   *
   * That press is the decision; arriving is only the second half of it, so the
   * room opens by itself as soon as the relay is reachable. Playback is left
   * alone — the session being handed over is announced by the resume banner,
   * and starting anything here would be the thing that stops it appearing.
   */
  let handoffStarted = false;
  createEffect(() => {
    if (!handedOver || handoffStarted || !mediaSecure) return;
    if (hostSession() || !communityConfig()?.enabled || communityError()) return;
    handoffStarted = true;
    clearLiveHandoff();
    void create();
  });

  /** Leaving for the secure origin is a device handoff: a different origin is a
   * different store, a different device id, a different everything. Publishing
   * the session first is what the page over there will be looking for. */
  const handOver = () => actions.publishSession();

  const join = (session: LiveSession) => {
    if (!runtime.native && state.playback.isPlaying) actions.togglePlay();
    joinLiveSession(session);
  };

  /** Hand out the public hub address: a listener needs no station of their own. */
  const share = async (sessionId: string) => {
    const session = hostSession();
    if (runtime.share && session?.id === sessionId) {
      try { await runtime.share(session); } catch { /* The connection status owns this error. */ }
      return;
    }
    const link = liveRoomLink(sessionId);
    try {
      await navigator.clipboard.writeText(link);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 2000);
    } catch {
      window.prompt(t('live.share'), link);
    }
  };

  const retryIssue = async () => {
    const issue = communityError();
    if (issue === 'publish_failed') {
      await retryHostPublisher();
    } else if (issue === 'listen_failed') {
      await retryListening();
    } else {
      await retryCommunity();
    }
  };

  const directorySearch = createCollectionSearch(() => t('library.filterLive'));
  const rooms = directorySearch.filter(liveSessions, liveRoomSearchFields);

  return (
    <div class={styles.page} data-live-page>
      <Show when={!joinedSession()} fallback={<ListenerRoom runtime={runtime} />}>
        <ViewHeader
          title={t('live.title')}
          meta={t('live.meta')}
          search={liveSessions().length ? directorySearch.reveal : undefined}
          barActions={hostSession()
            ? [
                { label: copied() ? t('live.linkCopied') : t('live.share'), icon: () => <ShareIcon />, onSelect: () => void share(hostSession()!.id) },
                { label: t('live.end'), icon: () => null, prominent: true, tone: 'danger', onSelect: () => void endHostSession() },
              ]
            : [{
                label: creating() ? t('common.loading') : t('live.goLive'),
                icon: () => null,
                prominent: true,
                disabled: !mediaSecure || creating() || communityError() === 'loading' || !communityConfig()?.enabled,
                onSelect: () => void create(),
              }]}
        />

        <Show when={!mediaSecure}>
          <div class={styles.banner} data-state="secure_context">
            <span>{t('live.service.secure_context')}</span>
            <Show
              when={secureLiveUrl()}
              fallback={
                // No secure address to offer: give the one command that makes one.
                <code class={styles.secureHint}>tailscale serve --bg --yes 5005</code>
              }
            >
              {(url) => <a href={url()} onClick={handOver}>{t('live.openSecure')}</a>}
            </Show>
          </div>
        </Show>

        <Show when={mediaSecure && communityError()}>
          {(issue) => (
            <div class={styles.banner} data-state={issue()}>
              <span>{t(`live.service.${issue()}`)}</span>
              <Show when={issue() !== 'loading' && issue() !== 'disabled' && issue() !== 'invalid' && issue() !== 'graph_lost'}>
                <button type="button" onClick={() => void retryIssue().catch(() => {})}>{t('common.retry')}</button>
              </Show>
            </div>
          )}
        </Show>

        <Show when={hostSession()}>
          {(session) => (
            <section class={styles.hostCard} data-live-host>
              <div>
                <span class={styles.onAir} data-state={publisherState()}>
                  {publisherConnected()
                    ? t('live.onAir')
                    : publisherState() === 'recovering'
                      ? t('live.reconnectingAudio')
                      : publisherState() === 'failed'
                        ? t('live.publishFailed')
                        : publisherState() === 'connecting'
                          ? t('live.connectingAudio')
                          : t('live.waiting')}
                </span>
                <RoomTitle title={session().title} update={updateHostTitle} />
                <p data-break={publisherConnected() && resting() ? '' : undefined}>
                  {!publisherConnected()
                    ? t('live.startPlaying')
                    : resting()
                      ? t('live.hostBreak', { time: clock(hostBreak()!) })
                      : t('live.broadcasting')}
                </p>
              </div>
              <LiveRoomPanel compact session={hostSession} messages={runtime.liveMessages} send={runtime.sendChatMessage} />
            </section>
          )}
        </Show>

        <section class={styles.directory}>
          <div class={styles.directoryHead}>
            <h2>{t('live.directory')}</h2>
            <Show when={!liveSessions().length}>
              <Button variant="secondary" onClick={() => void refreshLiveSessions()}>{t('live.refresh')}</Button>
            </Show>
          </div>
          <Show when={liveSessions().length > 0} fallback={<Show when={!communityError()}><p class={styles.empty}>{t('live.empty')}</p></Show>}>
            <CollectionToolbar contained search={directorySearch}
              actions={<Button variant="secondary" onClick={() => void refreshLiveSessions()}>{t('live.refresh')}</Button>} />
            <Show when={rooms().length} fallback={<NoCollectionMatches />}>
            <div class={styles.grid}>
              <For each={rooms()}>
                {(session) => (
                  <SessionCard
                    session={session}
                    own={session.id === hostSession()?.id}
                    onJoin={() => join(session)}
                  />
                )}
              </For>
            </div>
            </Show>
          </Show>
        </section>
      </Show>
    </div>
  );
}
