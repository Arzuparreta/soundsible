import { zh as shell } from './shell/zh';
import { zh as main } from './main/zh';
import { zh as tv } from './tv/zh';
import type { Dict } from './en';

export const zh: Dict = { ...shell, ...main, ...tv };
