/** Every catalogue merged, for tests that check keys across products. Never imported by app code. */
import { en as shell } from '../../lib/i18n/shell/en';
import { en as main } from '../../main/i18n/en';
import { en as tv } from '../../tv/i18n/en';
import { mergeCatalogues } from './merge';

export const en = mergeCatalogues(shell, main, tv);

export type Dict = typeof en;
