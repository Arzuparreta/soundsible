import { fr as shell } from './shell/fr';
import { fr as main } from './main/fr';
import { fr as tv } from './tv/fr';
import type { Dict } from './en';

export const fr: Dict = { ...shell, ...main, ...tv };
