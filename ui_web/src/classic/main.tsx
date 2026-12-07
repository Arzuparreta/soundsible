import { registerProductStrings } from '../lib/i18n';
import { mountProductApp } from '../shell/bootstrap';
import { classicBrand } from './brand';
import { classicProductStrings } from './i18n';
import { recoverClassicAuthenticated } from './recovery';

mountProductApp({
  path: '/classic/',
  brand: classicBrand,
  onMountBeforeRender: () => {
    registerProductStrings(classicProductStrings);
  },
  loadAuthenticated: () => import('./ClassicAuthenticated'),
  recoverAuthenticated: () => recoverClassicAuthenticated().then((defaultExport) => ({ default: defaultExport })),
});
