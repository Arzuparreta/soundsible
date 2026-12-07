/* SolidJS player entry point for mobile, desktop, PWA, and the desktop shell. */
import { mountProductApp } from '../shell/bootstrap';
import { recoveryPlayer } from './recovery';

mountProductApp({
  path: '/player/',
  loadAuthenticated: () => import('./AuthenticatedPlayer'),
  recoverAuthenticated: () => recoveryPlayer().then((defaultExport) => ({ default: defaultExport })),
});
