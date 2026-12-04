import { desktopBridge } from '../lib/desktopBridge';
/**
 * Appearance: the stored preference, what it resolves to, and keeping the
 * document in sync with the OS while it is `system`.
 *
 * Self-contained — it reads `state.theme` and writes to the document, nothing
 * else — which is why it is the first domain to leave `index.ts`.
 */

import { effectiveCustomScheme, paintTheme, resolveTheme as resolve, systemPrefersDark } from '../lib/colorPreferences';
import { ownerToken } from '../lib/config';
import { state } from './core';
import type { ResolvedTheme, Theme } from './core';

export { systemPrefersDark };

export function resolveTheme(theme: Theme): ResolvedTheme {
  return resolve(theme, state.customColors);
}

let systemMediaQuery: MediaQueryList | null = null;
let systemMediaListener: ((event: MediaQueryListEvent) => void) | null = null;
let systemVisibilityListener: (() => void) | null = null;

/** Keep following OS changes while the preference is `system`; detach otherwise. */
function followsSystem(theme: Theme): boolean {
  return theme === 'system' || (theme === 'custom' && effectiveCustomScheme() === 'system');
}
function syncSystemThemeListener(theme: Theme): void {
  if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return;

  if (systemMediaQuery && systemMediaListener) {
    if (typeof systemMediaQuery.removeEventListener === 'function') {
      systemMediaQuery.removeEventListener('change', systemMediaListener);
    } else {
      // Safari < 14
      systemMediaQuery.removeListener(systemMediaListener);
    }
  }
  if (systemVisibilityListener) {
    document.removeEventListener('visibilitychange', systemVisibilityListener);
  }
  systemMediaQuery = null;
  systemMediaListener = null;
  systemVisibilityListener = null;

  if (!followsSystem(theme)) return;

  const mq = window.matchMedia('(prefers-color-scheme: dark)');
  systemMediaListener = () => {
    if (followsSystem(state.theme)) paint(state.theme, true);
  };
  systemMediaQuery = mq;
  if (typeof mq.addEventListener === 'function') {
    mq.addEventListener('change', systemMediaListener);
  } else {
    mq.addListener(systemMediaListener);
  }

  // Installed PWAs get frozen in the background, where a change event may be
  // dropped instead of queued. Re-reading the query on the way back to visible
  // catches an OS flip that happened while we were suspended; when nothing
  // changed, applyResolvedTheme is a no-op.
  systemVisibilityListener = () => {
    if (document.visibilityState !== 'visible') return;
    if (followsSystem(state.theme)) paint(state.theme, true);
  };
  document.addEventListener('visibilitychange', systemVisibilityListener);
}

/** Keep in sync with --dur-short in tokens.css (plus a little slack). */
const THEME_TRANSITION_MS = 260;
let themeTransitionTimer: ReturnType<typeof setTimeout> | null = null;

/** Paint the resolved theme and the mobile status-bar colour. `animate` arms the
 * `[data-theme-transition]` cross-fade in tokens.css; the boot paint leaves it off
 * so the first frame is never animated.
 *
 * Known iOS limit: after a theme change, the edge-swipe back gesture still
 * previews earlier pages in the old palette until the finger lifts. That
 * preview is not this document: WebKit screenshots each history entry as it is
 * left (WebBackForwardList → recordAutomaticNavigationSnapshot) and
 * ViewGestureControllerIOS shows that image during the swipe. No page API can
 * refresh or drop it. The only escapes are re-visiting every earlier page or
 * replacing browser history with in-app navigation; neither is worth it. */
function paint(theme: Theme, animate = false): void {
  if (typeof document === 'undefined') return;
  const root = document.documentElement;
  if (theme === 'custom' || root.hasAttribute('data-custom-colors')) {
    if (themeTransitionTimer) clearTimeout(themeTransitionTimer);
    themeTransitionTimer = null;
    delete root.dataset.themeTransition;
  } else if (animate && root.dataset.theme !== resolveTheme(theme)) {
    root.dataset.themeTransition = '';
    // Flush styles so the transition rule is in effect *before* the tokens flip;
    // without it some engines coalesce both changes and skip the animation.
    void root.offsetWidth;
    if (themeTransitionTimer) clearTimeout(themeTransitionTimer);
    themeTransitionTimer = setTimeout(() => {
      delete root.dataset.themeTransition;
      themeTransitionTimer = null;
    }, THEME_TRANSITION_MS);
  }

  paintTheme(theme, state.customColors);
}

let desktopAppearance: typeof import('./desktopAppearance') | undefined;
let loadingDesktopAppearance = false;

export function announceTheme(): void {
  if (!desktopBridge() && !ownerToken()) return;
  if (desktopAppearance) {
    desktopAppearance.queueDesktopAppearance(state.theme);
    return;
  }
  if (loadingDesktopAppearance) return;
  loadingDesktopAppearance = true;
  void import('./desktopAppearance').then(module => {
    desktopAppearance = module;
    module.queueDesktopAppearance(state.theme);
  }).catch(() => { /* The document already painted the static appearance. */ })
    .finally(() => { loadingDesktopAppearance = false; });
}

/** Apply the theme to the document (token overrides live in tokens.css) and
 * sync the mobile status-bar colour. When `system`, follows prefers-color-scheme
 * and re-applies if the OS preference changes. */
export function applyTheme(theme: Theme, animate = false): void {
  paint(theme, animate);
  syncSystemThemeListener(theme);
}
