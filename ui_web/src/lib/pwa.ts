/**
 * Service worker registration for an installed web app.
 *
 * Each app in `public/web-apps.json` gets its own worker, generated from
 * `src/boot/serviceWorker.js`, at `<path>sw.js`. It caches only the app shell,
 * so what this buys is a home-screen icon that opens the app whether or not the
 * station is awake — and, once open, an app that says so instead of showing a
 * browser error page.
 */

/**
 * Register the offline shell of the app served at `path` (`/player/`,
 * `/classic/`), if this surface should have one. The worker is served from that
 * path, so its scope is the app and nothing else.
 *
 * Skipped in three cases, each for its own reason:
 *
 * - **Dev builds** — Vite serves modules unhashed and rebuilds constantly; a
 *   caching worker in front of that only creates confusing stale states.
 * - **The desktop shell** (`/player/desktop/`) — its HTML carries an injected
 *   owner token and it ships with the engine, so it has nothing to be offline
 *   from.
 * - **Browsers without service workers** (older iOS Safari in private mode).
 *
 * Failure is not reported: an app that works is not the place to complain that
 * it will not *also* work offline.
 */
export function registerServiceWorker(path: string): void {
  if (!import.meta.env.PROD) return;
  if (typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return;
  if (window.location.pathname.startsWith('/player/desktop')) return;

  // After load: registration competes with the first library sync otherwise,
  // and the shell the worker caches is only useful on the *next* launch.
  const register = async () => {
    try {
      const registration = await navigator.serviceWorker.register(`${path}sw.js`, { scope: path });
      const manifest = `${path}manifest.webmanifest`;
      await navigator.serviceWorker.ready;
      const used = new Set<string>();
      const report = (entries: PerformanceEntry[]) => {
        const urls = entries.map(entry => entry.name).filter(value => {
          const url = new URL(value, window.location.origin);
          return url.origin === window.location.origin
            && (/^\/player\/(?:assets|icons|branding)\//.test(url.pathname) || url.pathname === manifest)
            && !used.has(value);
        });
        for (const url of urls) used.add(url);
        (navigator.serviceWorker.controller ?? registration.active)?.postMessage({ type: 'soundsible-cache-used', urls });
      };
      report(performance.getEntriesByType('resource'));
      if (typeof PerformanceObserver !== 'undefined') {
        const observer = new PerformanceObserver(list => report(list.getEntries()));
        observer.observe({ type: 'resource', buffered: true });
        if (import.meta.hot) import.meta.hot.dispose(() => observer.disconnect());
      }
    } catch {
      /* Unsupported, blocked by policy, or served over plain HTTP off-LAN. */
    }
  };
  if (document.readyState === 'complete') void register();
  else window.addEventListener('load', () => { void register(); }, { once: true });
}
