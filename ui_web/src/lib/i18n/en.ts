import { en as shell } from './shell/en';
import { en as main } from './main/en';
import { en as tv } from './tv/en';

export const en = { ...shell, ...main, ...tv };

export type Dict = typeof en;
