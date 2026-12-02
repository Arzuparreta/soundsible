import { defineConfig } from 'vite';
import { fileURLToPath } from 'node:url';
import { readFileSync } from 'node:fs';
import solid from 'vite-plugin-solid';
import { startupScreen } from './src/boot/plugin';

// Same HTML/theme/launch surface, with a native entry that never boots the
// same-origin browser session. The server bundle and its /player/ SW are separate.
const metadata = JSON.parse(readFileSync(new URL('../android/build-info.json', import.meta.url), 'utf8'));

export default defineConfig({
  define: {
    __ANDROID_SOURCE_REVISION__: JSON.stringify(metadata.source_revision),
    __ANDROID_STANDALONE__: JSON.stringify(metadata.standalone === true),
  },
  root: fileURLToPath(new URL('.', import.meta.url)),
  base: './',
  publicDir: false,
  plugins: [
    {
      name: 'soundsible-android-entry',
      generateBundle() {
        this.emitFile({ type: 'asset', fileName: 'webview-error.html', source: readFileSync(new URL('./src/mobile/webview-error.html', import.meta.url), 'utf8') });
        // The shared sign-in screens draw the brand icon from the web's public folder.
        this.emitFile({ type: 'asset', fileName: 'icons/icon-192.png', source: readFileSync(new URL('./public/icons/icon-192.png', import.meta.url)) });
      },
      transformIndexHtml: {
        order: 'pre',
        handler: html => html
          .replace('/src/main.tsx', '/src/mobile/main.tsx')
          .replace(/<link[^>]+rel="(?:icon|apple-touch-icon|manifest)"[^>]*>/g, ''),
      },
    },
    solid(), startupScreen(),
  ],
  build: {
    outDir: '../android/web-dist',
    emptyOutDir: true,
    target: 'chrome120',
  },
});
