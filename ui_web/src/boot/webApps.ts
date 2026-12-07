/**
 * The web apps one station serves, as `public/web-apps.json` declares them.
 *
 * The build reads that file for its HTML inputs, its dev routes and one
 * service worker per app; the engine reads it for its routes
 * (`shared/web_apps.py`).
 */
export interface WebApp {
  id: string;
  title: string;
  /** Where the station serves the app, with a trailing slash. */
  path: string;
  /** Its HTML entry in `ui_web/`. */
  html: string;
  /** Its install manifest in `public/`, served at `<path>manifest.webmanifest`. */
  manifest?: string;
  /** Its generated service worker in `dist/`, served at `<path>sw.js`. */
  worker?: string;
  /** Prefix of its shell cache generations. */
  cache?: string;
  /** A cache name from before generations, deleted on activation. */
  legacyCache?: string;
  /** Paths under the app's scope its worker leaves to the network. */
  uncached?: string[];
  /** The engine component that must be enabled for the station to serve it. */
  component?: string;
}

/** What one app's service worker needs to know about itself and the others. */
export interface WebAppWorkerConfig {
  path: string;
  manifest: string;
  cache: string;
  legacyCache: string | null;
  uncached: string[];
}

export function webAppWorkerConfig(app: WebApp, apps: readonly WebApp[]): WebAppWorkerConfig {
  if (!app.worker || !app.cache) throw new Error(`${app.id} has no service worker`);
  return {
    path: app.path,
    manifest: `${app.path}manifest.webmanifest`,
    cache: app.cache,
    legacyCache: app.legacyCache ?? null,
    // Every other app's pages are its own worker's business.
    uncached: [...(app.uncached ?? []), ...apps.filter((other) => other !== app).map((other) => other.path.replace(/\/$/, ''))],
  };
}
