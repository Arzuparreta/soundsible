import { es as shell } from '../../lib/i18n/shell/es';
import { es as main } from '../../main/i18n/es';
import { es as tv } from '../../tv/i18n/es';
import { mergeCatalogues } from './merge';
import type { Dict } from './en';

export const es: Dict = mergeCatalogues(shell, main, tv);
