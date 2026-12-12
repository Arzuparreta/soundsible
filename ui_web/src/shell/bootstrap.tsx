import { render } from 'solid-js/web';
import {
  ErrorBoundary,
  Show,
  Suspense,
  createEffect,
  createSignal,
  lazy,
  onCleanup,
  onMount,
  type Component,
  type ParentProps,
} from 'solid-js';
import Login from './Login';
import { ConnectionRecovery } from './ConnectionRecovery';
import type { ShellBrandConfig } from './productConfig';
import { applyVisualPreferences, loadVisualPreferences } from '../lib/visualPreferences';
import { installPageVisibility } from '../lib/pageVisibility';
import { installFocusSource } from '../lib/focusSource';
import { registerServiceWorker } from '../lib/pwa';
import { initLocale } from '../lib/i18n';
import { OverlayOutlet } from '../lib/overlay';
import {
  installSessionGuard,
  ready,
  recoverSession,
  refreshSession,
  requiresLogin,
  sessionUnavailable,
  user,
} from '../lib/session';
import '../boot/fonts';
import '../styles/tokens.css';
import '../styles/app.css';

const Invite = lazy(() => import('./Invite'));

function installViewportHeightSync() {
  const root = document.documentElement;
  const viewport = window.visualViewport;
  if (!viewport) return;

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

/** `#/invite/<token>` — the link someone is handed before they have an account. */
function inviteToken(): string | null {
  const match = /^#\/invite\/([^/?#]+)/.exec(window.location.hash || '');
  return match ? decodeURIComponent(match[1]) : null;
}

/** The HTML loader outlives module loading and authentication. */
function StartupReady(props: ParentProps) {
  onMount(() => window.__SOUNDSIBLE_BOOT__?.complete());
  return props.children;
}

export interface ProductBootstrapOptions {
  brand?: ShellBrandConfig;
  /** Where the station serves this app (`/player/`, `/classic/`); its offline worker lives there. */
  path: string;
  loadAuthenticated: () => Promise<{ default: Component }>;
  recoverAuthenticated?: () => Promise<{ default: Component }>;
  onMountBeforeRender?: () => void;
}

export function mountProductApp(options: ProductBootstrapOptions): void {
  // Visual accessibility preferences must be present before auth resolves.
  applyVisualPreferences(loadVisualPreferences());

  installViewportHeightSync();
  const stopPageVisibility = installPageVisibility();
  if (import.meta.hot) import.meta.hot.dispose(stopPageVisibility);
  const stopFocusSource = installFocusSource();
  if (import.meta.hot) import.meta.hot.dispose(stopFocusSource);
  void initLocale();
  installSessionGuard();
  registerServiceWorker(options.path);
  const stopSessionRecovery = recoverSession();
  if (import.meta.hot) import.meta.hot.dispose(stopSessionRecovery);
  options.onMountBeforeRender?.();

  const root = document.getElementById('app');
  if (!root) throw new Error('#app mount point missing');

  function InviteOrLogin() {
    const token = inviteToken();
    if (!token) return <StartupReady><Login brand={options.brand} /></StartupReady>;
    return (
      <ErrorBoundary fallback={() => { window.__SOUNDSIBLE_BOOT__?.fail(); return null; }}>
        <Suspense><Invite token={token} brand={options.brand} onReady={() => window.__SOUNDSIBLE_BOOT__?.complete()} /></Suspense>
      </ErrorBoundary>
    );
  }

  function AuthenticatedBoundary() {
    const [player, setPlayer] = createSignal<Component>();
    const [failed, setFailed] = createSignal(false);
    const [attempted, setAttempted] = createSignal(false);
    let disposed = false;
    onCleanup(() => { disposed = true; });
    let retried = false;
    const load = (recover = false) => {
      setFailed(false);
      const module = recover && options.recoverAuthenticated
        ? options.recoverAuthenticated()
        : options.loadAuthenticated();
      void module.then(loaded => {
        if (!disposed) setPlayer(() => loaded.default);
      }, (error) => {
        if (!disposed) {
          console.error('Soundsible player module failed to load', error);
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
    return (
      <Show
        when={player()}
        keyed
        fallback={
          <Show when={attempted()}>
            <StartupReady><ConnectionRecovery busy={!failed()} retry={retry} /></StartupReady>
          </Show>
        }
      >
        {Player => <Player />}
      </Show>
    );
  }

  function StationUnavailable() {
    const [busy, setBusy] = createSignal(false);
    const retry = async () => {
      setBusy(true);
      try { await refreshSession(); } finally { setBusy(false); }
    };
    return <ConnectionRecovery offline busy={busy()} retry={() => { void retry(); }} />;
  }

  function App() {
    const authenticated = () => !requiresLogin() || Boolean(user());

    createEffect(() => {
      if (!ready() || sessionUnavailable() || !authenticated()) return;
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

  void (window.__SOUNDSIBLE_BOOT__?.stylesReady ?? Promise.resolve())
    .then(() => render(() => <App />, root))
    .catch((error) => {
      console.error('Soundsible startup failed', error);
      window.__SOUNDSIBLE_BOOT__?.fail();
    });
}
