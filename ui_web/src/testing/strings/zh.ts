import { zh as shell } from '../../lib/i18n/shell/zh';
import { zh as main } from '../../main/i18n/zh';
import { zh as tv } from '../../tv/i18n/zh';
import { mergeCatalogues } from './merge';
import type { Dict } from './en';

export const zh: Dict = mergeCatalogues(shell, main, tv);
