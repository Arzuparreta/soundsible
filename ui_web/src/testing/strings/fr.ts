import { fr as shell } from '../../lib/i18n/shell/fr';
import { fr as main } from '../../main/i18n/fr';
import { fr as tv } from '../../tv/i18n/fr';
import { mergeCatalogues } from './merge';
import type { Dict } from './en';

export const fr: Dict = mergeCatalogues(shell, main, tv);
