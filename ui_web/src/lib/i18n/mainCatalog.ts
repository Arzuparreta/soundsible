import type { ProductStringCatalog } from '../i18n';
import { en } from './main/en';

export const mainProductStrings: ProductStringCatalog = {
  id: 'main',
  en,
  loaders: {
    es: () => import('./main/es').then((m) => m.es),
    fr: () => import('./main/fr').then((m) => m.fr),
    zh: () => import('./main/zh').then((m) => m.zh),
  },
};
