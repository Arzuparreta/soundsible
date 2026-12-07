import { es as shell } from './shell/es';
import { es as main } from './main/es';
import { es as tv } from './tv/es';
import type { Dict } from './en';

export const es: Dict = { ...shell, ...main, ...tv };
