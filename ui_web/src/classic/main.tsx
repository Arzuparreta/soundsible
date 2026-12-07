import { registerProductStrings } from '../lib/i18n';
import { mountProductApp } from '../shell/bootstrap';
import { classicProductStrings, ct } from './i18n';
import { registerClassicServiceWorker } from './pwa';
import { recoverClassicAuthenticated } from './recovery';

mountProductApp({
  brand: {
    name: () => ct('app.title'),
    wordmark: () => ct('app.title'),
    iconSrc: `${import.meta.env.BASE_URL}icons/classic-icon.svg`,
  },
  registerServiceWorker: registerClassicServiceWorker,
  onMountBeforeRender: () => {
    registerProductStrings(classicProductStrings);
  },
  loadAuthenticated: () => import('./ClassicAuthenticated'),
  recoverAuthenticated: () => recoverClassicAuthenticated().then((defaultExport) => ({ default: defaultExport })),
});
