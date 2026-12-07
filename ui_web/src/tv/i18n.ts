import type { ProductStringCatalog } from '../lib/i18n';
import { en } from './i18n/en';

export const tvProductStrings: ProductStringCatalog = {
  id: 'tv',
  en,
  loaders: {
    es: () => import('./i18n/es').then((m) => m.es),
    fr: () => import('./i18n/fr').then((m) => m.fr),
    zh: () => import('./i18n/zh').then((m) => m.zh),
  },
};
