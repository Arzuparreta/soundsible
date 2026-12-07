import { defineConfig } from 'vite';
import { resolve } from 'path';
import { fileURLToPath } from 'url';
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import solid from 'vite-plugin-solid';
import { startupScreen } from './src/boot/plugin';
import { payloadAssets } from './src/boot/payloadPlugin';

const __dirname = fileURLToPath(new URL('.', import.meta.url));

const root = __dirname;

// Content identity works in Docker too, where .git is deliberately absent.
function playbackSourceRevision() {
  const hash = createHash('sha256');
  const visit = (directory) => {
    for (const entry of readdirSync(directory, { withFileTypes: true }).sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)) {
      const path = resolve(directory, entry.name);
      if (entry.isDirectory()) visit(path);
      else { hash.update(path.slice(root.length)); hash.update(readFileSync(path)); }
    }
  };
  visit(resolve(root, 'src'));
  visit(resolve(root, 'public'));
  for (const name of ['index.html', 'tv.html', 'classic.html', 'package.json', '../branding/logo-app-rounded.svg', '../branding/logo-mark.svg']) {
    hash.update(readFileSync(resolve(root, name)));
  }
  hash.update(readFileSync(resolve(root, 'package-lock.json')));
  hash.update(readFileSync(resolve(root, 'vite.config.js')));
  return hash.digest('hex');
}

function surfaceRoutes() {
  const rewriteSurfaceRequest = (middlewares) => {
    middlewares.use((req, res, next) => {
      const rawUrl = req.url || '/';
      const parsed = new URL(rawUrl, 'http://127.0.0.1');
      if (parsed.pathname === '/tv') {
        res.statusCode = 308;
        res.setHeader('Location', `/tv/${parsed.search}`);
        res.end();
        return;
      }
      if (parsed.pathname === '/tv/') {
        req.url = `/player/tv.html${parsed.search}`;
      } else if (parsed.pathname === '/classic') {
        res.statusCode = 308;
        res.setHeader('Location', `/classic/${parsed.search}`);
        res.end();
        return;
      } else if (parsed.pathname === '/classic/') {
        req.url = `/player/classic.html${parsed.search}`;
      } else if (parsed.pathname === '/classic/manifest.webmanifest') {
        req.url = `/player/classic-manifest.webmanifest${parsed.search}`;
      } else if (parsed.pathname === '/classic/sw.js') {
        res.setHeader('Service-Worker-Allowed', '/classic/');
        req.url = `/player/classic-sw.js${parsed.search}`;
      }
      next();
    });
  };
  return {
    name: 'soundsible-surface-routes',
    configureServer(server) {
      rewriteSurfaceRequest(server.middlewares);
    },
    configurePreviewServer(server) {
      rewriteSurfaceRequest(server.middlewares);
    },
  };
}

/**
 * Multi-entry SolidJS player: /player/ (index.html), /tv/ (tv.html), and /classic/ (classic.html).
 * In production Flask serves the generated dist/ files; in dev Vite proxies
 * /api and /socket.io to the Flask server.
 */
// Where `npm run dev` and `npm run preview` proxy the engine. The browser tests
// point it at a closed port (playwright.config.ts).
const engine = process.env.SOUNDSIBLE_DEV_ENGINE || 'http://127.0.0.1:5005';

export default defineConfig(({ command }) => ({
  root,
  base: '/player/',
  define: { __PLAYBACK_SOURCE_REVISION__: JSON.stringify(command === 'build' ? playbackSourceRevision() : 'development-unverified') },
  // Copied verbatim to dist/ (stable names, no hashing) so the manifest and its
  // icons keep predictable URLs — a .webmanifest can't reference hashed assets.
  publicDir: resolve(root, 'public'),
  plugins: [surfaceRoutes(), solid(), startupScreen(), ...(command === 'build' ? [payloadAssets(playbackSourceRevision())] : [])],
  resolve: {
    alias: {
      '@': resolve(root, 'src'),
    },
  },
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    manifest: true,
    rollupOptions: {
      input: {
        index: resolve(root, 'index.html'),
        tv: resolve(root, 'tv.html'),
        classic: resolve(root, 'classic.html'),
      },
      output: {
        entryFileNames: 'assets/[name]-[hash].js',
        chunkFileNames: 'assets/[name]-[hash].js',
        assetFileNames: 'assets/[name]-[hash][extname]',
        manualChunks(id) {
          if (id.includes('node_modules/socket.io-client')) return 'vendor-socket';
        },
      },
    },
  },
  server: command === 'serve'
    ? {
        port: 5173,
        strictPort: true,
        proxy: {
          '/api': { target: engine, changeOrigin: true },
          '/socket.io': { target: engine, ws: true, changeOrigin: true },
        },
      }
    : undefined,
}));
