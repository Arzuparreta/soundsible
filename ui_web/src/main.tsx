/* SolidJS player entry point for mobile, desktop, PWA, and the desktop shell. */
import { render } from 'solid-js/web';
import { ErrorBoundary, lazy, Show, Suspense, createEffect, onMount, createSignal, onCleanup, type Component } from 'solid-js';
import type { ParentProps } from 'solid-js';
import Login from './routes/Login';
import { ConnectionRecovery } from './components/ConnectionRecovery';
import { applyVisualPreferences, loadVisualPreferences } from './lib/visualPreferences';
import { installPageVisibility } from './lib/pageVisibility';
import { installFocusSource } from './lib/focusSource';
import { initLocale } from './lib/i18n';
import { registerServiceWorker } from './lib/pwa';
import { OverlayOutlet } from './lib/overlay';
import { installSessionGuard, ready, refreshSession, recoverSession, requiresLogin, user, sessionUnavailable } from './lib/session';
import { recoveryPlayer } from './boot/playerRecovery';
// Self-host the design-system typefaces (DESIGN.md) so they render for every
// user, not only those who happen to have them installed locally. Subsets load
// on demand via unicode-range. Plus Jakarta Sans 400/500/600/700, JetBrains
// Mono 400/500 — the weights referenced by --fw-* tokens.
import './boot/fonts';
import './styles/tokens.css';
import './styles/app.css';

// Visual accessibility preferences must be present before auth resolves so
// Login/Invite and the first authenticated frame use the same geometry.
applyVisualPreferences(loadVisualPreferences());

function installViewportHeightSync() {
  const root = document.documentElement;
  const viewport = window.visualViewport;
  if (!viewport) return;

  // `scroll` fires continuously while a page scrolls on mobile, and writing a
  // custom property on <html> invalidates style for the whole document — so the
  // height it did not change has to not be written.
  let last = '';
  const sync = () => {
    const next = `${viewport.height}px`;
    if (next === last) return;
    last = next;
    root.style.setProperty('--app-viewport-height', next);
  };

  sync();
  viewport.addEventListener('resize', sync);
  viewport.addEventListener('scroll', sync);
  window.addEventListener('orientationchange', sync);
}

installViewportHeightSync();
const stopPageVisibility = installPageVisibility();
if (import.meta.hot) import.meta.hot.dispose(stopPageVisibility);
const stopFocusSource = installFocusSource();
if (import.meta.hot) import.meta.hot.dispose(stopFocusSource);
// Locale dictionaries other than English load on demand. Nothing renders until
// the session resolves anyway (see `App`), so this normally finishes first and
// the interface never flashes English.
void initLocale();
installSessionGuard();
registerServiceWorker();
const stopSessionRecovery = recoverSession();
if (import.meta.hot) import.meta.hot.dispose(stopSessionRecovery);

const root = document.getElementById('app');
if (!root) throw new Error('#app mount point missing');

/** `#/invite/<token>` — the link someone is handed before they have an account. */
function inviteToken(): string | null {
  const match = /^#\/invite\/([^/?#]+)/.exec(window.location.hash || '');
  return match ? decodeURIComponent(match[1]) : null;
}

const Invite = lazy(() => import('./routes/Invite'));

/** When not signed in: redeem an invite if the URL carries one, else log in. */
function InviteOrLogin() {
  const token = inviteToken();
  if (!token) return <StartupReady><Login /></StartupReady>;
  return <ErrorBoundary fallback={() => { window.__SOUNDSIBLE_BOOT__?.fail(); return null; }}>
    <Suspense><Invite token={token} onReady={() => window.__SOUNDSIBLE_BOOT__?.complete()} /></Suspense>
  </ErrorBoundary>;
}

/** The HTML loader outlives module loading and authentication. Only release it
 * once the appropriate screen is actually mounted, including Login/Invite. */
function StartupReady(props: ParentProps) {
  onMount(() => window.__SOUNDSIBLE_BOOT__?.complete());
  return props.children;
}

/** Keep playback and sockets out of login, including the accessibility overlay. */
function AuthenticatedBoundary() {
  const [player, setPlayer] = createSignal<Component>();
  const [failed, setFailed] = createSignal(false);
  const [attempted, setAttempted] = createSignal(false);
  let disposed = false;
  onCleanup(() => { disposed = true; });
  let retried = false;
  const load = (recover = false) => {
    setFailed(false);
    const module = recover ? recoveryPlayer().then(defaultExport => ({ default: defaultExport }))
      : import('./AuthenticatedPlayer');
    void module.then(module => {
      if (!disposed) setPlayer(() => module.default);
    }, () => {
      if (!disposed) {
        setFailed(true);
        setAttempted(true);
      }
    });
  };
  const retry = () => {
    if (retried) window.location.reload();
    else { retried = true; load(true); }
  };
  onMount(() => load());
  return <Show when={player()} keyed fallback={
    <Show when={attempted()}><StartupReady><ConnectionRecovery busy={!failed()} retry={retry} /></StartupReady></Show>
  }>{Player => <Player />}</Show>;
}

function StationUnavailable() {
  const [busy, setBusy] = createSignal(false);
  const retry = async () => {
    setBusy(true);
    try { await refreshSession(); } finally { setBusy(false); }
  };
  return <ConnectionRecovery offline busy={busy()} retry={() => { void retry(); }} />;
}

/**
 * Nothing renders until the engine has told us who we are. Booting the stores
 * first would fire a burst of library requests as the wrong account — or as
 * nobody at all — and paint somebody else's data for a frame.
 */
function App() {
  const authenticated = () => !requiresLogin() || Boolean(user());

  createEffect(() => {
    if (!ready() || sessionUnavailable() || !authenticated()) return;
    // A leftover `#/invite/<token>` — e.g. a home-screen icon saved on the
    // invite page — must not strand a signed-in user on a dead-link screen.
    // Once there is a session the token is irrelevant: drop it and go to the root.
    if (inviteToken()) window.location.hash = '#/';

  });

  return (
    <>
      <Show when={ready()} fallback={null}>
        <Show when={!sessionUnavailable()} fallback={<StartupReady><StationUnavailable /></StartupReady>}>
        <Show when={authenticated() ? user()?.id ?? '__station__' : undefined} keyed fallback={<InviteOrLogin />}>
          <AuthenticatedBoundary />
        </Show>
        </Show>
      </Show>
      <OverlayOutlet />
    </>
  );
}

// Initial styles are fetched without blocking the HTML launch screen. Mount
// after they apply, so layout measurements also see the correct app geometry.
void (window.__SOUNDSIBLE_BOOT__?.stylesReady ?? Promise.resolve())
  .then(() => render(() => <App />, root))
  .catch((error) => {
    console.error('Soundsible startup failed', error);
    window.__SOUNDSIBLE_BOOT__?.fail();
  });
