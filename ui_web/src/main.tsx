/* SolidJS player entry point for mobile, desktop, PWA, and the desktop shell. */
import { mountProductApp } from './shell/bootstrap';
import { registerServiceWorker } from './lib/pwa';
import { recoveryPlayer } from './boot/playerRecovery';

mountProductApp({
  registerServiceWorker,
  loadAuthenticated: () => import('./AuthenticatedPlayer'),
  recoverAuthenticated: () => recoveryPlayer().then((defaultExport) => ({ default: defaultExport })),
});
