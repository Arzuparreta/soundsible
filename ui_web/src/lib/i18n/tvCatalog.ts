import type { ProductStringCatalog } from '../i18n';
import { en } from './tv/en';

export const tvProductStrings: ProductStringCatalog = {
  id: 'tv',
  en,
  loaders: {
    es: () => import('./tv/es').then((m) => m.es),
    fr: () => import('./tv/fr').then((m) => m.fr),
    zh: () => import('./tv/zh').then((m) => m.zh),
  },
};
